# macvscr

**v0.7.0** · macOS 13+ · Apple Silicon (arm64) / Intel (x86_64) · MIT

**English** · [简体中文](README.zh-CN.md) · [npm package](https://www.npmjs.com/package/macvscr) · [upstream: Gaubee/macvscr](https://github.com/Gaubee/macvscr)

A macOS menu-bar tool that creates **one controllable virtual display** — arbitrary logical resolution, HiDPI / Retina `@2x` (or `@1x`), DPI scaling, aspect ratio and refresh rate. It unblocks HiDPI screen sharing on headless Macs (for example a Mac mini with no monitor attached), where the remote session is otherwise stuck at 1920×1080 without Retina.

![macvscr tray menu — logical resolution with the physical pixel size below it](screenshot/menu.png)

> This repository maintains the **0.7.0** line of macvscr, forked from [Gaubee/macvscr](https://github.com/Gaubee/macvscr). Thanks to the upstream author and contributors.

## Highlights

- **One virtual display, switched in place.** Resolution changes reuse the existing `CGVirtualDisplay` whenever the geometry fits, so the remote-capture target is never torn down. Leftover ("ghost") displays from a crashed process are adopted instead of duplicated.
- **Reliable HiDPI.** The bridge explicitly selects the mode where physical = logical × 2 (or the configured 100–400% DPI), and rebuilds the mode family when density changes — switching `1x → 2x` now works.
- **Crash / restart safe.** Single-instance lock, a policy watchdog, startup recovery with a 1x emergency fallback, and a physical-pixel ceiling (4096×2304) that rejects descriptors that would crash WindowServer.
- **Headless mode.** Promote the virtual display to main and disable other displays for the current login session; per-display whitelist / mirror-only / blacklist roles are persisted by EDID fingerprint.
- **Live controls.** Built-in resolution presets, custom width / height / aspect / DPI, 30/60/120 Hz refresh rate, launch-at-login switch, and a fully localised (简体中文 / English / follow system) tray menu.
- **Built-in display control.** Disconnect / reconnect an iMac's internal panel from the tray menu or `macvscr display off|on`, while the virtual display keeps the session alive (from upstream v0.6.0).
- **Tuned for remote desktop.** Practical 30 Hz and `@1x` guidance backed by reproducible benchmarks.

## Install

The public npm package is published by upstream; building this repository gives you the 0.7.0 line:

```bash
# This fork (0.7.0) — build from source
git clone https://github.com/Leo7Guo/macvscr.git
cd macvscr
swift build -c release
.build/release/macvscr --help

# Upstream stable package on npm
npx -y macvscr@latest setup       # zero-install: stable binary + shell alias + login LaunchAgent
# or
npm install -g macvscr && macvscr setup
```

`macvscr setup` installs a user LaunchAgent, copies a stable `~/.macvscr/macvscr.app` bundle (so Finder / Force Quit show the app icon) and adds a shell alias if needed. Requires macOS 13+ on arm64 or x86_64. SIP stays enabled; no kernel extension and no `dlopen`.

> If you publish this fork to npm, change the install command above to your own package/tag. A `v*` tag triggers `.github/workflows/release.yml`, but npm trusted publishing must be configured for your own repository first.

## Three ways to run

| Mode | Command | Behavior | Stop |
|---|---|---|---|
| ① Foreground | `macvscr` *(default)* or `macvscr run` | occupies the terminal, prints guidance | Ctrl+C |
| ② Background | `macvscr run -d` | detached, terminal returns immediately | `macvscr stop` |
| ③ Login service | `macvscr setup` | LaunchAgent — starts at login, restarts on crash | `macvscr stop` / `macvscr uninstall` |

```bash
macvscr                                  # foreground, default 1280×800 @2x (or last-used config)
macvscr --auto                           # derive from the main physical display, @2x
macvscr --width 2560 --ratio 16:9 --hidpi
macvscr --width 899 --height 1096 --no-hidpi   # low-GPU mode for remote desktop
macvscr run -d --width 2560 --ratio 16:9
macvscr setup --auto                     # login agent + adaptive geometry
macvscr status | start | stop | restart | uninstall
macvscr display status | off | on          # built-in display control
```

Flags are passed straight through to the Swift binary by the npm wrapper, identically for `run` and `setup`. Unspecified options fall back to `~/.macvscr/config.json`. On a fresh install (no saved config) the first built-in preset, **MBP** (`1280×800 @2x`), is used; once you change anything, `config.json` remembers it and later launches reuse your choice.

### CLI options

| Flag | Meaning |
|---|---|
| `--width <px>` / `--height <px>` | logical size; mutually exclusive with `--ratio` for height |
| `--ratio <W:H>` | compute height from width (16:9, 21:9, …) |
| `--auto` | logical = main display's physical pixels ÷ 2, HiDPI on; falls back to 5120×2880 physical → `2560×1440 @2x` on a headless Mac |
| `--hidpi` / `--no-hidpi` | Retina `@2x` on / off |
| `--refresh <Hz>` | refresh rate (default 60) |
| `--dpi <percent>` | HiDPI backing scale, 100–400 (default 200) |
| `--headless` / `--no-headless` | make the virtual display main and disable others |
| `--name <name>` | display name prefix |
| `display <status\|off\|on>` | non-GUI command: inspect, disconnect or reconnect the built-in display |
| `-h`, `--help` | show help |

## Resolution model

Everything you type and see is in **logical pixels**; HiDPI doubles the physical surface.

- `2560×1440 @2x` → logical workspace 2560×1440, physical 5120×2880 (the Retina way macOS describes a 5K iMac)
- `1920×1080` (HiDPI off) → logical = physical = 1920×1080
- `1200×960 @2x · 5:4`, `1000×1000 @2x · 1:1` → built-in presets (physical 2400×1920, 2000×2000)
- `1280×800 @2x · 16:10` → 13-inch MacBook Retina spec (physical 2560×1600)
- `2560×1080 @2x · 43:18` → ultrawide preset (physical 5120×2160)
- `UW` = `2560×1080 @2x` (full ultra-wide), `1/3UW` = `852×1005 @2x`, `1/2UW` = `960×754 @2x` → built-in portrait presets sized for remote-desktop windows

The tray header shows both the logical and the physical size, so they are never confused. A geometry whose physical size exceeds the GPU ceiling (4096×2304, e.g. Intel UHD 630) is rejected before any display transaction and the current screen is left untouched.

## Menu bar

Click the display icon to reach:

| Item | What it does |
|---|---|
| **Resolution** | Built-in presets shipped with the code, led by **MBP** (1280×800 @2x), **UW**, **1/3UW** and **1/2UW**. Pick one to apply; later changes are remembered in `config.json`. |
| **Width / Height / Aspect** | Quick-pick lists plus **Custom…** dialogs. Width, height and ratio stay linked (width is the master axis). |
| **DPI** | 100–400% backing scale, only shown while HiDPI is on. |
| **Config** | HiDPI, Headless, Launch at Login, Quit when real display connects and Start when no real display checkboxes; **Refresh rate ▸** (30/60/120 Hz); **Displays ▸** (per-screen roles, **Restore All to Auto**); **Language ▸** (Follow System / 简体中文 / English). |
| **Built-in Display** | Disconnect / reconnect the Mac's internal panel. Disabled and marked *Not Detected* on Macs without one. |
| **Quit** | Removes the virtual display and exits. |

HiDPI and Headless toggles close the menu after applying; the Launch at Login switch keeps the menu open for repeated changes. Every switch rebuilds the display live — no restart.

**Launch at Login** installs/removes `~/Library/LaunchAgents/npm.macvscr.plist`, pointing at the stable `~/.macvscr/macvscr.app`. It takes effect at your **next login** and does not touch the running instance. The plist carries no resolution flags: the app restores the last config from `config.json`. It is equivalent to `macvscr setup` — menu and CLI share one label and one state.

### Auto quit / auto start by display presence

Two new Config switches, both off by default:

| Switch | Behaviour |
|---|---|
| **Quit when real display connects** | On a display reconfiguration event, the running app waits ~1.5 s for WindowServer to settle, then releases the virtual display and exits cleanly if a real display is present. |
| **Start when no real display** | Installs `~/Library/LaunchAgents/npm.macvscr-display-watch.plist`, which runs `macvscr display watch` every 30 seconds. If no real display is present and the instance lock is free, it starts macvscr. Only launchd stays resident; the watch command is short-lived. |

A display counts as *real* when it is **active, non-virtual, non-built-in, and assigned the `Whitelist · normal` role**. HDMI dummy plugs default to `Blacklist · mirror only` and do not trigger a quit; the internal panel is excluded, otherwise a laptop could never auto-start. To make a dummy plug count, assign it `Whitelist · normal` in **Displays ▸**.

The switches are independent: you can have "quit on connect" without a watch agent, or "start on disconnect" without auto-quit. State lives in `~/.macvscr/display-automation.json`. After `macvscr stop`, an enabled watch agent will bring macvscr back within 30 seconds — turn the switch off or run `macvscr uninstall` (which also removes the watch job) if you want it to stay stopped.

To inspect the decision:

```bash
macvscr display presence   # classify every online display and print the real list
macvscr display watch      # run one watch check manually
```

### Built-in display control (upstream v0.6.0)

```bash
macvscr display status    # connection state and display ID
macvscr display off       # disconnect the built-in panel
macvscr display on        # reconnect it
macvscr display presence  # show automation classification
macvscr display watch     # run one auto-start check
```

The **Built-in Display** tray item does the same thing. Disconnect is allowed only while another active display remains — macvscr's virtual display counts, so no second physical monitor is needed for Screen Sharing. The display ID is saved in `~/Library/Application Support/macvscr/built-in-display.json`, so `on` can restore a disconnected panel after the CLI exits. While the panel is disconnected the item stays enabled for reconnect; on a Mac with no internal panel (e.g. a Mac mini) it is disabled as **Built-in Display (Not Detected)** and `display status` reports `Built-in display not detected.` The change is session-scoped and may depend on the Mac model and macOS version.

## Remote desktop performance

A HiDPI dummy at 60 Hz can feel laggy over screen sharing because capture + software encoding is expensive.

1. Try **Config ▸ Refresh rate ▸ 30 Hz** first: it halves the encode load with little visible difference in a remote window.
2. If it is still laggy, **turn off HiDPI**. Logical geometry (workspace, text and icon sizes) stays exactly the same while the physical backing store drops to 1× — `899×1096 @2x` (3.94 MP) becomes `899×1096 @1x` (0.99 MP), a 75% cut in pixels the GPU composes and the remote tool encodes. Keep HiDPI on only when the remote window is near full screen.

Measured on an Intel Mac over RustDesk: switching the same `852×1018` display from `@2x` to `@1x` cut encoder CPU from ~80% to ~25%. A repeatable benchmark is in [`Tests/FPS_BENCHMARK.md`](Tests/FPS_BENCHMARK.md); the full investigation is in [`docs/2026-11-29-fps-analysis.md`](docs/2026-11-29-fps-analysis.md).

## Headless / Screen Sharing

1. On the headless Mac, run `macvscr setup` and pick a resolution from the menu bar.
2. From another Mac, connect via Screen Sharing → **View** menu → select the dummy display.
3. The remote session renders at the chosen geometry with Retina.

For a true headless server, tick **Headless (main + disable others)** in **Config ▸** (or pass `--headless`). The virtual display becomes the **main display** (menu bar moves to it) and other displays are disabled so only the dummy remains. Untick it or use `--no-headless` to restore all displays.

How it works: the virtual display is promoted with the public `CGConfigureDisplayOrigin` API; other displays are turned off with the private `CGSConfigureDisplayEnabled` / `SLSConfigureDisplayEnabled` call (resolved at runtime via `dlsym` — the same API BetterDisplay uses). Changes are committed **for the session only**, so logout or reboot always restores physical displays. Safety guards: the virtual display is never disabled, and nothing is turned off when it is the only active screen. If the private API is unavailable, the switch is disabled with an explanation and the app keeps running in normal mode.

**Config ▸ Displays ▸** assigns each physical display a role by its EDID fingerprint (vendor / model / serial, stable across reboots):

| Role | Behavior |
|---|---|
| **Whitelist · normal** | Genuine extended desktop; may take main. Default for unrecognised panels. |
| **Blacklist · mirror only** | Mirrors the virtual display (typical HDMI/DP dummy plug, auto-detected for known emulator chips); never main. |
| **Blacklist · disabled** | Kept off while headless is active. |

Overrides live in `~/.macvscr/display-policy.json`; **Restore All to Auto** clears them.

## Config files

All state lives in your home directory:

| Path | Contents |
|---|---|
| `~/.macvscr/config.json` | Last effective resolution / HiDPI / DPI / refresh / name / headless flag. CLI flags override and persist. |
| `~/.macvscr/presets.json` | Legacy editable preset library (no longer read by the menu; resolutions ship in code). |
| `~/.macvscr/display-policy.json` | Per-display whitelist / mirror / blacklist overrides. |
| `~/.macvscr/instance.lock` | Single-instance lock; released automatically on exit. |
| `~/.macvscr/macvscr.app` | Stable `.app` bundle installed by `setup` / Launch at Login. |
| `~/.macvscr/display-automation.json` | Two display-presence automation switches. |
| `~/Library/LaunchAgents/npm.macvscr.plist` | User login agent. |
| `~/Library/LaunchAgents/npm.macvscr-display-watch.plist` | Optional 5-second "start when no real display" poll. |
| `~/Library/Application Support/macvscr/built-in-display.json` | Saved built-in display ID, used by `macvscr display on` to reconnect. |

Full teardown: `macvscr uninstall` (removes the LaunchAgent, `~/.macvscr/` and the shell alias).

## What's new in 0.7.0

This line bundles the improvements developed in this repository over the 0.5.x baseline:

- **Single virtual display, in-place switching** — reuse the existing descriptor, adopt leftover ghost displays, and avoid the WindowServer crash / crash-loop path when changing resolutions ([handoff notes](docs/2026-11-29-windowserver-crash-fix-handoff.md)).
- **Restart & crash recovery** — instance lock, policy watchdog, first-mirror retry, startup 1x emergency fallback, and a GPU-limit guard.
- **HiDPI fixes** — reliable `1x ↔ 2x` switching, mode-family rebuild on density change, tray labels that always match the effective density, unified uppercase `@2X` suffix.
- **Startup 18 s → 4.58 s** by removing redundant display transactions during launch.
- **Display policy** — EDID-based whitelist / mirror-only / blacklist roles for dummy plugs, with a **Displays** menu.
- **Built-in preset library** led by `MBP` / `1/3UW` / `1/2UW`, full 简体中文 / English localisation and a language switch.
- **Intel x86_64 support**, custom DPI (100–400%), refresh-rate control and a reproducible remote-desktop FPS benchmark.
- Expanded unit tests (`swift test`) and investigation docs.
- **Merged upstream v0.6.0** — built-in display power control (`macvscr display status\|off\|on` plus a tray item) and the matching CI smoke tests.

## How it works

- **Swift** (SwiftPM, AppKit) plus a small `VSCBridge` ObjC++ target. Virtual displays use the private `CGVirtualDisplay*` classes that live in the **public CoreGraphics binary** — no `dlopen`, SIP stays on. The bridge exposes a plain-C API to Swift.
- **HiDPI**: after `applySettings`, macOS does not reliably auto-select the 2x mode (it often lands on 1x, making text half-size). The bridge actively finds and switches to the target mode and validates the mode actually scanning out.
- **One process, one display**: `instance.lock` prevents a second instance from competing for the virtual display slot; SIGTERM/SIGINT destroy the display cleanly on the way out.
- **CLI + menu-bar `.app`**: the shipped binary is a menu-bar-only agent (`LSUIElement`). A tray app needs the user's GUI session, so it starts at **login** (LaunchAgent), never at boot (LaunchDaemon has no WindowServer session).
- **CI**: `.github/workflows/ci.yml` builds arm64 on macOS 26 and smoke-tests `--help`; `release.yml` builds both architectures on a `v*` tag and publishes to npm with trusted publishing (provenance).

## Build & test

```bash
swift build -c release                # host architecture
swift build -c release --arch arm64   # cross-compile for Apple Silicon
swift build -c release --arch x86_64  # cross-compile for Intel
swift test                           # unit tests for macvscrCore
.build/release/macvscr --help

# If SwiftPM reports sandbox_apply: Operation not permitted, add --disable-sandbox.
bash scripts/make_app.sh             # package dist/macvscr.app with the custom icon
cd npm && node bin/macvscr.js --help # local binary through the npm wrapper
```

Manual npm release (with your own trusted-publisher configuration):

```bash
swift build -c release --arch arm64
cp .build/release/macvscr npm/binaries/macvscr-darwin-arm64
swift build -c release --arch x86_64
cp .build/release/macvscr npm/binaries/macvscr-darwin-x64
cd npm && npm publish --provenance
```

## Layout

```
Sources/
  VSCBridge/         ObjC++ shim: CGVirtualDisplay* declarations, plain-C API
  macvscr/           AppKit app: TrayController, VirtualDisplay, menus, CLI, main
  macvscrCore/       Pure logic: config, geometry, presets, policy, recovery, L10n
Tests/
  macvscrCoreTests/  XCTest cases (swift test)
  FPS_BENCHMARK.md   reproducible remote-desktop encode-load benchmark
  measure_fps.sh     benchmark driver (CPU samples, encode-fail counters)
  load_window.swift  synthetic constant-motion window for the benchmark
docs/                investigations / handoff notes (FPS, WindowServer crash fix)
.github/workflows/   ci.yml (build check), release.yml (tag → npm publish)
npm/                 publishable npm package (package.json, bin/macvscr.js, README, LICENSE)
scripts/             make_app.sh, app-icon generator
screenshot/          tray-menu screenshot
```

## Verify

```bash
system_profiler SPDisplaysDataType | grep -i virtual
```

## Credits & License

Forked from [Gaubee/macvscr](https://github.com/Gaubee/macvscr) by its author; built on the public CoreGraphics virtual-display API. MIT licensed — see [`npm/LICENSE`](npm/LICENSE).
