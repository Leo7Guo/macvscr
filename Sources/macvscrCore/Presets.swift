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
    /// no marketing names (1080p / 4K / iMac / UW / Portrait).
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
    public var name: String { key == "mb13" ? "MBP" : aspectLabel }

    public var menuLabel: String {
        "\(name) • \(logicalWidth)x\(logicalHeight)\(hidpi ? " @2X" : "")"
    }
}

public enum Presets {
    /// One merged list (iMac presets folded in, distinguished by tail).
    public static let all: [Preset] = [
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
        Preset(key: "mb13",    physicalWidth: 2560, physicalHeight: 1600, hidpi: true,  tail: ""),
        Preset(key: "uw2560",      physicalWidth: 5120, physicalHeight: 2160, hidpi: true,  tail: "· UW"),
    ]

    /// Logical pixel widths offered in the "宽度" submenu.
    public static let widths: [UInt32] = [1000, 1200, 1280, 1920, 2560, 2880, 3008, 3440, 3840, 4480, 5120]
    /// Logical pixel heights offered in the "高度" submenu.
    public static let heights: [UInt32] = [800, 1080, 1200, 1440, 1600, 2160]

    public static func find(key: String) -> Preset? { all.first { $0.key == key } }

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
