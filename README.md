<div align="center">

<img src="docs/logo.png" width="116" alt="BloodyNotch icon: a notch filled with blood">

# BloodyNotch

**One notch for everything: music, calendar, files, volume, your agents.<br>It also drinks your windows and gives them back on time.**

[![Release](https://img.shields.io/github/v/release/kpostaagasi/bloodynotch?style=flat-square&color=dc1f3a&label=release)](https://github.com/kpostaagasi/bloodynotch/releases/latest)
[![Check](https://img.shields.io/github/actions/workflow/status/kpostaagasi/bloodynotch/check.yml?branch=main&style=flat-square&label=check)](https://github.com/kpostaagasi/bloodynotch/actions/workflows/check.yml)
![macOS 15 or later](https://img.shields.io/badge/macOS-15%2B-black?style=flat-square&logo=apple)
[![Written in Blood](https://img.shields.io/badge/written_in-Blood-7a0e22?style=flat-square)](https://github.com/anomalyco/blood)
[![MIT license](https://img.shields.io/github/license/kpostaagasi/bloodynotch?style=flat-square&color=555)](LICENSE)

<img src="docs/tilt.webp" width="860" alt="The lid of a MacBook dips from 110 to 88 degrees. Six windows turn to blood one after another and run into the notch. The lid rises and they climb out again."><br>
<sub>The screen is recorded from the app, the MacBook around it is drawn.</sub>

[**Download for Mac**](https://github.com/kpostaagasi/bloodynotch/releases/latest/download/BloodyNotch.zip) · [Homebrew](#install) · [Its own tricks](#its-own-tricks) · [Your agents](#your-agents) · [The everyday parts](#the-everyday-parts) · [How it works](#how-it-works)

</div>

There's an angle sensor in the hinge of your MacBook. Dip the lid a little and every window on the screen runs into the notch. Lift it and they climb out again.

Notch apps usually do one thing each, and you can only run one of them. BloodyNotch does the everyday jobs in one native app: music, your day, files, volume and brightness. It also keeps an eye on your coding agents, and lets you answer them.

It's free, notarized by Apple, and goes online by itself for one thing only: asking GitHub for a new version. You can switch that off.

## Install

Needs macOS 15 or later on Apple silicon.

```sh
brew tap kpostaagasi/tap
brew trust kpostaagasi/tap      # Homebrew asks once for third-party taps
brew install --cask bloodynotch
```

Or [download the zip](https://github.com/kpostaagasi/bloodynotch/releases/latest/download/BloodyNotch.zip), unzip it and drag **BloodyNotch.app** to Applications.

## Its own tricks

<table>
<tr>
<td width="50%"><img src="docs/demo.webp" alt="A document turns to blood and drains into the notch, which asks when it should come back. Later the open notch shows it floating in a pool. One click and the document climbs out again."></td>
<td width="50%"><img src="docs/done.webp" alt="A terminal with a working agent drains into the notch. When the agent is done, a drop with a check appears and the terminal climbs out by itself."></td>
</tr>
<tr>
<td valign="top"><b>Swallow.</b> Press <kbd>⌃</kbd><kbd>⌥</kbd><kbd>K</kbd> and the window in front drains into the notch. Or carry it there by hand. Say when you want it back, or fish it out of the pool any time.</td>
<td valign="top"><b>Back when it's done.</b> Swallow a terminal and press 7. It climbs out when the command finishes or the agent stops. Keys 1 to 6 are times, 8 waits for an app to open.</td>
</tr>
<tr>
<td width="50%"><img src="docs/pulse.webp" alt="A heartbeat beside the notch goes flat and runs together into a drop with a check, and the notch says Codex is waiting. The open notch shows a heart monitor for each of three agents, two of them beating."></td>
<td width="50%"><img src="docs/vampires.png" alt="Blood vessels run from the battery into four app icons, thickest into the one that uses the most power"></td>
</tr>
<tr>
<td valign="top"><b>Pulse.</b> Every AI agent in your terminals gets a heart monitor. The beats are real, one for each second its screen moved. When it stops, the line runs together into a drop with a check: your turn. Nothing to set up.</td>
<td valign="top"><b>Vampires.</b> Click the charge to see which apps drink your battery right now, in watts. Point at one and drive a stake through it.</td>
</tr>
<tr>
<td width="50%"><img src="docs/ransom.png" alt="The notch says: First, send the invoice. That was the deal."></td>
<td width="50%"><img src="docs/nosebleed.webp" alt="A drop of blood wells up under the closed notch, breaks off, splashes on the window below and runs down over its edge"></td>
</tr>
<tr>
<td valign="top"><b>Ransom.</b> Press 9 and pick a reminder. The notch keeps the window until you tick that off, on this Mac or on your phone.</td>
<td valign="top"><b>Nosebleed.</b> When your Mac runs hot, the notch bleeds on whatever window is under it.</td>
</tr>
<tr>
<td width="50%"><img src="docs/shock.png" alt="The notch says: Safari has no pulse. Beside it a flat line, and a button to hold for a shock."></td>
<td width="50%"><img src="docs/heart.png" alt="The closed notch with a red heart on the left and 1 min on the right"></td>
</tr>
<tr>
<td valign="top"><b>Shock.</b> An app that has stopped answering goes flat. Hold the button to quit it and open it again. What it hadn't saved may be lost.</td>
<td valign="top"><b>Heart.</b> It starts beating ten minutes before a meeting, and gets faster until it's time.</td>
</tr>
</table>

## Your agents

<table>
<tr>
<td width="50%"><img src="docs/ask.png" alt="Hermes asks which seat you want. Three numbered answers, and a line to answer in your own words."></td>
<td width="50%"><img src="docs/permission.png" alt="Claude Code asks whether it may run npm ci and npm run build. The whole command is shown above four numbered answers."></td>
</tr>
<tr>
<td valign="top"><b>Answer.</b> A question shows up in the notch. Press <kbd>⌃</kbd><kbd>⌥</kbd><kbd>J</kbd>, then a number, or write your own answer.</td>
<td valign="top"><b>Allow or refuse.</b> You see the command before you say yes. Nothing is pressed if the question has changed in the meantime.</td>
</tr>
<tr>
<td width="50%"><img src="docs/work.png" alt="Hermes at work: its last sentence, what it looks up, its heartbeat, and a line to say something to it"></td>
<td width="50%"><img src="docs/task.png" alt="A new task for Hermes with a window and a file attached"></td>
</tr>
<tr>
<td valign="top"><b>Follow.</b> Read what an agent does and what it said last, and tell it something while it works.</td>
<td valign="top"><b>Hand over.</b> Write a task for Hermes, or hold <kbd>⌃</kbd><kbd>⌥</kbd><kbd>J</kbd> and say it. A window you hand over waits in the notch and comes back with the answer.</td>
</tr>
</table>

How much works depends on where the agent runs:

| Agent | Pulse | Steps and last words | Answer and write from the notch |
|---|:---:|:---:|:---:|
| [Hermes Agent](https://hermes-agent.nousresearch.com), on this Mac or your other machines | ✓ | ✓ | ✓ |
| Claude Code, OpenCode and others in Herdr Core | ✓ | the screen, while it waits for you | ✓ |
| Claude Code, Codex, OpenCode, omp, Pi, Antigravity in a terminal | ✓ | ✓ | |
| [Every other agent it knows](#faq) | ✓ | | |

Nothing is installed in your agents and none of their settings are touched. Questions with several boxes to tick are shown in the notch and answered where the agent is.

**Hermes on this Mac** is found by itself while the Hermes app is open or `hermes gateway install` has been run. Machines you added in Hermes Desktop are listed under Settings, Agents, and stay off until you switch them on.

**Hermes can use the notch as well**, once you add [its plugin](hermes-plugin). It can then leave you a line, or ask you something from a scheduled job. Moving your windows needs a switch of its own.

```sh
hermes plugins install kpostaagasi/bloodynotch#hermes-plugin --enable
```

## The everyday parts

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
<td width="50%"><img src="docs/shelf.webp" alt="Two files are dragged into the notch, which fills with blood as they come near. One is dragged out again onto the desktop."></td>
<td width="50%"><img src="docs/closed.png" alt="Eight closed notches showing music, a heartbeat, a drop with a check, volume, focus time, the next window, a meeting and the charge"></td>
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
- **Yours.** Every part has a switch. Keep the ones you use, pick a shortcut, and list the apps the notch should never touch.
- **Small things.** A mirror for a last look before a call, a switch that keeps the Mac awake, reminders you can tick off, the charge when you plug in.
- **Quiet in full screen.** Films and slides keep the notch to themselves; only levels, focus time and the next meeting still show.

| Input | Action |
|---|---|
| Rest the pointer on the notch, or swipe down on it with two fingers | Open |
| Swipe left or right in the open notch | Turn the page |
| <kbd>⌃</kbd><kbd>⌥</kbd><kbd>K</kbd> | Swallow the window in front |
| <kbd>⇧</kbd><kbd>⌃</kbd><kbd>⌥</kbd><kbd>K</kbd> | Swallow every window on screen |
| Dip the lid, once you've turned it on | Pour every window in; lift the lid and they return |
| Drag a window to the notch | Swallow it |
| <kbd>⌃</kbd><kbd>⌥</kbd><kbd>J</kbd> | Answer the agent that asks, or write a new task. Hold it to speak |
| <kbd>⌃</kbd><kbd>⌥</kbd><kbd>K</kbd>, then <kbd>⌃</kbd><kbd>⌥</kbd><kbd>J</kbd> | Hand the window to Hermes |
| <kbd>1</kbd> to <kbd>9</kbd> | Choose when it comes back, or an answer |
| <kbd>Esc</kbd> | Give it straight back |
| Drag a file to the notch | Put it on the shelf, or on the right half to give it to Hermes |

## Permissions

macOS asks for each one the first time you use the part that needs it. Everything else works without them.

| Permission | What for |
|---|---|
| Accessibility | Putting windows away and bringing them back; the volume and brightness keys |
| Screen Recording | Drawing the window as it falls. The picture stays in memory |
| Calendar, Reminders | Your day beside the player; ransom |
| Camera | The mirror, only while it's open |
| Microphone, Speech Recognition | Speaking a task, only while you hold the key. Your Mac turns it into text by itself |

## FAQ

<details>
<summary><b>What if the app quits or crashes while it holds my windows?</b></summary>

Quitting puts every window back first. The list of held windows is also saved to disk as each one goes in, so after a crash you can reopen BloodyNotch and they return on schedule.
</details>

<details>
<summary><b>What if I close the app whose window is inside?</b></summary>

BloodyNotch reopens that app when the window is due, along with its document if macOS shared the document's address. If you've opened it again yourself, the window with that document goes back to its old place.
</details>

<details>
<summary><b>How does it know what an agent is doing?</b></summary>

macOS notes when each terminal was last written to and last typed into. An agent at work draws all the time, even while it waits for a command. One that is done, or has a question, draws nothing. BloodyNotch looks at those two times once a second. That's the pulse, and it works for every agent below.

What an agent is doing and what it said comes from the journal it keeps on your Mac. BloodyNotch reads the end of that file, only after the terminal has moved. An agent in Herdr Core that waits for you has its screen read, so that the question can be shown. Hermes tells it over its own gateway. "Agents have a pulse" under Settings, Agents switches all of this off.

It knows Claude Code, Codex, OpenCode, omp, Pi, Hermes, Antigravity, Gemini, DeepSeek Harness, Cursor, Copilot, Amp, Droid, Goose, Aider, Crush, Qwen Code, Kimi, Grok, Kiro, Cline, Kilo Code, Auggie and OpenHands by name. Agents kept on other machines with Herdr Core show up too. Missing yours? It's one line in [`pulse.blood`](pulse.blood).
</details>

<details>
<summary><b>Which Macs can be tilted?</b></summary>

MacBooks with an angle sensor in the hinge. That's most of them with Apple silicon, but not the first Air or the 13-inch Pro. Settings, Tricks shows the angle if yours has one. Tilting is off until you switch it on, and closing the lid or moving the screen slowly does nothing.
</details>

<details>
<summary><b>How exact are the watts?</b></summary>

They are the processor energy macOS counts for an app and its helpers. The display and the graphics chip are not in there, so take them as a ranking.
</details>

<details>
<summary><b>Does it send anything anywhere?</b></summary>

Not to me or to anybody you haven't chosen. What you write, say or hand to an agent goes to that agent, and from there to the model you use with it. A window handed over goes as a picture, with its title and the address of its document. Hermes on another machine is reached through ssh, with the keys you already have.

Apart from that, once a day the app you download asks GitHub whether there is a new version, and it fetches one only after you click. That request looks like any download: GitHub sees your IP address and the version you run. Switch it off under Settings, About. A copy you build yourself has no updater.

It keeps its settings, the list of held windows and the shelf in `~/Library/Application Support/BloodyNotch`.
</details>

<details>
<summary><b>How does it update?</b></summary>

The notch mentions a new version once, and Settings, About has a button for it. One click fetches it, checks its signature, brings your windows back and restarts the app. Your settings and permissions stay. Updates come through [Sparkle](https://sparkle-project.org), so `brew upgrade` leaves the app alone. Versions up to 0.4.0 can't do this yet and have to be replaced once by hand or with `brew upgrade --cask bloodynotch`.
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
- Bring back what an app hadn't saved when you shocked it
- Tick several boxes in an agent's question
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

The pulse comes from two dates every terminal device carries, the last write and the last read. The lid is a sensor in the hinge that answers with whole degrees; the app asks it a few times a second, and at every frame while the lid moves.

An agent's question in Herdr Core is read off its screen and answered with a key. Before that key is pressed, the screen is read again, and every line you saw has to be there still.

The app is written in [Blood](https://github.com/anomalyco/blood), a young systems language, with Objective-C for the macOS APIs. In the interface everything red is a liquid, and it moves only while something is going on.

| File | Holds |
|---|---|
| [`main.blood`](main.blood), [`model.blood`](model.blood) | State, phases and the event loop |
| [`items.blood`](items.blood) | Return times and countdowns |
| [`update.blood`](update.blood) | New versions |
| [`warp.blood`](warp.blood) | The fall, as a grid of points |
| [`pulse.blood`](pulse.blood), [`tilt.blood`](tilt.blood), [`vampires.blood`](vampires.blood), [`nosebleed.blood`](nosebleed.blood) | The tricks |
| [`doing.blood`](doing.blood), [`talk.blood`](talk.blood) | What agents do and ask; writing and answering |
| [`arrest.blood`](arrest.blood), [`heart.blood`](heart.blood) | Shocks; the heart before a meeting |
| [`view.blood`](view.blood), [`pages.blood`](pages.blood), [`talk_page.blood`](talk_page.blood) | Everything drawn in the notch |
| [`theme.blood`](theme.blood), [`liquid.blood`](liquid.blood) | Colours and controls; pools, drips, veins and drops |
| [`native/`](native) | Windows, music, sound, calendar, shelf, camera, terminals, agents, speech, lid and power |
| [`hermes-plugin/`](hermes-plugin) | The tool with which Hermes uses the notch |

### Build from source

You need Blood 0.0.25 and the Xcode Command Line Tools.

```sh
git clone https://github.com/kpostaagasi/bloodynotch && cd bloodynotch
blood pkg fetch
blood test             # 164 tests; your windows are not touched
./tools/install.sh     # builds, signs and copies to ~/Applications
```

## Roadmap

- [x] Windows that return at a time, when an app opens, when the work is done or when a reminder is ticked off
- [x] Music from any app, calendar and reminders, file shelf, volume and brightness
- [x] A pulse for agents, tilt to pour, vampires
- [x] Answers and tasks for agents, shocks for apps that hang
- [ ] Go to the exact terminal tab an agent lives in
- [ ] Bring windows back on a chosen Wi-Fi network
- [ ] The player on the lock screen

Have an idea? [Start a discussion](https://github.com/kpostaagasi/bloodynotch/discussions). Want to build one? See [CONTRIBUTING.md](CONTRIBUTING.md).

## Thanks

[boring.notch](https://github.com/TheBoredTeam/boring.notch) showed how much a notch can hold; no code comes from it. [mediaremote-adapter](https://github.com/ungive/mediaremote-adapter) found the way through Perl. [NotchDrop](https://github.com/Lakr233/NotchDrop), [EventHorizon](https://github.com/Zapeman02/EventHorizon) and [bring-later](https://github.com/shivashis-adhikari/bring-later) are worth a look too. The numbers are set in [Anton](https://github.com/googlefonts/AntonFont), under the [Open Font License](assets/Anton-OFL.txt).

## License

[MIT](LICENSE) © 2026 Kamil Postaağası
