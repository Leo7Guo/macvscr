import Foundation

/// Pure snapshot of one online display, used to decide whether a *real* panel
/// is connected. Kept in core (no CoreGraphics / bridge dependency) so the
/// decision is unit-testable; the app target fills it from `vsc_list_displays`.
public struct DisplayPresenceInfo: Equatable, Sendable {
    public var id: UInt32
    public var fingerprint: DisplayFingerprint
    public var isActive: Bool
    public var isBuiltin: Bool
    public var isVirtual: Bool
    public var isMain: Bool

    public init(id: UInt32, fingerprint: DisplayFingerprint,
                isActive: Bool, isBuiltin: Bool, isVirtual: Bool,
                isMain: Bool = false) {
        self.id = id
        self.fingerprint = fingerprint
        self.isActive = isActive
        self.isBuiltin = isBuiltin
        self.isVirtual = isVirtual
        self.isMain = isMain
    }
}

/// Decides which online displays should be considered "a real monitor".
///
/// Rules
/// -----
/// * Virtual displays never count (that includes the one macvscr owns).
/// * The built-in panel never counts: on a laptop it is always connected, so
///   treating it as the trigger would make headless mode impossible.
/// * HDMI dummy plugs / EDID emulators default to the `mirror` role and do not
///   count; an explicit user override to `real` makes one count.
/// * Disabled (blacklisted) displays do not count.
public enum DisplayPresence {
    public static func realDisplayIDs(in displays: [DisplayPresenceInfo],
                                      policy: DisplayPolicy) -> [UInt32] {
        displays.compactMap { d in
            guard d.id != 0, d.isActive, !d.isVirtual, !d.isBuiltin else { return nil }
            return policy.role(for: d.fingerprint) == .real ? d.id : nil
        }
    }

    public static func hasRealDisplay(in displays: [DisplayPresenceInfo],
                                      policy: DisplayPolicy) -> Bool {
        !realDisplayIDs(in: displays, policy: policy).isEmpty
    }
}

/// Persisted switches for display-driven automation.
///
/// `quitWhenRealConnected` is enforced inside the running app; it does not
/// need any helper process. `startWhenNoRealDisplay` needs something alive
/// while macvscr is closed, so enabling it also installs a short-lived
/// LaunchAgent that polls `macvscr display watch` every few seconds.
public struct DisplayAutomationSettings: Codable, Equatable, Sendable {
    public var quitWhenRealConnected: Bool
    public var startWhenNoRealDisplay: Bool

    public init(quitWhenRealConnected: Bool = false,
                startWhenNoRealDisplay: Bool = false) {
        self.quitWhenRealConnected = quitWhenRealConnected
        self.startWhenNoRealDisplay = startWhenNoRealDisplay
    }

    private enum CodingKeys: String, CodingKey {
        case quitWhenRealConnected, startWhenNoRealDisplay
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        quitWhenRealConnected = (try? c.decode(Bool.self, forKey: .quitWhenRealConnected)) ?? false
        startWhenNoRealDisplay = (try? c.decode(Bool.self, forKey: .startWhenNoRealDisplay)) ?? false
    }
}

/// File-backed store at ~/.macvscr/display-automation.json. A missing or
/// unreadable file means "off" — automation must never surprise a user whose
/// config was copied from another machine.
public enum DisplayAutomationStore {
    public static func fileURL(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        home.appendingPathComponent(".macvscr", isDirectory: true)
            .appendingPathComponent("display-automation.json")
    }

    public static func load(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> DisplayAutomationSettings {
        guard let data = try? Data(contentsOf: fileURL(home: home)),
              let settings = try? JSONDecoder().decode(DisplayAutomationSettings.self, from: data)
        else { return DisplayAutomationSettings() }
        return settings
    }

    @discardableResult
    public static func save(_ settings: DisplayAutomationSettings,
                            home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Bool {
        guard let dir = try? FileManager.default.createDirectory(
            at: fileURL(home: home).deletingLastPathComponent(),
            withIntermediateDirectories: true) else { return false }
        _ = dir
        guard let data = try? JSONEncoder().encode(settings) else { return false }
        return (try? data.write(to: fileURL(home: home), options: .atomic)) != nil
    }
}
