# macvscr

A macOS menu-bar tool that creates **controllable virtual displays** — arbitrary resolution, HiDPI (Retina `@2x`), aspect ratio, and iMac presets. It unblocks HiDPI screen-sharing on headless Macs (e.g. a Mac mini with no monitor attached), where the session is otherwise locked to 1920×1080 non-HiDPI.

[简体中文](README.zh-CN.md) · npm: **[macvscr](https://www.npmjs.com/package/macvscr)** · command: `macvscr`

![macvscr tray menu — logical resolution with the HiDPI physical size in parentheses](https://raw.githubusercontent.com/Gaubee/macvscr/main/screenshot/menu.png)

## Install

```bash
npx -y macvscr@latest setup     # zero-install: stable binary + shell alias + login LaunchAgent
# or
npm install -g macvscr && macvscr setup
```

Requires macOS 13+ on Apple Silicon (arm64) or Intel (x86_64).

## Three ways to run (progressive)

| Mode | Command | Behavior | Stop |
|---|---|---|---|
| ① Foreground | `macvscr` *(default)* or `macvscr run` | occupies the terminal, prints guidance; **Ctrl+C** to quit | Ctrl+C |
| ② Background | `macvscr run -d` | detached; the terminal returns immediately | `macvscr stop` |
| ③ Login service | `macvscr setup` | LaunchAgent — runs at login, restarts on crash | `macvscr stop` / `macvscr uninstall` |

```bash
macvscr                                  # foreground, default 3440×1440 @2x
macvscr --auto                           # adapt: main display physical pixels / 2, @2x
macvscr --width 2560 --ratio 16:9 --hidpi
macvscr --width 899 --height 1096 --no-hidpi   # low-GPU mode for remote desktop
macvscr run -d --width 2560 --ratio 16:9
macvscr setup --auto                     # login agent + adaptive (5120×2880 → 2560×1440 @2x)
macvscr setup --width 2560 --ratio 16:9
macvscr status | stop | start | restart | uninstall
```

`--auto` reads the main display's physical pixels and halves them for a Retina
logical workspace: `5120×2880 → 2560×1440 @2x`. On a headless Mac (only a small
framebuffer, no real panel) it falls back to the 5K-equivalent `2560×1440 @2x`.
Explicit `--width / --height / --ratio / --hidpi` override the derived values.
Flags pass through identically for `run` / `setup`; `stop` exits as before.

## Resolution model

Everything you type and see is in **logical pixels**; HiDPI (`@2x`) doubles the physical surface.

- `2560×1440 @2x` → logical workspace 2560×1440, physical 5120×2880 (the Retina way macOS describes a 5K iMac)
- `1920×1080` (HiDPI off) → logical = physical = 1920×1080
- `1200×960 @2x · 5:4`, `1000×1000 @2x · 1:1` → built-in presets in **Presets ▸** and **Width ▸** (physical 2400×1920 and 2000×2000)
- `1280×800 @2x · 13" MacBook` → native 13-inch MacBook Retina spec (physical 2560×1600, 16:10)
- `899×1096 @2x · Portrait` → portrait preset (physical 1798×2192, custom aspect)
- `2560×1080 @2x · UW` → ultrawide preset (physical 5120×2160, ~21:9)

The tray header shows both, so logical and physical are never confused.

## Menu bar

Click the display icon: **Presets ▸** (iMac sizes folded in with tails), **Width ▸ / Height ▸ / Aspect ▸** (each with a `Custom…` input dialog), **DPI ▸**, **Config ▸**, **Quit**. Width, height, and ratio are linked (width is the master axis). Switching rebuilds the display live — no restart.

**Config ▸** holds the **HiDPI**, **Headless** and **Launch at Login** switches together as checkboxes. They are real controls inside the menu, so the menu stays open after each click — tick or untick any of them in any order without the menu dismissing. Its **Refresh rate ▸** submenu (30/60/120 Hz) is also persisted to `config.json`. Over remote desktop software, a HiDPI dummy at 60 Hz can feel laggy because capture + software encoding is expensive — try **30 Hz** first: it halves the encode load with minimal visual difference for a remote session.

If it is still laggy, **turn off HiDPI**. This keeps the logical geometry (workspace size and text/icon sizes) exactly the same but drops the physical backing store to 1× — e.g. `899×1096 @2x` (3.94 MP) becomes `899×1096 @1x` (0.99 MP), a 75% cut in pixels the GPU must compose and the remote tool must encode. At a small remote window there is no visible Retina benefit to give up. Keep HiDPI on only when the remote window is shown near full screen.

Measured on an Intel Mac over RustDesk: switching the same `852×1018` display from `@2x` to `@1x` cut encoder CPU from ~80% to ~25%. A repeatable benchmark is in `Tests/FPS_BENCHMARK.md`; the full investigation is in `docs/2026-11-29-fps-analysis.md`.

**Launch at Login** is a checkbox that installs/removes a user LaunchAgent
(`~/Library/LaunchAgents/npm.macvscr.plist`) pointing at the stable
`~/.macvscr/macvscr.app`. It takes effect at your **next login** and doesn't
touch the currently running instance. It writes no resolution flags — the app
restores your last config (resolution, HiDPI, DPI, headless) from `config.json`.
This is equivalent to `macvscr setup`'s login service; the menu switch and the
CLI share one label and one state.

## Config files

All settings live under `~/.macvscr/` in your home directory:

| File | Contents |
|---|---|
| `~/.macvscr/config.json` | Last applied resolution / HiDPI / DPI / name / headless flag (restored on next launch). CLI flags override and persist. |
| `~/.macvscr/presets.json` | Custom presets you add via **Manage Custom Presets…**. |

Full teardown: `macvscr uninstall` (removes the LaunchAgent, `~/.macvscr/`, and the shell alias).

## Headless / Screen Sharing

1. On the headless Mac, run `macvscr setup` and pick a preset from the menu bar.
2. From another Mac, connect via Screen Sharing → **View** menu → select the dummy.
3. The remote session renders at the chosen geometry with Retina.

### Headless mode (main + disable others)

For a true headless server, tick **Headless (main + disable others)** in the menu
bar (or pass `--headless`). This makes the virtual display the **main display**
(menu bar moves to it) and **disables every other display** so only the dummy
remains. Quick reference:

- Menu: **Headless (main + disable others)** checkbox — state is persisted in `config.json`.
- CLI: `macvscr setup --headless` / `macvscr --headless --width 2560 --ratio 16:9`.
- Turn it off by unticking the box or `--no-headless`; all disabled displays are restored.

How it works: the virtual display is promoted to main with the public
`CGConfigureDisplayOrigin` API; other displays are turned off with the private
`CGSConfigureDisplayEnabled` / `SLSConfigureDisplayEnabled` call (resolved at
runtime via `dlsym` — the same API BetterDisplay uses). Changes are committed
**for the session only**, so logging out or rebooting always restores your
physical displays. Safety guards: the virtual display is never disabled, and if
it is the only active display nothing is turned off. If the private API is
unavailable on your macOS build, the menu item is disabled with an explanation
and the app keeps running in normal mode.

## How it works

- **Swift** (SPM, AppKit). Virtual displays use the private `CGVirtualDisplay*` ObjC classes, which live in the **public CoreGraphics binary** — no `dlopen`, **SIP stays on**. The ObjC declarations sit in a small `VSCBridge` target exposing a plain-C API to Swift.
- **HiDPI**: after `applySettings`, macOS does not reliably auto-select the 2x mode (it often lands on 1x, making text/icons half-size). The bridge actively finds and switches to the mode where physical = logical × 2, guaranteeing `backing scale = 2.0`.
- Pure CLI; no `.app`. A menu-bar tray app can only start at **login** (LaunchAgent), not boot (LaunchDaemon has no GUI session).
- Bundled arm64 + x86_64 binaries are rebuilt by CI and published to npm via **trusted publishing** (provenance).

## Build

```bash
swift build -c release                # host architecture (arm64 or x86_64)
swift build -c release --arch arm64   # cross-compile for Apple Silicon
.build/release/macvscr --help

# If SwiftPM reports sandbox_apply: Operation not permitted, add --disable-sandbox.

# Use the local binary through the npm command wrapper:
cd npm && node bin/macvscr.js --help
```

## Publish (CI)

Tagging `v*` triggers `.github/workflows/release.yml` (macos-26 runner → build both architectures → `npm publish --provenance`). Manual:

```bash
swift build -c release --arch arm64
cp .build/release/macvscr npm/binaries/macvscr-darwin-arm64
swift build -c release --arch x86_64
cp .build/release/macvscr npm/binaries/macvscr-darwin-x64
cd npm && npm publish
```

## Layout

```
Sources/
  VSCBridge/         ObjC++ shim: declares CGVirtualDisplay*, exposes vsc_create/destroy/display_id
  macvscr/           Swift: TrayController, VirtualDisplay, Presets, Geometry, CLI, main
Tests/
  macvscrCoreTests/  XCTest cases (`swift test`)
  FPS_BENCHMARK.md   manual remote-desktop encode-load benchmark + findings
  measure_fps.sh     benchmark driver (CPU samples, encode-fail counters)
  load_window.swift  synthetic constant-motion window used by the benchmark
docs/                investigations / handoff notes (e.g. fps analysis, crash-fix handoff)
.github/workflows/   ci.yml (build check), release.yml (tag → npm trusted publish)
npm/                 publishable npm package (package.json, bin/macvscr.js, binaries/, README, LICENSE)
```

## Verify

```bash
system_profiler SPDisplaysDataType | grep -i virtual
```

MIT licensed.
