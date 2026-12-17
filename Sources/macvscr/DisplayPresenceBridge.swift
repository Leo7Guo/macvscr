import Foundation
import CoreGraphics
import VSCBridge
import macvscrCore

/// CoreGraphics/VSCBridge edge of the real-display check. All decisions are
/// delegated to the pure `DisplayPresence` helper in macvscrCore.
enum DisplayPresenceBridge {
    /// - returns: nil when enumeration failed (do not guess "headless" from a
    ///   display list that could not be read).
    static func snapshot(policy: DisplayPolicy = DisplayPolicyStore.load()) -> [DisplayPresenceInfo]? {
        let count = vsc_list_displays(nil, 0)
        guard count > 0 else { return nil }
        var raw = [VSCDisplayInfo](repeating: VSCDisplayInfo(), count: Int(count))
        let written = vsc_list_displays(&raw, Int32(count))
        guard written > 0 else { return nil }
        return raw.prefix(Int(written)).map { info in
            DisplayPresenceInfo(
                id: info.id,
                fingerprint: DisplayFingerprint(vendor: info.vendor,
                                                model: info.model,
                                                serial: info.serial),
                isActive: info.active,
                isBuiltin: info.builtin,
                isVirtual: info.isVirtual,
                isMain: info.isMain)
        }
    }

    /// - returns: nil when the display list could not be read; false when it
    ///   was read successfully and contains no real (non-virtual, non-built-in,
    ///   non-dummy) panel.
    static func hasRealDisplay(policy: DisplayPolicy = DisplayPolicyStore.load()) -> Bool? {
        guard let displays = snapshot(policy: policy) else { return nil }
        return DisplayPresence.hasRealDisplay(in: displays, policy: policy)
    }
}
