import Foundation

/// Stable identity for a physical display. `CGDirectDisplayID` changes across
/// reboots and across unplug/replug; vendor+model+serial comes from EDID and
/// survives both, so it is the right key for a user-authored whitelist.
public struct DisplayFingerprint: Codable, Equatable, Hashable, Sendable {
    public var vendor: UInt32
    public var model: UInt32
    public var serial: UInt32

    public init(vendor: UInt32, model: UInt32, serial: UInt32) {
        self.vendor = vendor
        self.model = model
        self.serial = serial
    }

    /// Canonical string key used in the persisted policy file.
    public var key: String {
        String(format: "%08X:%08X:%08X", vendor, model, serial)
    }

    public var vendorHex: String { String(format: "%04X", vendor) }
    public var modelHex: String { String(format: "%04X", model) }

    public init?(key: String) {
        let parts = key.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 3,
              let v = UInt32(parts[0], radix: 16),
              let m = UInt32(parts[1], radix: 16),
              let s = UInt32(parts[2], radix: 16) else { return nil }
        self.init(vendor: v, model: m, serial: s)
    }
}

/// How a non-virtual display should be treated while headless is on.
/// - mirror:  enable it and mirror the virtual display onto it (HDMI dummy plug)
/// - real:    enable it and keep it as a genuine extended desktop; it may take main
/// - disabled: keep it off (blacklisted)
public enum DisplayRole: String, Codable, Sendable, CaseIterable {
    case mirror
    case real
    case disabled
}

/// Automatic classification of a display by its EDID fingerprint.
/// HDMI dummy plugs / EDID emulators report a small set of vendor IDs; the
/// Genesys Logic GL3523/GL852 family (0x05E3) is by far the most common on
/// cheap "HDMI 诱骗器" dongles. Everything else is treated as a real display.
public enum DisplayClassifier {
    /// Vendors whose EDID is emitted by a dummy-plug / EDID-emulator chip rather
    /// than a real panel. Matched on vendor only so model/serial revisions of
    /// the same dongle keep working.
    public static let dummyPlugVendors: Set<UInt32> = [
        0x05E3, // Genesys Logic (GL852/GL3523 USB-HDMI / EDID emulator)
    ]

    /// Additional model-level matches for vendors that also make real panels.
    public static let dummyPlugModels: Set<UInt32> = [
        0x8850, // observed on the user's 1920x1080 HDMI dummy plug
    ]

    public static func autoRole(for fp: DisplayFingerprint) -> DisplayRole {
        if dummyPlugVendors.contains(fp.vendor) { return .mirror }
        if dummyPlugModels.contains(fp.model) { return .mirror }
        return .real
    }
}

/// Persisted user overrides on top of automatic classification. Only displays
/// the user explicitly re-assigned are stored; everything else follows
/// `DisplayClassifier.autoRole`.
public struct DisplayPolicy: Codable, Equatable, Sendable {
    public var overrides: [String: DisplayRole]

    public init(overrides: [String: DisplayRole] = [:]) {
        self.overrides = overrides
    }

    public func role(for fp: DisplayFingerprint) -> DisplayRole {
        overrides[fp.key] ?? DisplayClassifier.autoRole(for: fp)
    }

    public func role(vendor: UInt32, model: UInt32, serial: UInt32) -> DisplayRole {
        role(for: DisplayFingerprint(vendor: vendor, model: model, serial: serial))
    }

    public mutating func setRole(_ role: DisplayRole, for fp: DisplayFingerprint) {
        overrides[fp.key] = role
    }

    /// Drop an override so the display returns to automatic classification.
    public mutating func clearOverride(for fp: DisplayFingerprint) {
        overrides.removeValue(forKey: fp.key)
    }

    public mutating func clearAll() { overrides.removeAll() }

    // MARK: Codable (tolerant of older/malformed files)

    private enum CodingKeys: String, CodingKey { case overrides }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        overrides = (try? c.decode([String: DisplayRole].self, forKey: .overrides)) ?? [:]
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(overrides, forKey: .overrides)
    }
}

