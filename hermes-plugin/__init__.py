"""BloodyNotch: one tool, ``notch``, that talks to the BloodyNotch Mac app over the Hermes gateway."""

from __future__ import annotations

import json, re, threading, time, uuid
from collections.abc import Mapping
from typing import Literal

from hermes_sdk import Plugin, ToolCall
from hermes_sdk.commands import RpcContext

VERSION = "0.1.0"
ACTIONS = ("say", "ask", "hold", "release", "focus", "state")
FAST_WAIT_S = 6
ASK_WAIT_S = 300
HELLO_TTL_S = 90.0
MAX_RESULT_CHARS = 4000
MAX_TEXT_CHARS = 140
MAX_ASK_CHARS = 1000
MAX_CHOICE_CHARS = 80
MAX_APP_CHARS = 120
MAX_MINUTES = 10080

plugin = Plugin()


class _Call:
    __slots__ = ("done", "ok", "result", "event")

    def __init__(self) -> None:
        self.done = False
        self.ok = False
        self.result: object = ""
        self.event = threading.Event()


class _State:
    def __init__(self) -> None:
        self.lock = threading.Lock()
        self.calls: dict[str, _Call] = {}
        self.seen_hello = False
        self.hello_at = 0.0
        self.allow: frozenset[str] = frozenset()

    def connected(self) -> bool:
        return self.seen_hello and time.monotonic() - self.hello_at <= HELLO_TTL_S


_STATE = _State()
_HEX_CALL = re.compile(r"[0-9a-f]{32}")


def _json(value: dict[str, object]) -> str:
    return json.dumps(value, ensure_ascii=False)


def _bad_params() -> dict[str, object]:
    return {"ok": False, "reason": "bad_params"}


@plugin.rpc("hello")
def hello(ctx: RpcContext, params: Mapping[str, object]) -> dict[str, object]:
    """Remember that a BloodyNotch client is connected and which actions the user allows."""
    if not isinstance(params, Mapping):
        return _bad_params()
    version, allow = params.get("version"), params.get("allow")
    if not isinstance(version, str) or not 1 <= len(version) <= 64:
        return _bad_params()
    if not isinstance(allow, list) or len(allow) > 16:
        return _bad_params()
    if any(not isinstance(item, str) or len(item) > 32 for item in allow):
        return _bad_params()
    with _STATE.lock:
        _STATE.seen_hello = True
        _STATE.hello_at = time.monotonic()
        _STATE.allow = frozenset(item for item in allow if item in ACTIONS)
    return {"ok": True, "version": VERSION}


@plugin.rpc("done")
def done(ctx: RpcContext, params: Mapping[str, object]) -> dict[str, object]:
    """Accept the first answer for a pending call; later or unknown answers change nothing."""
    if not isinstance(params, Mapping):
        return _bad_params()
    call, ok, result = params.get("call"), params.get("ok"), params.get("result")
    if not isinstance(call, str) or not _HEX_CALL.fullmatch(call):
        return _bad_params()
    if not isinstance(ok, bool):
        return _bad_params()
    if isinstance(result, str):
        if len(result) > MAX_RESULT_CHARS:
            return _bad_params()
    elif isinstance(result, (dict, list)):
        try:
            encoded = json.dumps(result, allow_nan=False, ensure_ascii=False)
        except (TypeError, ValueError, RecursionError):
            return _bad_params()
        if len(encoded) > MAX_RESULT_CHARS:
            return _bad_params()
    else:
        return _bad_params()
    with _STATE.lock:
        slot = _STATE.calls.get(call)
        if slot is None or slot.done:
            return {"ok": False, "reason": "unknown_call"}
        slot.ok, slot.result, slot.done = ok, result, True
    slot.event.set()
    return {"ok": True}


def _one_line(text: str) -> str:
    return " ".join(text.split())

def _say_text(text: str) -> str:
    if len(text) <= MAX_TEXT_CHARS:
        return text
    cut = text[: MAX_TEXT_CHARS - 1]
    space = cut.rfind(" ")
    if space > 0:
        cut = cut[:space]
    return cut.rstrip() + "…"

