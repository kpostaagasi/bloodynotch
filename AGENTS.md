# BloodyNotch, for coding agents

A macOS notch app written in [Blood](https://github.com/anomalyco/blood), with Objective-C for the macOS APIs. Run `blood check` and `blood test` after every edit; on a fresh clone run `blood pkg fetch` first.

## Where things are

- `main.blood`: the event loop, every message, timers, saving and loading.
- `model.blood`: the app's state and what follows from it. `items.blood`: held windows and their return times.
- `view.blood`, `pages.blood`: what is drawn. `theme.blood`: colours, type and shared controls. `liquid.blood`: everything red.
- `warp.blood`: the mesh a falling window follows.
- `pulse.blood`: which agents are at work, told from terminals that move, and their heart monitor. `tilt.blood`: when a dip of the lid pours. `vampires.blood`: who uses the battery. `nosebleed.blood`: the drop under a hot notch, as an outline that is filled in rows.
- `bridge.blood` declares the `Mac` service, `native/` implements it.

## Rules

- Black is the hardware, cream is text, and everything red is a liquid that moves only while something is going on. At rest the app draws nothing.
- macOS stays behind the `Mac` service, so tests run against `CalmMac` and never touch the machine. A new operation goes in four places: the service, the `extern service`, the live layer and `CalmMac`.
- One canvas holds 128 triangles and 256 strokes. Whatever comes after that is dropped without an error.
- No network code.

## Looking at it

- `BLOODYNOTCH_SHOTS=<folder> ./build/bloodynotch` draws every screen to a PNG without opening a window.
- `BLOODYNOTCH_DEMO=1` starts the app with sample data. Terminals, lid and heat are then not read; they follow distributed notifications named `com.kpostaagasi.bloodynotch.stage` whose object is an event, such as `lid:90`.