/// Display policy persisted at ~/.macvscr/display-policy.json.
public enum DisplayPolicyStore {
    public static var fileURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".macvscr", isDirectory: true)
            .appendingPathComponent("display-policy.json")
    }

    public static func load() -> DisplayPolicy {
        guard let data = try? Data(contentsOf: fileURL),
              let policy = try? JSONDecoder().decode(DisplayPolicy.self, from: data)
        else { return DisplayPolicy() }
        return policy
    }

    @discardableResult
    public static func save(_ policy: DisplayPolicy) -> Bool {
        guard let dir = try? FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true) else { return false }
        _ = dir
        guard let data = try? JSONEncoder().encode(policy) else { return false }
        return (try? data.write(to: fileURL, options: .atomic)) != nil
    }
}

/// Pure planning: given the online displays and the policy, decide which ones
/// to mirror onto the virtual display, which to keep as real desktops, and
/// which to disable. Kept free of CoreGraphics so it can be unit-tested.
public enum DisplayPlan {
    public struct Display: Equatable, Sendable {
        public var id: UInt32
        public var fingerprint: DisplayFingerprint
        public var isVirtual: Bool
        public var isBuiltin: Bool
        public var isMain: Bool

        public init(id: UInt32, fingerprint: DisplayFingerprint,
                    isVirtual: Bool, isBuiltin: Bool, isMain: Bool = false) {
            self.id = id
            self.fingerprint = fingerprint
            self.isVirtual = isVirtual
            self.isBuiltin = isBuiltin
            self.isMain = isMain
        }
    }

    public struct Result: Equatable, Sendable {
        public var mirrorIDs: [UInt32]
        public var realIDs: [UInt32]
        public var disableIDs: [UInt32]
        /// Which display should own the menu bar. Real displays win; when no
        /// real display exists the virtual display stays main.
        public var mainID: UInt32
    }

    /// Virtual displays other than the one we currently own are orphans: a
    /// `CGVirtualDisplay` is tied to the process that created it, so once that
    /// process is gone nobody can release it again. Such a screen sits online
    /// forever, can steal the menu bar, and confuses remote capture. Identify
    /// them here (pure, unit-testable) so the caller can permanently disable
    /// them after its own replacement is confirmed online.
    public static func orphanVirtualIDs(in displays: [Display],
                                        keeping virtualID: UInt32) -> [UInt32] {
        displays.compactMap { d in
            (d.isVirtual && d.id != 0 && d.id != virtualID) ? d.id : nil
        }
    }

    /// - Parameters:
    ///   - displays: all online displays, including our virtual one.
    ///   - virtualID: the CGDirectDisplayID of the display we created.
    ///   - policy: user overrides layered on auto classification.
    ///   - headless: when false, no display is disabled or mirrored and the
    ///     caller manages main display itself.
    public static func make(displays: [Display], virtualID: UInt32,
                            policy: DisplayPolicy, headless: Bool) -> Result {
        var mirrors: [UInt32] = []
        var reals: [UInt32] = []
        var disabled: [UInt32] = []

        for d in displays where d.id != virtualID && !d.isVirtual && d.id != 0 {
            switch policy.role(for: d.fingerprint) {
            case .mirror: mirrors.append(d.id)
            case .real:   reals.append(d.id)
            case .disabled: disabled.append(d.id)
            }
        }

        guard headless else {
            return Result(mirrorIDs: [], realIDs: [], disableIDs: [], mainID: virtualID)
        }

        // Keep the existing main screen when it is already a real display; this
        // avoids moving the menu bar on every re-apply. Otherwise pick the first
        // real display deterministically.
        let main = reals.first(where: { id in displays.first(where: { $0.id == id })?.isMain == true })
            ?? reals.first
            ?? virtualID
        return Result(mirrorIDs: mirrors, realIDs: reals,
                      disableIDs: disabled, mainID: main)
    }
}
