import Foundation

/// Snapshot of the CoreGraphics checks that decide whether a newly created
/// display is actually usable. Mirrors `VSCDisplayValidation` from the bridge
/// so the decision can be unit-tested without touching the window server.
public struct DisplayValidation: Equatable, Sendable {
    public var online: Bool
    public var hasUUID: Bool
    public var hasMode: Bool
    public var hasTargetMode: Bool
    public var invalidIdentity: Bool
    public var suspiciousFlags: Bool
    public var modeCount: Int
    /// True when the display is ACTUALLY scanning out the requested pixel and
    /// point size — not merely exposing that mode in its family. Without this
    /// check a display sitting at 1x is accepted while the 2x mode exists, and
    /// the HiDPI watchdog then runs forever issuing transactions that tear
    /// down mirror sets and steal the main display.
    public var currentIsTarget: Bool

    public init(online: Bool, hasUUID: Bool, hasMode: Bool, hasTargetMode: Bool,
                invalidIdentity: Bool, suspiciousFlags: Bool, modeCount: Int,
                currentIsTarget: Bool = true) {
        self.online = online
        self.hasUUID = hasUUID
        self.hasMode = hasMode
        self.hasTargetMode = hasTargetMode
        self.invalidIdentity = invalidIdentity
        self.suspiciousFlags = suspiciousFlags
        self.modeCount = modeCount
        self.currentIsTarget = currentIsTarget
    }

    /// A display is only accepted when it is fully registered AND currently
    /// scanning out the requested mode. `uuid=none` must never be success.
    public var valid: Bool {
        online && hasUUID && hasMode && hasTargetMode && currentIsTarget
            && !invalidIdentity && !suspiciousFlags
    }

    public var summary: String {
        "online=\(online) uuid=\(hasUUID) mode=\(hasMode) target=\(hasTargetMode) current=\(currentIsTarget)"
            + " invalidIdentity=\(invalidIdentity) suspicious=\(suspiciousFlags) modes=\(modeCount)"
    }
}

/// Pure retry/fallback policy for resilient virtual-display creation.
public enum DisplayRecovery {
    /// Backoff schedule between create attempts.
    public static let backoff: [TimeInterval] = [1, 2, 5, 10]
    /// Total time budget spent trying to register the requested (HiDPI) mode.
    public static let budget: TimeInterval = 60

    public static func delay(afterAttempt attempt: Int) -> TimeInterval {
        guard attempt >= 1 else { return backoff[0] }
        return backoff[min(attempt - 1, backoff.count - 1)]
    }

    /// Same logical size, 1x backing store: guarantees a capturable target even
    /// when the HiDPI mode never registers.
    public static func fallback(of cfg: VirtualDisplayConfig) -> VirtualDisplayConfig {
        VirtualDisplayConfig(
            logicalWidth: cfg.logicalWidth,
            logicalHeight: cfg.logicalHeight,
            hidpi: false,
            refreshRate: cfg.refreshRate,
            dpiPercent: nil,
            name: cfg.name,
            headless: cfg.headless
        )
    }

    /// Conservative 1x sizes tried last, skipping the requested size.
    public static let safeSizes: [(width: UInt32, height: UInt32)] = [(852, 1005), (1280, 720)]

    public static func safeFallbacks(after cfg: VirtualDisplayConfig) -> [VirtualDisplayConfig] {
        safeSizes
            .filter { !($0.width == cfg.logicalWidth && $0.height == cfg.logicalHeight) }
            .map {
                VirtualDisplayConfig(
                    logicalWidth: $0.width,
                    logicalHeight: $0.height,
                    hidpi: false,
                    refreshRate: cfg.refreshRate,
                    dpiPercent: nil,
                    name: cfg.name,
                    headless: cfg.headless
                )
            }
    }
}
