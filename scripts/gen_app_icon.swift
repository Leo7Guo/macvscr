import AppKit
import CoreGraphics
import Foundation

// Regenerates the macvscr app icon ("ghost display") at every iconset size.
// Usage: swift scripts/gen_app_icon.swift
// Writes to <project root>/.buildiconset, then:
//   iconutil -c icns .buildiconset -o Resources/AppIcon.icns

// Output directory comes from env MACVSCR_ICON_OUT (absolute path), because
// swift-driver mangles positional arguments in interpret mode. Falls back to
// /tmp for ad-hoc runs.
let outEnv = ProcessInfo.processInfo.environment["MACVSCR_ICON_OUT"]
    ?? "/tmp/macvscr.iconset"
let outDir = URL(fileURLWithPath: outEnv)
try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

func rgb(_ r: Int, _ g: Int, _ b: Int, _ a: CGFloat = 1) -> CGColor {
    CGColor(red: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: a)
}

let design: CGFloat = 110

func drawAppIcon(_ c: CGContext) {
    // Rounded blue tile
    let tile = CGPath(roundedRect: CGRect(x: 0, y: 0, width: 110, height: 110),
                      cornerWidth: 24, cornerHeight: 24, transform: nil)
    c.addPath(tile)
    c.setFillColor(rgb(0x37, 0x8A, 0xDD))
    c.fillPath()

    // Ghost display: dashed outline peeking out top-right
    let ghost = CGPath(roundedRect: CGRect(x: 30, y: 18, width: 70, height: 44),
                       cornerWidth: 6, cornerHeight: 6, transform: nil)
    c.addPath(ghost)
    c.setStrokeColor(rgb(255, 255, 255, 0.55))
    c.setLineWidth(2.5)
    c.setLineDash(phase: 0, lengths: [4, 4])
    c.strokePath()
    c.setLineDash(phase: 0, lengths: [])

    // Solid display
    let screen = CGPath(roundedRect: CGRect(x: 14, y: 30, width: 72, height: 44),
                        cornerWidth: 6, cornerHeight: 6, transform: nil)
    c.addPath(screen)
    c.setFillColor(rgb(255, 255, 255))
    c.fillPath()

    let inner = CGPath(roundedRect: CGRect(x: 19, y: 35, width: 62, height: 34),
                       cornerWidth: 3, cornerHeight: 3, transform: nil)
    c.addPath(inner)
    c.setFillColor(rgb(0x18, 0x5F, 0xA5))
    c.fillPath()

    // Stand
    c.setFillColor(rgb(255, 255, 255))
    c.fill(CGRect(x: 50, y: 74, width: 7, height: 9))
    let base = CGPath(roundedRect: CGRect(x: 39, y: 83, width: 29, height: 4),
                      cornerWidth: 2, cornerHeight: 2, transform: nil)
    c.addPath(base)
    c.fillPath()
}

func render(_ size: Int, to name: String) {
    let cs = CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(data: nil, width: size, height: size,
                              bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
        fatalError("context \(size)")
    }
    ctx.translateBy(x: 0, y: CGFloat(size))
    let s = CGFloat(size) / design
    ctx.scaleBy(x: s, y: -s)
    drawAppIcon(ctx)
    guard let img = ctx.makeImage() else { fatalError("image \(size)") }
    let data = NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])!
    try! data.write(to: outDir.appendingPathComponent(name))
    print("\(name)  \(size)x\(size)")
}

render(16, to: "icon_16x16.png")
render(32, to: "icon_16x16@2x.png")
render(32, to: "icon_32x32.png")
render(64, to: "icon_32x32@2x.png")
render(128, to: "icon_128x128.png")
render(256, to: "icon_128x128@2x.png")
render(256, to: "icon_256x256.png")
render(512, to: "icon_256x256@2x.png")
render(512, to: "icon_512x512.png")
render(1024, to: "icon_512x512@2x.png")
