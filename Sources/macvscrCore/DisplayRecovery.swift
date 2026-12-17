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

/// Pure retry policy for resilient virtual-display creation.
public enum DisplayRecovery {
    /// Backoff schedule between create attempts.
    public static let backoff: [TimeInterval] = [1, 2, 5, 10]
    /// Total time budget spent trying to register the requested (HiDPI) mode.
    public static let budget: TimeInterval = 60

    /// Physical-pixel ceiling of the host GPU. Intel UHD 630 (Mac mini 8,1)
    /// exposes native modes up to 5120×2160 (the host 5K panel), so the old
    /// 4096-wide cap wrongly rejected UW (2560×1080 @2x = 5120×2160). Keep
    /// the width at 5120 and height at 2304: this admits UW but still blocks
    /// oversized descriptors (e.g. 3440×1440 @2x = 6880×2880, and
    /// 2560×1440 @2x = 5120×2880) that made WindowServer assert inside
    /// `reconfigureDisplays()` and spin the CPU. Reject above this BEFORE any
    /// display transaction is issued.
    public static let maxPhysicalWidth: UInt32 = 5120
    public static let maxPhysicalHeight: UInt32 = 2304

    public static func fitsHardware(physicalWidth: UInt32, physicalHeight: UInt32) -> Bool {
        physicalWidth > 0 && physicalHeight > 0
            && physicalWidth <= maxPhysicalWidth && physicalHeight <= maxPhysicalHeight
    }

    public static func fitsHardware(_ cfg: VirtualDisplayConfig) -> Bool {
        fitsHardware(physicalWidth: cfg.physicalWidth, physicalHeight: cfg.physicalHeight)
    }

    public static func delay(afterAttempt attempt: Int) -> TimeInterval {
        guard attempt >= 1 else { return backoff[0] }
        return backoff[min(attempt - 1, backoff.count - 1)]
    }

    /// True when a new geometry fits the existing `CGVirtualDisplay`'s
    /// descriptor ceiling, so it can be applied in place instead of destroying
    /// the only virtual display and rebuilding it (which briefly removes the
    /// remote-capture target and reconfigures every mirrored screen).
    public static func canApplyInPlace(physicalWidth: UInt32, physicalHeight: UInt32,
                                       capacity: (width: UInt32, height: UInt32)) -> Bool {
        physicalWidth <= capacity.width && physicalHeight <= capacity.height
    }

    /// Startup-only emergency screen: same logical size, 1x backing. It is
    /// never silent — the caller logs `create.startup_fallback` and raises an
    /// alert — but it guarantees a remote-capture target when the requested
    /// HiDPI mode cannot register at boot. Never used to degrade a live screen.
    public static func startupFallback(of cfg: VirtualDisplayConfig) -> VirtualDisplayConfig {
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

    /// Build a committed config describing a mode that an EXTERNAL tool
    /// (UU / RustDesk "change resolution", System Settings) switched the
    /// display to. The watchdog adopts this instead of fighting the external
    /// change, so the new resolution survives a restart.
    ///
    /// Returns nil when the observed geometry is unusable — zero size,
    /// non-integer upscaling beyond the GPU ceiling, or backing smaller than
    /// the logical size. The caller then restores the last known-good mode.
    public static func adoptedConfig(
        logicalWidth: UInt32, logicalHeight: UInt32,
        pixelWidth: UInt32, pixelHeight: UInt32,
        refreshRate: Double, basedOn base: VirtualDisplayConfig
    ) -> VirtualDisplayConfig? {
        guard logicalWidth > 0, logicalHeight > 0,
              pixelWidth >= logicalWidth, pixelHeight >= logicalHeight,
              fitsHardware(physicalWidth: pixelWidth, physicalHeight: pixelHeight)
        else { return nil }

        let scaleW = Double(pixelWidth) / Double(logicalWidth)
        let scaleH = Double(pixelHeight) / Double(logicalHeight)
        // Non-uniform backing (e.g. 1280x800 logical / 2560x1440 physical)
        // cannot be represented by a single scale factor — reject it so the
        // watchdog does not re-adopt on every tick.
        guard abs(scaleW - scaleH) < 0.01 else { return nil }

        // Preserve the exact ratio so physicalWidth/Height round-trip to the
        // observed mode. Otherwise isTargetMode() never matches and the
        // watchdog would adopt repeatedly every 3 seconds.
        let percent = Int((scaleW * 100).rounded())
        let hidpi = percent > 100
        return VirtualDisplayConfig(
            logicalWidth: logicalWidth,
            logicalHeight: logicalHeight,
            hidpi: hidpi,
            refreshRate: refreshRate > 0 ? refreshRate : base.refreshRate,
            dpiPercent: hidpi ? percent : nil,
            name: base.name,
            headless: base.headless
        )
    }
}
