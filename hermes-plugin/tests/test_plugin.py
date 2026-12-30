"""Unit tests for the BloodyNotch Hermes plugin (offline, no gateway)."""

from __future__ import annotations

import importlib.util
import json
import sys
import threading
import time
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]

from hermes_sdk import ToolCall
from hermes_sdk.commands import Rpc, RpcContext
from hermes_sdk.testing import FakeServices, TestHost
from hermes_sdk.tools import ArgumentError

HEX = set("0123456789abcdef")


def load_plugin():
    spec = importlib.util.spec_from_file_location("bloodynotch_under_test", ROOT / "__init__.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def rpc_map(mod):
    return {item.name: item.callback for item in mod.plugin.extensions if isinstance(item, Rpc)}


class NotchTestCase(unittest.TestCase):
    def setUp(self):
        self.mod = load_plugin()
        self.rpc = rpc_map(self.mod)
        self.services = FakeServices(session_id="sess-1")
        self.rpc_ctx = RpcContext("", self.services.to_services())
        self.host = TestHost(self.mod.plugin, services=self.services)
        self.host.__enter__()

    def tearDown(self):
        self.host.dispose()

    def hello(self, allow=None):
        result = self.rpc["hello"](self.rpc_ctx, {
            "version": "0.6.0",
            "allow": list(self.mod.ACTIONS) if allow is None else allow,
        })
        return result

    def answer_with(self, reply, *, ok=True, done_cb=None, delay=0.0):
        """Make the fake notch answer every `do` event."""
        done = done_cb or self.rpc["done"]
        reply_value = reply

        def emit(event, payload=None):
            recorded = self._original_emit(event, payload)
            if event == "do":
                value = reply_value
                def send():
                    answer = {"call": payload["call"], "ok": ok, "result": value}
                    done(RpcContext("", self.services.to_services()), answer)
                if delay:
                    threading.Timer(delay, send).start()
                else:
                    send()
            return recorded

        self._original_emit = self.services.events.emit
        self.services.events.emit = emit

    def call(self, **args):
        result = self.host.call_tool("notch", args)
        self.assertIsInstance(result, str)
        return json.loads(result)

    def do_events(self):
        return [p for e, p in self.services.events.emitted if e == "do"]

    def cancel_events(self):
        return [p for e, p in self.services.events.emitted if e == "cancel"]

    def test_schema_is_small_and_lists_every_action(self):
        tool = self.mod.plugin.tools[0]
        self.assertEqual(tool.name, "notch")
        schema = tool.schema
        self.assertEqual(schema["parameters"]["properties"]["action"]["enum"], list(self.mod.ACTIONS))
        encoded = json.dumps(schema)
        self.assertLess(len(encoded), 1000)  # about 250 tokens at four characters each

    def test_hello_records_presence_and_returns_plugin_version(self):
        result = self.hello(allow=["say", "ask", "made-up-action"])
        self.assertEqual(result, {"ok": True, "version": self.mod.VERSION})
        self.assertEqual(self.mod._STATE.allow, frozenset({"say", "ask"}))

    def test_hello_rejects_bad_params_and_does_not_mark_connected(self):
        for params in (
            None, {"version": "0.6.0"}, {"version": "", "allow": []},
            {"version": 6, "allow": []}, {"version": "0.6.0", "allow": "say"},
            {"version": "0.6.0", "allow": [1]}, {"version": "0.6.0", "allow": ["x"] * 17},
        ):
            self.assertEqual(self.rpc["hello"](self.rpc_ctx, params),
                             {"ok": False, "reason": "bad_params"})
        self.assertFalse(self.mod._STATE.connected())

    def test_no_notch_answers_at_once_without_emitting(self):
        started = time.monotonic()
        self.assertEqual(self.call(action="say", text="hi"),
                         {"error": "No BloodyNotch client is connected."})
        self.assertLess(time.monotonic() - started, 0.5)
        self.assertEqual(self.services.events.emitted, [])

    def test_stale_hello_is_not_connected(self):
        self.hello()
        self.mod._STATE.hello_at -= 91
        self.assertEqual(self.call(action="state"),
                         {"error": "No BloodyNotch client is connected."})
        self.assertEqual(self.services.events.emitted, [])

    def test_action_not_allowed_answers_at_once(self):
        self.hello(allow=["say"])
        self.assertEqual(self.call(action="hold", app="Safari"),
                         {"error": "The action 'hold' is not allowed in BloodyNotch."})
        self.assertEqual(self.services.events.emitted, [])

    def test_say_emits_contract_payload_and_returns_result(self):
        self.hello()
        self.answer_with("shown")
        response = self.call(action="say", text="Hello\nfrom   Hermes")
        self.assertEqual(response, {"ok": True, "result": "shown"})
        events = self.do_events()
        self.assertEqual(len(events), 1)
        event = events[0]
        self.assertEqual(event["action"], "say")
        self.assertEqual(event["text"], "Hello from Hermes")
        self.assertEqual(event["session_id"], "sess-1")
        self.assertEqual(event["expires_in"], 6)
        self.assertNotIn("choices", event)
        self.assertNotIn("app", event)
        self.assertNotIn("minutes", event)
        self.assertEqual(len(event["call"]), 32)
        self.assertTrue(set(event["call"]) <= HEX)
        self.assertRegex(event["call"], r"^[0-9a-f]{32}$")

    def test_say_cuts_long_text_at_a_word_with_an_ellipsis(self):
        self.hello()
        self.answer_with("ok")
        self.call(action="say", text="word " * 60)
        text = self.do_events()[0]["text"]
        self.assertLessEqual(len(text), 140)
        self.assertTrue(text.endswith("…"))
        self.assertEqual(text.count("…"), 1)
        self.assertTrue(all(word == "word" for word in text[:-1].split(" ")))

    def test_ask_waits_for_the_answer(self):
        self.hello()
        self.answer_with("Coffee", delay=0.05)
        response = self.call(action="ask", text="Tea or coffee?", choices=["Tea", "Coffee"])
        self.assertEqual(response, {"ok": True, "answer": "Coffee"})
        event = self.do_events()[0]
        self.assertEqual(event["choices"], ["Tea", "Coffee"])
        self.assertEqual(event["expires_in"], 300)
        self.assertEqual(event["action"], "ask")

    def test_ask_timeout_returns_plain_unanswered_and_cancels(self):
        self.mod.ASK_WAIT_S = 0.15
        self.hello()
        started = time.monotonic()
        response = self.call(action="ask", text="Tea or coffee?")
        self.assertGreaterEqual(time.monotonic() - started, 0.13)
        self.assertEqual(response, {"error": "The user did not answer."})
        do_call = self.do_events()[0]["call"]
        self.assertEqual(self.cancel_events(), [{"call": do_call}])
        self.assertEqual(self.mod._STATE.calls, {})

    def test_say_timeout_returns_error_and_cancels(self):
        self.mod.FAST_WAIT_S = 0.1
        self.hello()
        response = self.call(action="say", text="hi")
        self.assertEqual(response, {"error": "BloodyNotch did not answer in time."})
        do_call = self.do_events()[0]["call"]
        self.assertEqual(self.cancel_events(), [{"call": do_call}])

    def test_interrupted_tool_cancels_and_stops(self):
        self.mod.FAST_WAIT_S = 5
        self.hello()
        call = ToolCall("sess-1", _services=self.services.to_services(),
                        _session=self.services.session.to_session_service(), _interrupted=lambda: True)
        response = json.loads(self.mod._handle(call, "say", "hi"))
        self.assertEqual(response, {"error": "Stopped before BloodyNotch answered."})
        do_call = self.do_events()[0]["call"]
        self.assertEqual(self.cancel_events(), [{"call": do_call}])
        self.assertEqual(self.mod._STATE.calls, {})

    def test_done_first_answer_wins_and_repeats_are_unknown(self):
        self.hello()
        seen = {}

        def answer(event, payload=None):
            recorded = self._original_emit(event, payload)
            if event == "do":
                call = payload["call"]
                seen["first"] = self.rpc["done"](RpcContext("", self.services.to_services()),
                                                 {"call": call, "ok": True, "result": "one"})
                seen["second"] = self.rpc["done"](RpcContext("", self.services.to_services()),
                                                  {"call": call, "ok": True, "result": "two"})
                seen["call"] = call
            return recorded

        self._original_emit = self.services.events.emit
        self.services.events.emit = answer
        self.assertEqual(self.call(action="state"), {"ok": True, "result": "one"})
        self.assertEqual(seen["first"], {"ok": True})
        self.assertEqual(seen["second"], {"ok": False, "reason": "unknown_call"})
        self.assertEqual(self.rpc["done"](self.rpc_ctx, {"call": seen["call"], "ok": True, "result": "three"}),
                         {"ok": False, "reason": "unknown_call"})
        self.assertEqual(self.rpc["done"](self.rpc_ctx, {"call": "0" * 32, "ok": True, "result": "x"}),
                         {"ok": False, "reason": "unknown_call"})

    def test_done_validates_params_and_accepts_object_result(self):
        self.hello()
        checks = {}

        def answer(event, payload=None):
            recorded = self._original_emit(event, payload)
            if event == "do":
                call = payload["call"]
                ctx = RpcContext("", self.services.to_services())
                checks["call"] = self.rpc["done"](ctx, {"call": call, "ok": True, "result": "x" * 4001})
                checks["ok"] = self.rpc["done"](ctx, {"call": call, "ok": "yes", "result": "x"})
                checks["hex"] = self.rpc["done"](ctx, {"call": "XYZ", "ok": True, "result": "x"})
                checks["big"] = self.rpc["done"](ctx, {"call": call, "ok": True,
                                                       "result": {"a": "y" * 4001}})
                checks["none"] = self.rpc["done"](ctx, {"call": call, "ok": True, "result": None})
                checks["good"] = self.rpc["done"](ctx, {"call": call, "ok": True,
                                                        "result": {"held": ["Safari"]}})
            return recorded

        self._original_emit = self.services.events.emit
        self.services.events.emit = answer
        response = self.call(action="state")
        self.assertEqual(response, {"ok": True, "result": {"held": ["Safari"]}})
        for key in ("call", "ok", "hex", "big", "none"):
            self.assertEqual(checks[key], {"ok": False, "reason": "bad_params"}, key)
        self.assertEqual(checks["good"], {"ok": True})

    def test_done_ok_false_is_reported(self):
        self.hello()
        self.answer_with("not now", ok=False)
        self.assertEqual(self.call(action="say", text="hi"), {"error": "not now"})
        self.assertEqual(self.call(action="ask", text="Tea?"), {"error": "The user did not answer."})

    def test_hold_release_focus_state_payloads(self):
        self.hello()
        self.answer_with("ok")
        self.call(action="hold", app="Safari", minutes=30)
        self.assertEqual(self.do_events()[-1]["app"], "Safari")
        self.assertEqual(self.do_events()[-1]["minutes"], 30)
        self.assertEqual(self.do_events()[-1]["expires_in"], 6)

        self.call(action="hold", app="Safari", minutes=0)
        self.assertNotIn("minutes", self.do_events()[-1])

        self.call(action="release")
        self.assertNotIn("app", self.do_events()[-1])
        self.call(action="release", app="Safari")
        self.assertEqual(self.do_events()[-1]["app"], "Safari")

        self.call(action="focus")
        self.assertEqual(self.do_events()[-1]["minutes"], 25)
        self.call(action="focus", minutes=10)
        self.assertEqual(self.do_events()[-1]["minutes"], 10)

        self.call(action="state")
        event = self.do_events()[-1]
        self.assertEqual(set(event), {"call", "action", "session_id", "expires_in"})
        self.assertEqual(self.call(action="state"), {"ok": True, "result": "ok"})

    def test_bad_parameters_return_errors_without_emitting(self):
        self.hello()
        cases = [
            {"action": "say"}, {"action": "say", "text": "   "}, {"action": "ask"},
            {"action": "ask", "text": "x" * 1001},
            {"action": "ask", "text": "q", "choices": ["1", "2", "3", "4", "5"]},
            {"action": "ask", "text": "q", "choices": ["ok", "  "]},
            {"action": "hold"}, {"action": "hold", "app": "x" * 121},
            {"action": "hold", "app": "Safari", "minutes": -1},
            {"action": "focus", "minutes": 0},
        ]
        for args in cases:
            response = self.call(**args)
            self.assertIn("error", response, args)
        self.assertEqual(self.do_events(), [])

    def test_sdk_rejects_missing_or_unknown_action(self):
        for args in ({}, {"action": "dance"}, {"action": "say", "text": "hi", "minutes": True}):
            with self.assertRaises(ArgumentError):
                self.host.call_tool("notch", args)

    def test_concurrent_calls_are_independent(self):
        self.hello()
        payloads = []
        lock = threading.Lock()
        two_do = threading.Event()

        def emit(event, payload=None):
            recorded = self._original_emit(event, payload)
            if event == "do":
                with lock:
                    payloads.append(payload)
                    if len(payloads) == 2:
                        two_do.set()
            return recorded

        self._original_emit = self.services.events.emit
        self.services.events.emit = emit
        results = {}

        def run(text):
            call = ToolCall("sess-1", _services=self.services.to_services(),
                            _session=self.services.session.to_session_service())
            results[text] = json.loads(self.mod._handle(call, "say", text))

        threads = [threading.Thread(target=run, args=(f"message {i}",)) for i in range(2)]
        for thread in threads:
            thread.start()
        self.assertTrue(two_do.wait(2))
        for payload in payloads:
            answer = self.rpc["done"](RpcContext("", self.services.to_services()),
                                      {"call": payload["call"], "ok": True, "result": payload["text"]})
            self.assertEqual(answer, {"ok": True})
        for thread in threads:
            thread.join(2)
        self.assertEqual(results, {"message 0": {"ok": True, "result": "message 0"},
                                   "message 1": {"ok": True, "result": "message 1"}})
        self.assertEqual(self.mod._STATE.calls, {})


if __name__ == "__main__":
    unittest.main()
