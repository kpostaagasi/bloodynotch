<div align="center">

<img src="docs/logo.png" width="116" alt="BloodyNotch icon: a notch filled with blood">

# BloodyNotch

**One notch for everything: music, calendar, files, volume, brightness.<br>It also drinks your windows and gives them back on time.**

[![Release](https://img.shields.io/github/v/release/kpostaagasi/bloodynotch?style=flat-square&color=dc1f3a&label=release)](https://github.com/kpostaagasi/bloodynotch/releases/latest)
[![Check](https://img.shields.io/github/actions/workflow/status/kpostaagasi/bloodynotch/check.yml?branch=main&style=flat-square&label=check)](https://github.com/kpostaagasi/bloodynotch/actions/workflows/check.yml)
![macOS 15 or later](https://img.shields.io/badge/macOS-15%2B-black?style=flat-square&logo=apple)
[![Written in Blood](https://img.shields.io/badge/written_in-Blood-7a0e22?style=flat-square)](https://github.com/anomalyco/blood)
[![MIT license](https://img.shields.io/github/license/kpostaagasi/bloodynotch?style=flat-square&color=555)](LICENSE)

<img src="docs/demo.gif" width="860" alt="A song shows up in the notch. A document window turns to blood and drains into it, and a panel asks when it should come back. The open notch shows the player and the day, then a pool where the window floats. One click and the window climbs out again.">

[**Download for Mac**](https://github.com/kpostaagasi/bloodynotch/releases/latest/download/BloodyNotch.zip) · [Homebrew](#install) · [What it does](#what-it-does) · [How it works](#how-it-works) · [Roadmap](#roadmap)

</div>

Notch apps usually do one thing each, and you can only run one of them. BloodyNotch puts the useful ones in a single native app, then adds something of its own: press <kbd>⌃</kbd><kbd>⌥</kbd><kbd>K</kbd> and the window in front drains into the notch until the moment you want it back.

It's free, notarized by Apple, and has no network code.

## Install

Needs macOS 15 or later on Apple silicon.

```sh
brew tap kpostaagasi/tap
brew trust kpostaagasi/tap      # Homebrew asks once for third-party taps
brew install --cask bloodynotch
```

Or [download the zip](https://github.com/kpostaagasi/bloodynotch/releases/latest/download/BloodyNotch.zip), unzip it and drag **BloodyNotch.app** to Applications.

## What it does

<table>
<tr>
<td width="50%"><img src="docs/now.png" alt="Player with cover, progress and controls beside today's events"></td>
<td width="50%"><img src="docs/pool.png" alt="Four app icons floating in a pool of blood, each with the time it comes back"></td>
</tr>
<tr>
<td valign="top"><b>Now.</b> Whatever is playing, from any app or browser tab, next to what's left of your day. Join the next call from here.</td>
<td valign="top"><b>Pool.</b> The windows it holds float on what the notch has drunk, each with its return time. Click one to have it now.</td>
</tr>
<tr>
<td width="50%"><img src="docs/picker.png" alt="Panel asking when Safari should come back, with six numbered answers"></td>
<td width="50%"><img src="docs/settings.png" alt="Settings with a switch for every feature"></td>
</tr>
<tr>
<td valign="top"><b>Later.</b> Press 1 to 6: in 20 minutes, this evening, on Monday, or when a certain app opens.</td>
<td valign="top"><b>Yours.</b> Every part has a switch. Keep the ones you use, pick a shortcut, and list the apps the notch should never touch.</td>
</tr>
<tr>
<td width="50%"><img src="docs/shelf.gif" alt="Two files are dragged into the notch, which fills with blood as they come near. One is dragged out again onto the desktop."></td>
<td width="50%"><img src="docs/closed.png" alt="Six closed notches showing music, volume, focus time, the next window, a meeting and the charge"></td>
</tr>
<tr>
<td valign="top"><b>Shelf.</b> Drag files onto the notch and they wait there, even after a restart. Drag them out again, or send the lot with AirDrop.</td>
<td valign="top"><b>Closed.</b> The notch shows one thing at a time, whichever matters most right now, and nothing when there is nothing to say.</td>
</tr>
</table>

- **Volume and brightness.** The keys show their level in the notch, and the system's own panel stays away.
- **Focus for 25 or 50 minutes.** Every window goes in, the notch counts down, and a chime brings them all back.
- **No interruptions mid-sentence.** A window that's due waits until you've stopped typing and clicking for two seconds.
- **Audio devices.** See when your headphones take over, and switch the output beside the player.
- **Small things.** A mirror for a last look before a call, a switch that keeps the Mac awake, reminders you can tick off, the charge when you plug in.
- **Quiet in full screen.** Films and slides keep the notch to themselves; only levels, focus time and the next meeting still show.

| Input | Action |
|---|---|
| Rest the pointer on the notch, or swipe down on it with two fingers | Open |
| Swipe left or right in the open notch | Turn the page |
| <kbd>⌃</kbd><kbd>⌥</kbd><kbd>K</kbd> | Swallow the window in front |
| <kbd>⇧</kbd><kbd>⌃</kbd><kbd>⌥</kbd><kbd>K</kbd> | Swallow every window on screen |
| <kbd>1</kbd> to <kbd>6</kbd> | Choose when it comes back |
| <kbd>Esc</kbd> | Give it straight back |
| Drag a file to the notch | Put it on the shelf |

## Permissions

macOS asks for each one the first time you use the part that needs it. Everything else works without them.

| Permission | What for |
|---|---|
| Accessibility | Putting windows away and bringing them back; the volume and brightness keys |
| Screen Recording | Drawing the window as it falls. The picture stays in memory |
| Calendar, Reminders | Your day beside the player |
| Camera | The mirror, only while it's open |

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

No. There is no network code in the app. It keeps its settings, the list of held windows and the shelf in `~/Library/Application Support/BloodyNotch`.
</details>

<details>
<summary><b>Do I need a Mac with a notch?</b></summary>

It's made for one. On a screen without a notch it draws a slim pill at the top centre instead. That mode and multi-display setups have had little testing, so please [report what you see](https://github.com/kpostaagasi/bloodynotch/issues/new/choose).
</details>

<details>
<summary><b>Can I run it next to another notch app?</b></summary>

Two apps can't share one notch, so quit the other one first.
</details>

<details>
<summary><b>What can't it do?</b></summary>

- Swallow full-screen windows, or windows on another Space
- Run on Intel Macs
- Change the brightness of a display that only listens to its own buttons
- Fully hide the Dock's own minimize animation. If the app has other windows open, you may see a brief streak in the bottom-right corner
</details>

<details>
<summary><b>How do I uninstall it?</b></summary>

Open the notch, choose Settings, then Quit BloodyNotch, so your windows come back. Then run `brew uninstall --zap --cask bloodynotch`, or delete the app and the folder above.
</details>

## How it works

The window you see falling is a snapshot cut into a 33 × 25 grid. Each point is pulled toward the notch with a gravity ease and a twist. Points near the notch leave first, which is why the window stretches before it goes. A Metal shader plays the 48 frames on a transparent overlay, turning them red on the way, while the real window is put away underneath.

macOS tells only its own programs what other apps are playing. Perl happens to be one of those programs, so a small library runs inside `/usr/bin/perl`, asks the question there and passes on the answer.

The app is written in [Blood](https://github.com/anomalyco/blood), a young systems language, with Objective-C for the macOS APIs. In the interface everything red is a liquid, and it moves only while something is going on.

| File | Holds |
|---|---|
| [`main.blood`](main.blood), [`model.blood`](model.blood) | State, phases and the event loop |
| [`items.blood`](items.blood) | Return times and countdowns |
| [`warp.blood`](warp.blood) | The fall, as a grid of points |
| [`view.blood`](view.blood), [`pages.blood`](pages.blood) | Everything drawn in the notch |
| [`theme.blood`](theme.blood), [`liquid.blood`](liquid.blood) | Colours and controls; pools, drips, veins and drops |
| [`native/`](native) | Windows, music, sound, calendar, shelf and camera |

### Build from source

You need Blood 0.0.25 and the Xcode Command Line Tools.

```sh
git clone https://github.com/kpostaagasi/bloodynotch && cd bloodynotch
blood pkg fetch
blood test             # 48 tests; your windows are not touched
./tools/install.sh     # builds, signs and copies to ~/Applications
```

## Roadmap

- [x] Windows that return at a time, or when an app opens
- [x] Music from any app, calendar and reminders, file shelf, volume and brightness
- [ ] Bring a terminal back when its command finishes
- [ ] Bring windows back on a chosen Wi-Fi network
- [ ] The player on the lock screen

Have an idea? [Start a discussion](https://github.com/kpostaagasi/bloodynotch/discussions). Want to build one? See [CONTRIBUTING.md](CONTRIBUTING.md).

## Thanks

[boring.notch](https://github.com/TheBoredTeam/boring.notch) showed how much a notch can hold; no code comes from it. [mediaremote-adapter](https://github.com/ungive/mediaremote-adapter) found the way through Perl. [NotchDrop](https://github.com/Lakr233/NotchDrop), [EventHorizon](https://github.com/Zapeman02/EventHorizon) and [bring-later](https://github.com/shivashis-adhikari/bring-later) are worth a look too. The numbers are set in [Anton](https://github.com/googlefonts/AntonFont), under the [Open Font License](assets/Anton-OFL.txt).

## License

[MIT](LICENSE) © 2026 Kamil Postaağası
