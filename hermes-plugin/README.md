# BloodyNotch for Hermes Agent

One tool, `notch`, with which [Hermes Agent](https://hermes-agent.nousresearch.com) uses the notch of your Mac through [BloodyNotch](https://github.com/kpostaagasi/bloodynotch): it can leave you a line, ask you something, and put windows away for a while.

You don't need it to talk to Hermes from the notch. That works without anything installed in Hermes.

## Install

Needs BloodyNotch 0.6.0 and Hermes Agent 1.1.0 or later.

```sh
hermes plugins install kpostaagasi/bloodynotch#hermes-plugin --enable
```

Add `--ref <commit>` with a full commit id to pin one version. The tool appears in the next new chat. If Hermes runs on another machine, install the plugin there and switch that machine on under Settings, Agents in BloodyNotch.

Then ask for it in your own words, for example "tell me in the notch when the backup is done" or "put Slack away for an hour".

## What it can do

| `action` | Takes | Does |
|---|---|---|
| `say` | `text` | Shows one line beside the notch, 140 characters at most |
| `ask` | `text`, up to 4 `choices` | Asks you and waits up to five minutes. Useful for scheduled jobs, which have no chat to ask in |
| `hold` | `app`, `minutes` | Puts the windows of an app into the notch, until released when no minutes are given |
| `release` | `app` | Brings them back, or everything when no app is named |
| `focus` | `minutes` | Starts a focus session, 25 minutes by default |
| `state` | | Says what the notch holds |

Notes and questions are allowed from the start. `hold`, `release` and `focus` move your windows, so they are refused until you turn on "Hermes may put windows away" under Settings, Agents.

## What is sent where

The plugin opens no connection, reads and writes no file, and needs no key. A request goes out as an event on your own Hermes gateway, which means every program connected to that gateway can see its text, choices and app name. BloodyNotch answers over the same gateway.

## For developers

BloodyNotch calls `plugin.bloodynotch.hello` with `{"version", "allow": [actions]}` after it connects and every 60 seconds; the notch counts as connected for 90. A tool call becomes the event `plugin.bloodynotch.do` with `call`, `action`, `session_id`, `expires_in` and the arguments that have a value. The app replies with `plugin.bloodynotch.done` and `{"call", "ok", "result"}`; the first reply counts, and `result` holds 4,000 characters at most. When the tool stops waiting it sends `plugin.bloodynotch.cancel`.

The tests need a Python that can import `hermes_sdk`, but no gateway, model or key:

```sh
PYTHONPATH=~/.hermes/hermes-agent python3 tests/test_plugin.py
hermes plugins validate . --require-sdk
```

[MIT](LICENSE)
