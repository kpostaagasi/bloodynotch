# BloodyNotch

A black hole in the MacBook notch. It swallows the window you don't want to deal with now and gives it back at the right moment. Written in [Blood](https://github.com/anomalyco/blood) 0.0.25 with a small Objective-C bridge.

- **⌃⌥K** swallows the front window. Then press **1–6** to say when it should return: in a while, tonight, tomorrow, or when an app opens. **Esc** gives it straight back.
- Hover the notch to see what is inside. Click a planet to call its window back now.
- A scheduled window waits until you stop typing for two seconds, so it never steals the keyboard mid-word.
- No answer within 30 seconds: the window stays inside until you call it.
- Quitting from the panel returns every window.

## Build

Needs an Apple silicon Mac with macOS 15, Xcode Command Line Tools and Blood 0.0.25.

```sh
./tools/install.sh        # builds, signs and copies to ~/Applications
blood test                # no windows are touched
```

It asks for Accessibility (to move other apps' windows) and Screen Recording (to picture the window for the animation). Pictures stay in memory; nothing leaves the Mac.

## Layout

| File | Holds |
|---|---|
| `main.blood` | state, phases, the event loop |
| `items.blood` | scheduling: choices, due times, wording |
| `warp.blood` | the falling animation, as a grid of points |
| `view.blood` | everything drawn in the notch |
| `bridge.blood` | the `Mac` service, its live layer and the C imports |
| `native/bridge.m` | Accessibility, ScreenCaptureKit, global keys, Metal playback |

Swallowed windows are listed in `~/Library/Application Support/BloodyNotch/items.json`. For scripts, `kill -USR1` is the shortcut and `kill -USR2` toggles the orbit.

## Limits

- Full-screen windows and windows on another Space can't be swallowed.
- If the app quits meanwhile, its window returns by reopening the app and, when known, its document.
- Blood is pre-alpha: pin the compiler and expect upgrades to need changes.