def _prepare(action, text, choices, app, minutes):
    """Validate tool inputs; return (payload without call/session, expires_in, wait, error)."""
    if action not in ACTIONS:
        return {}, 0, 0.0, "Unknown action."
    if text is not None and not isinstance(text, str):
        return {}, 0, 0.0, "text must be a string."
    if choices is not None and (
        not isinstance(choices, (list, tuple))
        or len(choices) > 4
        or any(not isinstance(item, str) for item in choices)
    ):
        return {}, 0, 0.0, "choices must be a list of at most 4 strings."
    if app is not None and not isinstance(app, str):
        return {}, 0, 0.0, "app must be a string."
    if minutes is not None and (isinstance(minutes, bool) or not isinstance(minutes, int)):
        return {}, 0, 0.0, "minutes must be a whole number."
    if minutes is not None and not 0 <= minutes <= MAX_MINUTES:
        return {}, 0, 0.0, "minutes is out of range."

    clean_text, clean_app = _one_line(text or ""), (app or "").strip()
    clean_choices = [item.strip() for item in (choices or ())]
    if choices and any(not item or len(item) > MAX_CHOICE_CHARS for item in clean_choices):
        return {}, 0, 0.0, "Each choice must be 1 to 80 characters."
    if len(clean_app) > MAX_APP_CHARS:
        return {}, 0, 0.0, "app is too long."
    payload: dict[str, object] = {"action": action}
    wait: int | float = FAST_WAIT_S
    if action == "say":
        if not clean_text:
            return {}, 0, 0.0, "say needs text."
        payload["text"] = _say_text(clean_text)
    elif action == "ask":
        if not clean_text:
            return {}, 0, 0.0, "ask needs text."
        if len(clean_text) > MAX_ASK_CHARS:
            return {}, 0, 0.0, "The question is too long (max 1000 characters)."
        payload["text"] = clean_text
        if clean_choices:
            payload["choices"] = clean_choices
        wait = ASK_WAIT_S
    elif action == "hold":
        if not clean_app:
            return {}, 0, 0.0, "hold needs app."
        payload["app"] = clean_app
        if minutes:
            payload["minutes"] = minutes
    elif action == "release":
        if clean_app:
            payload["app"] = clean_app
    elif action == "focus":
        if minutes == 0:
            return {}, 0, 0.0, "minutes must be at least 1."
        payload["minutes"] = 25 if minutes is None else minutes
    expires_in = int(wait) if float(wait).is_integer() else wait
    return payload, expires_in, float(wait), ""

def _handle(ctx, action, text=None, choices=None, app=None, minutes=None) -> str:
    payload, expires_in, wait, error = _prepare(action, text, choices, app, minutes)
    if error:
        return _json({"error": error})
    with _STATE.lock:
        connected, allowed = _STATE.connected(), action in _STATE.allow
    if not connected:
        return _json({"error": "No BloodyNotch client is connected."})
    if not allowed:
        return _json({"error": f"The action '{action}' is not allowed in BloodyNotch."})

    call = uuid.uuid4().hex
    payload["call"] = call
    payload["session_id"] = getattr(ctx, "session_id", "") or ""
    payload["expires_in"] = expires_in
    slot = _Call()
    with _STATE.lock:
        _STATE.calls[call] = slot
    try:
        ctx.services.events.emit("do", payload)
    except Exception:
        with _STATE.lock:
            _STATE.calls.pop(call, None)
        return _json({"error": "Could not reach BloodyNotch."})

    deadline, interrupted = time.monotonic() + wait, False
    while not slot.event.is_set():
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            break
        if ctx.interrupted:
            interrupted = True
            break
        slot.event.wait(min(remaining, 0.05))
    with _STATE.lock:
        answered = slot.done
        _STATE.calls.pop(call, None)
    if not answered:
        try:
            ctx.services.events.emit("cancel", {"call": call})
        except Exception:
            pass
        if interrupted:
            return _json({"error": "Stopped before BloodyNotch answered."})
        if action == "ask":
            return _json({"error": "The user did not answer."})
        return _json({"error": "BloodyNotch did not answer in time."})

    if action == "ask":
        if not slot.ok:
            return _json({"error": "The user did not answer."})
        answer = slot.result if isinstance(slot.result, str) else json.dumps(slot.result, ensure_ascii=False)
        return _json({"ok": True, "answer": answer})
    if not slot.ok:
        message = slot.result if isinstance(slot.result, str) and slot.result.strip() else "BloodyNotch could not do that."
        return _json({"error": message})
    return _json({"ok": True, "result": slot.result})

@plugin.tool(summary="Use the BloodyNotch notch")
def notch(
    ctx: ToolCall,
    action: Literal["say", "ask", "hold", "release", "focus", "state"],
    text: str = "",
    choices: list[str] | None = None,
    app: str = "",
    minutes: int | None = None,
) -> str:
    """Use the Mac notch: say shows a line (max 140 chars); ask asks the user, optionally with up to 4 choices, and waits up to 5 min; hold hides app's windows for minutes (0 or none: until released); release shows them (all if no app); focus starts a timer (default 25 min); state reports what is held."""
    return _handle(ctx, action, text, choices, app, minutes)
