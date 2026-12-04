# macvscr

A macOS menu-bar tool for **controllable virtual displays** and built-in display power control — arbitrary resolution, HiDPI (Retina `@2x`), aspect ratio, and iMac presets. It unblocks HiDPI screen-sharing on headless Macs (e.g. a Mac mini with no monitor attached), where the session is otherwise locked to 1920×1080 non-HiDPI.

![macvscr tray menu](https://raw.githubusercontent.com/Gaubee/macvscr/main/screenshot/menu.png)

## Install

```bash
npx -y macvscr@latest setup     # zero-install: stable binary + shell alias + login LaunchAgent
# or
npm install -g macvscr && macvscr setup
```

Requires macOS 13+ on Apple Silicon (arm64).

## Three ways to run (progressive)

| Mode | Command | Behavior | Stop |
|---|---|---|---|
| ① Foreground | `macvscr` *(default)* or `macvscr run` | occupies the terminal, prints guidance; **Ctrl+C** to quit | Ctrl+C |
| ② Background | `macvscr run -d` | detached; the terminal returns immediately | `macvscr stop` |
| ③ Login service | `macvscr setup` | LaunchAgent — runs at login, restarts on crash | `macvscr stop` / `macvscr uninstall` |

```bash
macvscr                                  # foreground, default 3440×1440 @2x
macvscr --width 2560 --ratio 16:9 --hidpi
macvscr run -d --width 2560 --ratio 16:9
macvscr setup --width 2560 --ratio 16:9
```

### Manage the service

```bash
macvscr status        # loaded? running? pid?
macvscr stop          # universal stop (service + any background instance)
macvscr start         # start the installed service
macvscr restart       # restart
macvscr uninstall     # full teardown: LaunchAgent + ~/.macvscr + shell alias
macvscr --help        # everything
```

## Resolution model

Everything you type and see is in **logical pixels**; HiDPI (`@2x`) doubles the physical surface.

- `2560×1440 @2x` → logical workspace 2560×1440, physical 5120×2880 (the Retina way macOS describes a 5K iMac)
- `1920×1080` (HiDPI off) → logical = physical = 1920×1080

The tray header shows both, so logical and physical are never confused.

### CLI flags (all pixel values are logical)

```
--width <px>            logical width
--height <px>           logical height (mutually exclusive with --ratio)
--ratio <W:H>           compute height from width + aspect (16:9, 21:9, …)
--hidpi / --no-hidpi    Retina @2x on/off (default on)
--refresh <Hz>          refresh rate (default 60)
--name <name>           display name prefix
```

## Menu bar

Click the display icon: **Presets ▸** (iMac sizes folded in with tails), **Width ▸ / Height ▸ / Aspect ▸** (each with a `Custom…` input dialog), **HiDPI / Retina @2x**, **Built-in Display**, **Quit**. Width, height, and ratio are linked (width is the master axis). Switching rebuilds the display live — no restart. The built-in display item disconnects or reconnects the physical panel while leaving macvscr's virtual display active. On a Mac without a built-in display (e.g. a Mac mini) the item is disabled and labelled **Built-in Display (Not Detected)**.

### Built-in display

```bash
macvscr display status   # show the connection state and display ID
macvscr display off      # disconnect the built-in display
macvscr display on       # reconnect it
```

Disconnect is available only while another active display on the iMac remains. macvscr's virtual display qualifies, so a second physical monitor is not required for remote Screen Sharing. The remote client computer is not counted as a display connected to the iMac. The saved display ID is kept in `~/Library/Application Support/macvscr/built-in-display.json` so the `on` command can restore a disconnected panel after the CLI exits. While the panel is disconnected, the menu item stays enabled so it can be restored; if the Mac has no built-in display at all, the item is disabled and `display status` reports `Built-in display not detected.`

## Headless / Screen Sharing

1. On the headless Mac, run `macvscr setup` and pick a preset from the menu bar.
2. From another Mac, connect via Screen Sharing → **View** menu → select the dummy.
3. The remote session renders at the chosen geometry with Retina.

## Verify

```bash
system_profiler SPDisplaysDataType | grep -i virtual
# → Virtual Display <physical W>x<physical H>   Resolution: <W> x <H>
```

## Notes

- A menu-bar app needs your GUI session, so the service starts at **login** (LaunchAgent), not boot (a LaunchDaemon has no GUI).
- The LaunchAgent runs the stable `~/.macvscr/macvscr` directly — no `npx`/network at login. The `macvscr` command (alias) still uses npx so you always get subcommands + the latest version.
- The virtual display is owned by the process and is destroyed when `macvscr` quits.
- Uses the macOS private `CGVirtualDisplay*` SPI (in the public CoreGraphics binary). SIP stays on; the app is non-sandboxed.
- Disconnects the built-in display through CoreGraphics' session-scoped display configuration. Another active display on the host (for example, macvscr's virtual display) must remain available.
- Logs: `/tmp/macvscr.out.log`, `/tmp/macvscr.err.log`.
- MIT licensed. Source: <https://github.com/gaubee/macvscr>
