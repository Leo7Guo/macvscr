# Remote-desktop FPS benchmark helper

These are **manual benchmark helpers**, not XCTest cases. They reproduce the
"encode load" measurement used to decide whether a smaller virtual display
helps a laggy RustDesk / screen-sharing session.

## Why a synthetic load?

An idle desktop produces almost no frames, so CPU numbers are meaningless.
`load_window.swift` opens a borderless floating window and repaints it ~25×/s.
With that constant change, the remote tool must capture + encode every frame,
so its CPU usage becomes a stable, comparable proxy for encode cost. Real
in-session FPS is often not readable (RustDesk's Flutter quality monitor is
opaque to Accessibility and `screencapture` needs Screen Recording permission),
so encoder CPU + encode-failure count are the objective metrics.

## Usage

Run these **on the Mac that hosts the virtual display** (the server side),
while a remote client is actively connected and showing the screen.

1. Pick a resolution / HiDPI state via the tray menu or `config.json`, and
   confirm the live mode:

   ```bash
   swift -e 'import CoreGraphics; let d=CGMainDisplayID(); if let m=CGDisplayCopyDisplayMode(d){print("\(m.width)x\(m.height) phys=\(m.pixelWidth)x\(m.pixelHeight) hz=\(m.refreshRate)")}'
   ```

2. Run the benchmark (3 samples, ~9 s):

   ```bash
   bash Tests/measure_fps.sh
   ```

3. Repeat at the other density and compare `RustDesk %CPU` and the
   `encode fail` / `RAM encode failed` counters.

Scripts assume:

- RustDesk server log at `~/Library/Logs/RustDesk/server/RustDesk_rCURRENT.log`
- `ssh` to `localhost` works for `top` (the tool sandbox can hide `ps`/`top`)
- optional: host alias `sss` for the remote client's `Set fps to N` log line
  (a **requested** value, not measured FPS — informative only)

## Reference result (2026-11-29, x86_64 Mac mini, RustDesk 1.5.3)

| Display | Physical pixels | RustDesk encode CPU (3 samples) | Mean |
|---|---|---|---|
| 852×1018 @2x | 1704×2036 (3.47 MP) | 79.1 / 84.5 / 77.2 % | ~80 % |
| 852×1018 @1x | 852×1018 (0.87 MP) | 25.5 / 23.1 / 26.5 % | ~25 % |

Cutting physical pixels ~75% cut encoder CPU ~69%. See
`docs/2026-11-29-fps-analysis.md` for the full investigation.
