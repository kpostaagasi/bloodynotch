# BloodyNotch

**The MacBook notch is a black hole. Put your windows in it — and get them back when you actually need them.**

![A window stretches and drains into the notch](docs/demo.gif)

Press **⌃⌥K** on a window you can't deal with right now. It bends, stretches and drains into the notch like it never existed. Tell the hole when it should come back — in 20 minutes, this evening, when Excel launches — and the window climbs back out exactly where it was.

Written in [Blood](https://github.com/anomalyco/blood) with a small Objective-C bridge for the macOS APIs a young language can't reach yet.

## What it does

| | |
|---|---|
| **⌃⌥K — swallow the front window** | A 48-frame warp mesh twists a snapshot of the real window into the notch. |
| **⇧⌃⌥K — swallow all of them** | Every window on screen goes in as one batch and comes back together. |
| **Focus 25 / Focus 50** | Swallows every window for a session. The time left counts down in the notch, and a chime calls your windows back when it rings. |
| **When should it come back?** | In 20 minutes · in an hour · this evening 20:00 · tomorrow morning 09:00 · Monday 09:00 — or **when an app opens**. |
| **Hover the notch** | The windows circle the black hole like planets. Hover one to read its title and due time; click it to bring it back now. |
| **Type in peace** | A due window waits until you have been off the keyboard for two seconds, so it never pops in mid-sentence. |
| **Quit safely** | Quitting gives every window back. If the app crashes, the list is on disk and the windows return after a restart. |
| **When music plays** | The notch turns into four pulsing bars and a ♪. Open it for the track and ⏮ ⏯ ⏭ (Music and Spotify). |
| **Plug in the charger** | The notch flashes the charge for a few seconds, and warns you at 20% on battery. |
| **Start at login** | A toggle in **Settings › General** — the gear button in the open panel. |
| **Choose your shortcut** | Settings › Shortcuts cycles the swallow shortcut between ⌃⌥K, ⌃⌥H, ⌃⌥Space and ⌥⌘K; Shift + it still swallows everything. |
| **Ignore list** | Settings › Ignored leaves chosen apps' windows alone. Add an app from your recent apps; click × to remove it. |
| **Every display** | The notch follows the pointer to whichever screen you are working on. On a screen without a notch it becomes a slim pill at the top centre. |
| **First run** | Three short welcome cards explain the shortcut and check the two permissions. |

## Screens

| In orbit | Picker | Settings |
|---|---|---|
| ![Two windows circling the black hole](docs/orbit.png) | ![Choosing when a window comes back](docs/picker.png) | ![Settings: general, shortcuts, ignored](docs/settings.png) |

## Install

Requires macOS 15 or later on Apple silicon.

1. Download `BloodyNotch.zip` from the [latest release](https://github.com/kpostaagasi/bloodynotch/releases/latest).
2. Unzip it, drag **BloodyNotch.app** to *Applications* and open it.
3. It asks for two permissions, each only the first time:
   - **Accessibility** — to put other apps' windows away and place them back.
   - **Screen Recording** — to draw a picture of the window while it falls. Snapshots stay in memory and never leave your Mac.

Or with Homebrew:

```sh
brew tap kpostaagasi/tap
brew trust kpostaagasi/tap      # Homebrew asks once for third-party taps
brew install --cask bloodynotch
```

## Using it

| Input | What happens |
|---|---|
| `⌃⌥K` | Swallow the front window |
| `⇧⌃⌥K` | Swallow every window on screen |
| `1`–`6` | Pick a return time in the panel that opens after swallowing |
| `Esc` | Give the window straight back |
| Hover the notch | Show what is inside the hole (planets) and the controls |
| Click a planet | Bring that window back now |
| Settings (gear button) | **General** (start at login, now playing, battery alerts) · **Shortcuts** · **Ignored**. Esc or "Done" closes it |

The panel that opens after a swallow stays up for 30 seconds. Let it time out and the window simply waits in the hole until you click it.

## Build from source

You need [Blood](https://github.com/anomalyco/blood) **0.0.25** and the Xcode Command Line Tools:

```sh
./tools/install.sh     # builds, signs, copies to ~/Applications
blood test             # 23 tests, no windows are touched
```

`./tools/install.sh` picks your `Apple Development` or `Developer ID` identity if you have one, so the two permissions survive rebuilds.

## How it works

Blood does the thinking and the drawing; `native/bridge.m` does the macOS.

- **State and timing** (`main.blood`, `items.blood`) — one state record, one `update` per message, persisted to `~/Library/Application Support/BloodyNotch/items.json`; preferences live beside it in `settings.json`. A swallowed window is written to disk at the first visible frame of the animation, so a crash can never lose it.
- **The fall** (`warp.blood`) — the window is cut into a 33 × 25 grid. Each point is pulled toward the notch with a gravity ease and a twist; near points leave first so the surface stretches instead of shrinking.
- **The look** (`view.blood`) — the notch, the accretion disc, the orbits, the picker and the equaliser are drawn in `ui` canvases. Idle CPU is 0% and no timers run unless something is moving or playing.
- **The bridge** (`bridge.blood`, `native/bridge.m`) — Accessibility for finding, hiding and replacing windows, ScreenCaptureKit for the snapshot, a Metal shader for the 48-frame playback on a transparent overlay, Carbon hotkeys, `NSDistributedNotificationCenter` for the music players, IOKit for the battery, `SMAppService` for login.

| File | Holds |
|---|---|
| `main.blood` | state, phases, the event loop |
| `items.blood` | return times, wording, countdown |
| `warp.blood` | the falling animation as a grid of points |
| `view.blood` | everything drawn in the notch |
| `bridge.blood` | the `Mac` service, its live layer and the C imports |
| `native/bridge.m` | Accessibility, ScreenCaptureKit, Metal playback, music, power, login |

## Limits

- Full-screen windows and windows on another Space can't be swallowed.
- Apple silicon only. Intel Macs are untested and unsupported.
- If an app quits while its window is in the hole, the window comes back by reopening the app — and its document, when macOS lets us read its address.
- Music covers the Music and Spotify apps; browser players are not seen.
- Blood is pre-alpha: the toolchain version is pinned and upgrades may need small changes.

## Roadmap

- **File shelf** — drop a file into the notch and drag it back out later.
- **Return when a command finishes** — `git push && pytest` in a swallowed terminal brings the window back when it exits.
- **Return when you get back** — come back at a chosen Wi-Fi network.

Issues and pull requests are welcome. If you found a bug, tell me which app and window it happened with.

## Prior art

File shelves and black holes in the notch have been explored before — see [NotchDrop](https://github.com/Lakr233/NotchDrop), [boring.notch](https://github.com/TheBoredTeam/boring.notch) and [EventHorizon](https://github.com/Zapeman02/EventHorizon) for a notch that eats files. Snoozing a window has its own take in [bring-later](https://github.com/shivashis-adhikari/bring-later). BloodyNotch's angle is the window itself going into the hole and coming back on your schedule.

## License

[MIT](LICENSE) © 2026 Kamil Postaağası
