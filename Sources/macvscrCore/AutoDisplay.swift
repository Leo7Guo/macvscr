import Foundation

/// Derives a virtual-display config from the host's main physical display.
///
/// macOS reports logical points for NSScreen; `--auto` works in PHYSICAL pixels
/// so a 5120×2880 (5K) panel yields a 2560×1440 @2x logical workspace — the
/// classic Retina model. A headless Mac has no real panel, only a small
/// framebuffer (typically 900×720); that is detected and replaced by a 5K
/// fallback so the flag still produces a useful display.
public enum AutoDisplay {
    /// Physical widths below this are framebuffers, not real panels.
    public static let minRealPanelWidth: UInt32 = 1920
    /// Physical fallback for headless Macs (5K iMac class).
    public static let fallbackPhysicalWidth: UInt32 = 5120
    public static let fallbackPhysicalHeight: UInt32 = 2880

    /// Returns the physical panel size to derive from.
    /// - If a real panel is reported, use it verbatim.
    /// - If missing or implausibly small (headless framebuffer), use the 5K fallback.
    public static func resolvedPhysicalSize(mainWidth: UInt32?, mainHeight: UInt32?) -> (width: UInt32, height: UInt32) {
        if let w = mainWidth, let h = mainHeight,
           w >= minRealPanelWidth, h > 0 {
            return (w, h)
        }
        return (fallbackPhysicalWidth, fallbackPhysicalHeight)
    }

    /// logical = physical / 2, with HiDPI on (physical = logical × 2).
    public static func config(
        physicalWidth: UInt32,
        physicalHeight: UInt32,
        name: String = "Virtual Display",
        refreshRate: Double = 60
    ) -> VirtualDisplayConfig {
        let lw = UInt32((Double(physicalWidth) / 2.0).rounded())
        let lh = UInt32((Double(physicalHeight) / 2.0).rounded())
        return VirtualDisplayConfig(
            logicalWidth: max(lw, 1),
            logicalHeight: max(lh, 1),
            hidpi: true,
            refreshRate: refreshRate,
            name: name
        )
    }
}
