import Foundation

/// A recommended geometry. Defined in PHYSICAL (native panel) pixels + hidpi;
/// displayed in LOGICAL pixels (`@2x` when HiDPI). iMac entries carry a tail.
public struct Preset: Equatable {
    public let key: String
    public let physicalWidth: UInt32
    public let physicalHeight: UInt32
    public let hidpi: Bool
    public let tail: String

    public var logicalWidth: UInt32 { physicalWidth / (hidpi ? 2 : 1) }
    public var logicalHeight: UInt32 { physicalHeight / (hidpi ? 2 : 1) }

    /// Unified menu name: logical size, plus " @2x" for HiDPI only. Descriptive
    /// tails (1080p / 4K / iMac / UW / Portrait) are intentionally dropped so
    /// every row follows one rule; keys stay unchanged.
    /// Unified row format for every entry: "<label> • <W>x<H> @2X".
    /// Builtin labels are the reduced aspect ratio (16:10, 16:9, 43:18 …);
    /// no marketing names (1080p / 4K / iMac / UW / Portrait) — except the two
    /// UW portrait families below, whose ratio labels would be unreadable
    /// (426:509 / 5:4) and whose names are part of the user-facing contract.
    public var aspectLabel: String {
        if case .standard(let r) = Geometry.aspectFrom(width: logicalWidth, height: logicalHeight) {
            return r.label
        }
        func gcd(_ a: UInt32, _ b: UInt32) -> UInt32 { b == 0 ? a : gcd(b, a % b) }
        let g = gcd(logicalWidth, logicalHeight)
        return "\(logicalWidth / g):\(logicalHeight / g)"
    }

    /// Short display name used when the preset is migrated into the editable
    /// library. Every row is a favourite; there is no pinned/special entry.
    /// `mb13`, `uw` (full 2560×1080 @2x panel) and the two UW portrait
    /// families carry explicit names; all other rows fall back to the
    /// reduced aspect ratio.
    public var name: String {
        switch key {
        case "mb13":  return "MBP"
        case "uw":    return "UW"
        case "uw13":  return "1/3UW"
        case "uw12":  return "1/2UW"
        default:      return aspectLabel
        }
    }

    public var menuLabel: String {
        "\(name) • \(logicalWidth)x\(logicalHeight)\(hidpi ? " @2X" : "")"
    }
}

public enum Presets {
    /// Built-in resolutions, in tray-menu order. The first four are the
    /// remote-desktop favourites: 1280×800 (13" MacBook), UW (full 21:9
    /// panel), 1/3UW and 1/2UW.
    /// This list is the single source of truth for the menu — it ships with
    /// the code and never depends on `~/.macvscr/presets.json`.
    public static let all: [Preset] = [
        Preset(key: "mb13",    physicalWidth: 2560, physicalHeight: 1600, hidpi: true,  tail: ""),
        // Full ultra-wide panel, matching a 2560×1080 @2x desktop (5120×2160
        // physical) — the size of the host Mac display.
        Preset(key: "uw",      physicalWidth: 5120, physicalHeight: 2160, hidpi: true,  tail: "· UW"),
        // UW portrait families sized for remote-desktop windows (Portrait 1/3
        // and 1/2 of a 16:9 landscape). Logical @2x geometry:
        //   1/3UW → 852×1005, 1/2UW → 960×754.
        Preset(key: "uw13",    physicalWidth: 1704, physicalHeight: 2010, hidpi: true,  tail: ""),
        Preset(key: "uw12",    physicalWidth: 1920, physicalHeight: 1508, hidpi: true,  tail: ""),
        Preset(key: "1080p",   physicalWidth: 1920, physicalHeight: 1080, hidpi: false, tail: "· 1080p"),
        Preset(key: "4k",      physicalWidth: 3840, physicalHeight: 2160, hidpi: true,  tail: "· 4K"),
        Preset(key: "1440p",   physicalWidth: 2560, physicalHeight: 1440, hidpi: false, tail: "· 1440p"),
        Preset(key: "imac215", physicalWidth: 4096, physicalHeight: 2304, hidpi: true,  tail: "· iMac 21.5\""),
        Preset(key: "imac24",  physicalWidth: 4480, physicalHeight: 2520, hidpi: true,  tail: "· iMac 24\""),
        Preset(key: "imac27",  physicalWidth: 5120, physicalHeight: 2880, hidpi: true,  tail: "· iMac 27\" 5K"),
        Preset(key: "uw3440",  physicalWidth: 3440, physicalHeight: 1440, hidpi: false, tail: "· UW"),
        Preset(key: "uw3840",  physicalWidth: 3840, physicalHeight: 1600, hidpi: false, tail: "· UW"),
        Preset(key: "sq1200",  physicalWidth: 2400, physicalHeight: 1920, hidpi: true,  tail: "· 5:4"),
        Preset(key: "sq1000",  physicalWidth: 2000, physicalHeight: 2000, hidpi: true,  tail: "· 1:1"),
    ]

    /// Logical pixel widths offered in the "宽度" submenu.
    public static let widths: [UInt32] = [1000, 1200, 1280, 1920, 2560, 2880, 3008, 3440, 3840, 4480, 5120]
    /// Logical pixel heights offered in the "高度" submenu.
    public static let heights: [UInt32] = [800, 1080, 1200, 1440, 1600, 2160]

    public static func find(key: String) -> Preset? { all.first { $0.key == key } }

    /// First-install configuration, derived from the FIRST built-in row so the
    /// startup resolution follows the code catalog rather than a hard-coded
    /// copy. Once the user changes anything, `config.json` persists it and
    /// subsequent launches use that instead — later edits are left alone.
    public static var initialConfig: VirtualDisplayConfig {
        let first = defaultPresets[0]
        return VirtualDisplayConfig(
            logicalWidth: first.logicalWidth,
            logicalHeight: first.logicalHeight,
            hidpi: first.hidpi,
            dpiPercent: first.dpiPercent,
            name: "Virtual Display"
        )
    }

    /// The built-in resolutions as editable library entries. They are seeded
    /// once into `PresetLibrary`; from then on every row is managed exactly
    /// like a user-created one (rename, edit, delete, reorder).
    public static var defaultPresets: [CustomPreset] {
        all.map { p in
            CustomPreset(name: p.name,
                         logicalWidth: p.logicalWidth,
                         logicalHeight: p.logicalHeight,
                         hidpi: p.hidpi,
                         dpiPercent: nil)
        }
    }
}
