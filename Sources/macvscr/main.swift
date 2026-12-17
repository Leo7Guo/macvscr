import macvscrCore
import AppKit
import CoreGraphics
import Darwin

let arguments = Array(CommandLine.arguments.dropFirst())
// `macvscr display <status|off|on>` is a non-GUI command. Handle it before the
// instance lock so it works while the menu-bar app is already running.
if arguments.first == "display" {
    let sub = Array(arguments.dropFirst())
    // `display watch` is the short-lived LaunchAgent worker. Like `status`,
    // it must work without the instance lock (macvscr may be closed).
    if sub.first == "watch" {
        exit(DisplayWatchCommand.run())
    }
    if sub.first == "presence" {
        exit(DisplayWatchCommand.presence())
    }
    exit(BuiltInDisplayCommand.run(sub))
}
// Help must still work while another instance owns the tray: handle it before
// the instance lock, otherwise `--help` exits with "already running".
if arguments.contains("-h") || arguments.contains("--help") {
    print(CLI.usage)
    exit(0)
}

// Single-instance guard: a second process would compete for the one virtual
// display slot and tear down the first one's mirror/capture target.
let instanceLockFD: Int32? = {
    let dir = NSHomeDirectory() + "/.macvscr"
    try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    return InstanceLock.acquire(at: dir + "/instance.lock")
}()
guard instanceLockFD != nil else {
    FileHandle.standardError.write(Data("macvscr: another instance is already running; exiting\n".utf8))
    exit(0)
}

// Parse CLI args (all pixel values are LOGICAL).
let cli = CLI.parse(arguments)

// Resolve the initial config: --auto (derived from the main display) takes
// precedence, then persisted (last run), then the built-in default. Any
// explicit --width / --height / --ratio / --hidpi still overrides the base.
let base: VirtualDisplayConfig
if cli.auto {
    let mainID = CGMainDisplayID()
    var physicalWidth: UInt32?
    var physicalHeight: UInt32?
    if let mode = CGDisplayCopyDisplayMode(mainID) {
        let pw = mode.pixelWidth
        let ph = mode.pixelHeight
        if pw > 0, ph > 0 {
            physicalWidth = UInt32(pw)
            physicalHeight = UInt32(ph)
        }
    }
    let panel = AutoDisplay.resolvedPhysicalSize(
        mainWidth: physicalWidth, mainHeight: physicalHeight)
    base = AutoDisplay.config(
        physicalWidth: panel.width,
        physicalHeight: panel.height,
        name: cli.name ?? "Virtual Display"
    )
} else if let persisted = TrayController.loadPersisted() {
    base = persisted
    displayLog.info("config.source=persisted target=\(persisted.logicalWidth, privacy: .public)x\(persisted.logicalHeight, privacy: .public) hidpi=\(persisted.hidpi, privacy: .public)")
} else {
    // First install: use the first built-in resolution (MBP, 1280×800 @2x).
    // Derived from the shipped catalog so the default follows the code.
    // Any later user change is persisted in config.json and takes precedence.
    base = Presets.initialConfig
    displayLog.info("config.source=builtin target=\(base.logicalWidth, privacy: .public)x\(base.logicalHeight, privacy: .public) hidpi=\(base.hidpi, privacy: .public)")
}

let logicalWidth = cli.width ?? base.logicalWidth
let ratio = cli.ratio.flatMap { Geometry.Ratio(rawValue: $0) }
let logicalHeight: UInt32
if let r = ratio {
    logicalHeight = Geometry.height(forWidth: logicalWidth, aspect: .standard(r))
} else {
    logicalHeight = cli.height ?? base.logicalHeight
}
let initial = VirtualDisplayConfig(
    logicalWidth: logicalWidth,
    logicalHeight: logicalHeight,
    hidpi: cli.hidpi ?? base.hidpi,
    refreshRate: cli.refresh ?? base.refreshRate,
    dpiPercent: cli.dpi ?? base.dpiPercent,
    name: cli.name ?? base.name,
    headless: cli.headless ?? base.headless
)

// Menu-bar-only agent app: no Dock icon, no main window.
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
app.activate(ignoringOtherApps: true)

let tray = TrayController()
tray.start(initial: initial)

// launchd sends SIGTERM for restarts. Destroy the virtual display on the way
// out so the next process is not blocked by a stale registration.
var signalSources: [DispatchSourceSignal] = []
for sig in [SIGTERM, SIGINT] {
    signal(sig, SIG_IGN)
    let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
    source.setEventHandler {
        tray.shutdown()
        exit(0)
    }
    source.resume()
    signalSources.append(source)
}
NotificationCenter.default.addObserver(
    forName: NSApplication.willTerminateNotification, object: nil, queue: .main
) { _ in
    tray.shutdown()
}

app.run()  // blocks; the tray drives everything from here
