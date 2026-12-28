<div align="center">

<img src="docs/logo.png" width="112" alt="BloodyNotch icon: a black hole with a glowing ring">

# BloodyNotch

**Your MacBook notch is a black hole.<br>Put a window in. Get it back at 8 PM, on Monday, or when Excel opens.**

[![Release](https://img.shields.io/github/v/release/kpostaagasi/bloodynotch?style=flat-square&color=e08a3c&label=release)](https://github.com/kpostaagasi/bloodynotch/releases/latest)
[![Check](https://img.shields.io/github/actions/workflow/status/kpostaagasi/bloodynotch/check.yml?branch=main&style=flat-square&label=check)](https://github.com/kpostaagasi/bloodynotch/actions/workflows/check.yml)
![macOS 15 or later](https://img.shields.io/badge/macOS-15%2B-black?style=flat-square&logo=apple)
[![Written in Blood](https://img.shields.io/badge/written_in-Blood-a3122a?style=flat-square)](https://github.com/anomalyco/blood)
[![MIT license](https://img.shields.io/github/license/kpostaagasi/bloodynotch?style=flat-square&color=555)](LICENSE)

<img src="docs/demo.gif" width="820" alt="A document window bends, stretches and drains into the notch, then a panel asks when it should come back">

[**Download for Mac**](https://github.com/kpostaagasi/bloodynotch/releases/latest/download/BloodyNotch.zip) · [Homebrew](#install) · [How it works](#how-it-works) · [Roadmap](#roadmap)

</div>

Some windows you can't deal with now and don't want to close. Press <kbd>⌃</kbd><kbd>⌥</kbd><kbd>K</kbd> and the front window drains into the notch. Pick when you want it, and it climbs back out to the same place at the same size.

It's free, notarized by Apple, and contains no network code.

## Install

Needs macOS 15 or later on Apple silicon.

```sh
brew tap kpostaagasi/tap
brew trust kpostaagasi/tap      # Homebrew asks once for third-party taps
brew install --cask bloodynotch
```

Or [download the zip](https://github.com/kpostaagasi/bloodynotch/releases/latest/download/BloodyNotch.zip), unzip it and drag **BloodyNotch.app** to Applications.

The first run walks you through two macOS permissions:

| Permission | Why |
|---|---|
| Accessibility | To put other apps' windows away and bring them back |
| Screen Recording | To draw the window as it falls. The picture stays in memory |

## What it does

<table>
<tr>
<td width="50%"><img src="docs/picker.png" alt="Panel asking when a window should come back, with six numbered choices"></td>
<td width="50%"><img src="docs/orbit.png" alt="Two windows orbiting a black hole in the open notch panel"></td>
</tr>
<tr>
<td valign="top"><b>Send a window to later.</b> Press 1–6: in 20 minutes, this evening, tomorrow morning, Monday, or when a certain app opens.</td>
<td valign="top"><b>See what's inside.</b> Hover the notch and your windows orbit the hole. Click one to bring it back now.</td>
</tr>
</table>

- **Swallow everything.** <kbd>⇧</kbd><kbd>⌃</kbd><kbd>⌥</kbd><kbd>K</kbd> clears the screen in one go, and the windows return together.
- **Focus for 25 or 50 minutes.** Every window goes in, the notch counts down, and a chime brings them back.
- **No interruptions mid-sentence.** A window that's due waits until you've stopped typing and clicking for two seconds.
- **Now playing.** Track and controls for Music and Spotify, with bars in the notch while a song plays.
- **Battery.** The notch flashes the charge when you plug in, and again at 20%.
- **Your rules.** Choose from four shortcuts, and list the apps it should never touch.

| Input | Action |
|---|---|
| <kbd>⌃</kbd><kbd>⌥</kbd><kbd>K</kbd> | Swallow the front window |
| <kbd>⇧</kbd><kbd>⌃</kbd><kbd>⌥</kbd><kbd>K</kbd> | Swallow every window on screen |
| <kbd>1</kbd>–<kbd>6</kbd> | Choose when it comes back |
| <kbd>Esc</kbd> | Give it straight back |
| Hover the notch | Open the panel and Settings |

## FAQ

<details>
<summary><b>What if the app quits or crashes while it holds my windows?</b></summary>

Quitting puts every window back first. The list of held windows is also saved to disk as each one goes in, so after a crash you can reopen BloodyNotch and they return on schedule.
</details>

<details>
<summary><b>What if I close the app whose window is inside?</b></summary>

BloodyNotch reopens that app when the window is due, along with its document if macOS shared the document's address.
</details>

<details>
<summary><b>Does it send anything anywhere?</b></summary>

No. There is no network code in the app. It keeps two files in `~/Library/Application Support/BloodyNotch`: the windows it is holding and your settings.
</details>

<details>
<summary><b>Do I need a Mac with a notch?</b></summary>

It's made for one. On a screen without a notch it draws a slim pill at the top centre instead. That mode and multi-display setups have had little testing, so please [report what you see](https://github.com/kpostaagasi/bloodynotch/issues/new/choose).
</details>

<details>
<summary><b>What can't it do?</b></summary>

- Swallow full-screen windows, or windows on another Space
- Run on Intel Macs
- See music playing in a browser tab
- Fully hide the Dock's own minimize animation. If the app has other windows open, you may see a brief streak in the bottom-right corner
</details>

<details>
<summary><b>How do I uninstall it?</b></summary>

Choose Quit in the panel so your windows come back, then run `brew uninstall --zap --cask bloodynotch`, or delete the app and the folder above.
</details>

## How it works

The window you see falling is a snapshot cut into a 33 × 25 grid. Each point is pulled toward the notch with a gravity ease and a twist. Points near the notch leave first, which is why the window stretches before it goes. A Metal shader plays the 48 frames on a transparent overlay while the real window is put away underneath.

The app is written in [Blood](https://github.com/anomalyco/blood), a young systems language, with an Objective-C bridge for the macOS APIs.

| File | Holds |
|---|---|
| [`main.blood`](main.blood) | State, phases and the event loop |
| [`items.blood`](items.blood) | Return times and countdowns |
| [`warp.blood`](warp.blood) | The fall, as a grid of points |
| [`view.blood`](view.blood) | Everything drawn in the notch |
| [`bridge.blood`](bridge.blood), [`native/bridge.m`](native/bridge.m) | Accessibility, ScreenCaptureKit, Metal, hotkeys, music, power |

### Build from source

You need Blood 0.0.25 and the Xcode Command Line Tools.

```sh
git clone https://github.com/kpostaagasi/bloodynotch && cd bloodynotch
blood pkg fetch
blood test             # 29 tests; your windows are not touched
./tools/install.sh     # builds, signs and copies to ~/Applications
```

## Roadmap

- [x] Return at a time, or when an app opens
- [x] Swallow all, Focus 25 / 50, now playing, battery
- [x] Settings, shortcut choices, ignore list
- [ ] File shelf: drop a file in the notch, drag it out later
- [ ] Bring a terminal back when its command finishes
- [ ] Bring windows back on a chosen Wi-Fi network

Have an idea? [Start a discussion](https://github.com/kpostaagasi/bloodynotch/discussions). Want to build one? See [CONTRIBUTING.md](CONTRIBUTING.md).

## Related projects

[boring.notch](https://github.com/TheBoredTeam/boring.notch) for media and a file shelf, [NotchDrop](https://github.com/Lakr233/NotchDrop) for AirDrop, [EventHorizon](https://github.com/Zapeman02/EventHorizon) for a black hole that eats files, and [bring-later](https://github.com/shivashis-adhikari/bring-later) for another take on snoozing windows.

## License

[MIT](LICENSE) © 2026 Kamil Postaağası
