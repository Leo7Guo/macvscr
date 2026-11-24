import macvscrCore
import AppKit
import CoreGraphics

// Parse CLI args (all pixel values are LOGICAL).
let cli = CLI.parse(Array(CommandLine.arguments.dropFirst()))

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
} else {
    base = TrayController.loadPersisted()
        ?? VirtualDisplayConfig(logicalWidth: 3440, logicalHeight: 1440, hidpi: true, name: "Virtual Display")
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
