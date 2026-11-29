// Synthetic constant-motion load for the FPS benchmark (see README.md).
// Opens a floating borderless window and repaints it ~25x/s so the remote
// desktop tool must capture + encode every frame. Run with:
//   swift Tests/load_window.swift
// Stop the benchmark script with Ctrl+C (or kill the swift process).
import AppKit

let app = NSApplication.shared
app.setActivationPolicy(.accessory)

let win = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 900, height: 600),
                   styleMask: [.borderless], backing: .buffered, defer: false)
win.level = .floating
win.isOpaque = true
win.makeKeyAndOrderFront(nil)

var tick = 0
Timer.scheduledTimer(withTimeInterval: 0.04, repeats: true) { _ in
    tick += 1
    win.backgroundColor = NSColor(hue: CGFloat(tick % 90) / 90.0,
                                  saturation: 0.85, brightness: 0.95, alpha: 1)
}
app.run()
