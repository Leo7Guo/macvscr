import Foundation
import Combine

/// Observable, persisted collection of user-defined custom presets.
///
/// This is the single source of truth for the management window's SwiftUI view
/// (an `ObservableObject`) AND for the tray menu: every mutation persists to
/// `~/.macvscr/presets.json`, publishes to SwiftUI, and posts
/// `didChangeNotification` so `TrayController` can rebuild its Custom section
/// even while the menu is closed.
public final class PresetLibrary: ObservableObject {

    /// Posted after every mutation (observed by `TrayController`).
    public static let didChangeNotification = Notification.Name("macvscr.PresetStoreDidChange")

    @Published private(set) public var presets: [CustomPreset] = []

    private static var directoryURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".macvscr", isDirectory: true)
    }
    private static var fileURL: URL {
        directoryURL.appendingPathComponent("presets.json")
    }

    public init() { load() }

    // MARK: Load / save

    /// One-time marker: built-ins have been merged into the editable library.
    /// It stops a deleted built-in from reappearing on the next launch.
    private static let seededDefaultsKey = "macvscr.presetLibrarySeeded"

    public func load() {
        guard let data = try? Data(contentsOf: Self.fileURL) else {
            // No library yet (fresh install, or the file was removed): the
            // built-in resolutions are the starting favourites.
            presets = Presets.defaultPresets
            persist()
            UserDefaults.standard.set(true, forKey: Self.seededDefaultsKey)
            return
        }
        guard let decoded = try? JSONDecoder().decode([CustomPreset].self, from: data) else {
            // Corrupt library: keep the file untouched rather than replacing it.
            presets = []
            return
        }
        presets = decoded
        if !UserDefaults.standard.bool(forKey: Self.seededDefaultsKey) {
            mergeDefaults()
        }
    }

    /// Upgrade path for libraries created before built-ins were editable:
    /// append every built-in resolution that is not already present, so the
    /// management window lists and controls all of them.
    private func mergeDefaults() {
        let existing = Set(presets.map(Self.geometryKey))
        let missing = Presets.defaultPresets.filter { !existing.contains(Self.geometryKey($0)) }
        presets.append(contentsOf: missing)
        persist()
        UserDefaults.standard.set(true, forKey: Self.seededDefaultsKey)
    }

    /// A resolution's identity for de-duplication: two rows describing the
    /// same logical geometry and density are the same favourite.
    private static func geometryKey(_ p: CustomPreset) -> String {
        "\(p.logicalWidth)x\(p.logicalHeight)@\(p.hidpi ? p.effectiveDpiPercent : 100)"
    }

    private func persist() {
        try? FileManager.default.createDirectory(at: Self.directoryURL, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(presets) else { return }
        try? data.write(to: Self.fileURL, options: .atomic)
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }

    // MARK: Mutations

    /// Append a preset; returns the new preset so callers can select it.
    @discardableResult
    public func append(_ p: CustomPreset) -> CustomPreset {
        presets.append(p)
        persist()
        return p
    }

    /// Replace the preset with the same id, preserving list order.
    public func update(_ p: CustomPreset) {
        guard let i = presets.firstIndex(where: { $0.id == p.id }) else { return }
        presets[i] = p
        persist()
    }

    public func remove(id: UUID) {
        presets.removeAll { $0.id == id }
        persist()
    }

    /// Drag-reorder support: move `fromOffsets` before `toOffset` (SwiftUI
    /// semantics) and persist the new order so the Resolution menu matches.
    public func move(fromOffsets: IndexSet, toOffset: Int) {
        guard !fromOffsets.isEmpty else { return }
        var items = presets
        let moving = fromOffsets.map { items[$0] }
        for i in fromOffsets.sorted(by: >) { items.remove(at: i) }
        let insertAt = max(0, min(items.count, toOffset - fromOffsets.filter { $0 < toOffset }.count))
        items.insert(contentsOf: moving, at: insertAt)
        presets = items
        persist()
    }

    // MARK: Lookup

    public func find(id: UUID) -> CustomPreset? { presets.first { $0.id == id } }
    public func contains(id: UUID) -> Bool { presets.contains { $0.id == id } }
}
