import CoreGraphics
import Foundation
import VSCBridge

struct BuiltInDisplayStatus {
    let displayID: CGDirectDisplayID?
    let isConnected: Bool
    let hasAlternateDisplay: Bool

    var canDisconnect: Bool { isConnected && hasAlternateDisplay }
}

enum BuiltInDisplayError: LocalizedError {
    case noBuiltInDisplay
    case noAlternateDisplay
    case enumerationFailed(Int32)
    case configurationFailed

    var errorDescription: String? {
        switch self {
        case .noBuiltInDisplay:
            return "No built-in display is connected or saved for recovery."
        case .noAlternateDisplay:
            return "Start macvscr's virtual display or connect another active display on this Mac before disconnecting the built-in display."
        case .enumerationFailed(let code):
            return "Could not enumerate displays. CoreGraphics error \(code)."
        case .configurationFailed:
            return "Could not change the built-in display state. The CoreGraphics display transaction failed."
        }
    }
}

final class BuiltInDisplayController {
    private struct SavedDisplay: Codable {
        let displayID: UInt32
    }

    private var stateURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Application Support", isDirectory: true)
            .appendingPathComponent("macvscr", isDirectory: true)
            .appendingPathComponent("built-in-display.json")
    }

    func status() throws -> BuiltInDisplayStatus {
        let displays = try onlineDisplayIDs()
        let builtInID = displays.first { CGDisplayIsBuiltin($0) != 0 }
        let displayID = builtInID ?? loadSavedDisplayID()
        let isConnected = builtInID.map { CGDisplayIsActive($0) != 0 } ?? false
        let hasAlternate = displays.contains {
            CGDisplayIsBuiltin($0) == 0 && CGDisplayIsActive($0) != 0
        }

        return BuiltInDisplayStatus(
            displayID: displayID,
            isConnected: isConnected,
            hasAlternateDisplay: hasAlternate
        )
    }

    func disconnect() throws {
        let current = try status()
        guard let displayID = current.displayID else {
            throw BuiltInDisplayError.noBuiltInDisplay
        }

        if !current.isConnected {
            try save(displayID)
            return
        }

        guard current.canDisconnect else {
            throw BuiltInDisplayError.noAlternateDisplay
        }

        try save(displayID)
        // VSCBridge's session-level API returns Bool (success/failure); it is
        // the same private SPI, resolved with dlsym so a missing symbol does
        // not crash on future macOS builds.
        guard vsc_set_display_enabled(displayID, false) else {
            throw BuiltInDisplayError.configurationFailed
        }
    }

    func reconnect() throws {
        let current = try status()
        guard let displayID = current.displayID else {
            throw BuiltInDisplayError.noBuiltInDisplay
        }

        if current.isConnected {
            clearSavedDisplayID()
            return
        }

        guard vsc_set_display_enabled(displayID, true) else {
            throw BuiltInDisplayError.configurationFailed
        }
        clearSavedDisplayID()
    }

    private func onlineDisplayIDs() throws -> [CGDirectDisplayID] {
        let capacity: UInt32 = 32
        var displayIDs = [CGDirectDisplayID](repeating: 0, count: Int(capacity))
        var count: UInt32 = 0
        let result = CGGetOnlineDisplayList(capacity, &displayIDs, &count)

        guard result == .success else {
            throw BuiltInDisplayError.enumerationFailed(Int32(result.rawValue))
        }

        return Array(displayIDs.prefix(Int(count)))
    }

    private func loadSavedDisplayID() -> CGDirectDisplayID? {
        guard let data = try? Data(contentsOf: stateURL),
              let saved = try? JSONDecoder().decode(SavedDisplay.self, from: data),
              // Only trust IDs CoreGraphics still recognises as built-in.
              // A state file copied from another Mac must not enable the
              // built-in controls on a machine that has no such panel.
              CGDisplayIsBuiltin(saved.displayID) != 0 else {
            return nil
        }
        return saved.displayID
    }

    private func save(_ displayID: CGDirectDisplayID) throws {
        try FileManager.default.createDirectory(
            at: stateURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let data = try JSONEncoder().encode(SavedDisplay(displayID: displayID))
        try data.write(to: stateURL, options: .atomic)
    }

    private func clearSavedDisplayID() {
        try? FileManager.default.removeItem(at: stateURL)
    }
}

enum BuiltInDisplayCommand {
    private static let usage = """
    Usage: macvscr display <status|off|on>

      status  Show the built-in display state
      off     Disconnect it while another active display is available
      on      Reconnect it and clear saved recovery state
    """

    static func run(_ arguments: [String]) -> Int32 {
        guard arguments.count <= 1 else {
            fputs("\(usage)\n", stderr)
            return 2
        }

        let action = arguments.first ?? "status"
        if action == "--help" || action == "-h" {
            print(usage)
            return 0
        }

        let controller = BuiltInDisplayController()
        do {
            switch action {
            case "status":
                let state = try controller.status()
                guard let displayID = state.displayID else {
                    print("Built-in display not detected.")
                    return 0
                }
                let connection = state.isConnected ? "connected" : "disconnected"
                print("Built-in display \(connection) (ID \(displayID)).")
                print("Another active display on this Mac: \(state.hasAlternateDisplay ? "yes" : "no") (macvscr's virtual display counts).")
                if state.isConnected && !state.hasAlternateDisplay {
                    print("Disconnect is disabled until another active display is available.")
                }
            case "off":
                try controller.disconnect()
                print("Built-in display disconnected.")
            case "on":
                try controller.reconnect()
                print("Built-in display reconnected.")
            default:
                fputs("Unknown display action '\(action)'.\n\(usage)\n", stderr)
                return 2
            }
            return 0
        } catch {
            fputs("macvscr: \(error.localizedDescription)\n", stderr)
            return 1
        }
    }
}
