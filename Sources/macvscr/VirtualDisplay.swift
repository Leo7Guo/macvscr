import Foundation
import CoreGraphics
import ColorSync
import os
import VSCBridge
import macvscrCore

/// Lifecycle log for display swaps. Kept internal so the menu/apply path can
/// emit the same timeline (subsystem: com.macvscr.display).
let displayLog = Logger(subsystem: "com.macvscr.display", category: "lifecycle")

/// Owns a single virtual display. Geometry changes are destroy + recreate
/// (the private SPI's applySettings alone does not reliably change maxPixels*).
///
/// Headless mode adds one lifecycle rule: other displays are disabled while
/// headless is active, so before tearing down the virtual display we must bring
/// them back — otherwise there would be a moment with zero active screens.
public final class VirtualDisplay {
    private var ref: VSCDisplayRef?
    public private(set) var displayID: CGDirectDisplayID = 0
    public private(set) var config: VirtualDisplayConfig?

    /// True when we have disabled other physical displays via the headless SPI.
    private var headlessActive = false

    /// A created display whose promotion failed. Kept alive so the user can
    /// still switch to it manually instead of losing the only replacement.
    private var unclaimedRef: VSCDisplayRef?

    /// Retries the HiDPI mode selection while WindowServer registers it.
    private var hidpiRetry: DispatchSourceTimer?

    /// Whether the private SPI needed for headless mode exists on this macOS.
    public static var headlessSupported: Bool { vsc_headless_supported() }

    private func displayUUID(_ id: CGDirectDisplayID) -> String {
        guard id != 0, let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() else {
            return "none"
        }
        return (CFUUIDCreateString(nil, uuid) as String?) ?? "unknown"
    }

    /// `vsc_set_main_display` can fail while WindowServer is still registering
    /// the new display. Retry briefly before giving up instead of rolling back.
    private func promoteWithRetry(_ id: CGDirectDisplayID, attempts: Int = 40,
                                  interval: TimeInterval = 0.25) -> (Bool, Int) {
        for attempt in 1...attempts {
            if vsc_set_main_display(id) { return (true, attempt) }
            if attempt < attempts { Thread.sleep(forTimeInterval: interval) }
        }
        return (false, attempts)
    }

    @discardableResult
    public func create(_ cfg: VirtualDisplayConfig) -> Bool {
        let started = CFAbsoluteTimeGetCurrent()
        let previousID = displayID
        let previousWasHeadless = headlessActive
        let oldRef = ref
        hidpiRetry?.cancel()
        hidpiRetry = nil
        if let stale = unclaimedRef {
            vsc_destroy(stale)
            unclaimedRef = nil
        }

        displayLog.info("create.begin old=\(previousID, privacy: .public) oldUUID=\(self.displayUUID(previousID), privacy: .public) new=\(cfg.logicalWidth)x\(cfg.logicalHeight) physical=\(cfg.physicalWidth)x\(cfg.physicalHeight) hz=\(Int(cfg.refreshRate), privacy: .public) hidpi=\(cfg.hidpi, privacy: .public) headless=\(cfg.headless, privacy: .public)")

        // 1. Build the replacement first. The old display stays alive until the
        //    new one is fully configured, so there is never a moment with zero
        //    capturable displays (UU drops when its capture target disappears).
        let pw = cfg.physicalWidth
        let ph = cfg.physicalHeight
        // Geometry-encoded name => a distinct EDID-ish identity per physical size,
        // so macOS does not confuse window layouts across different geometries.
        let effectiveName = "\(cfg.name) \(pw)x\(ph)"

        let created: (VSCDisplayRef, UInt32)? = effectiveName.withCString { namePtr in
            var c = VSCDisplayConfig(
                width: pw,
                height: ph,
                refreshRate: cfg.refreshRate,
                scale: cfg.scale,
                ppi: cfg.ppi,
                name: namePtr,
                headless: cfg.headless
            )
            var id: UInt32 = 0
            guard let r = vsc_create(&c, &id), id != kCGNullDirectDisplay else { return nil }
            return (r, id)
        }

        guard let (newRef, newID) = created else {
            displayLog.error("create.fail reason=vsc_create old=\(previousID, privacy: .public) keptOld=true")
            return false
        }

        // 2. Promote/fence the new display before the old handle is released.
        if cfg.headless {
            let (promoted, attempts) = promoteWithRetry(newID)
            guard promoted else {
                // Rollback only for a failed vsc_create. Here the replacement
                // exists and may be perfectly usable, so keep it alive for a
                // manual main-display switch instead of destroying the screen.
                unclaimedRef = newRef
                displayLog.error("create.promote.fail new=\(newID, privacy: .public) uuid=\(self.displayUUID(newID), privacy: .public) attempts=\(attempts, privacy: .public) keptNew=true old=\(previousID, privacy: .public)")
                return false
            }
            displayLog.info("create.promote.ok new=\(newID, privacy: .public) attempts=\(attempts, privacy: .public)")
            let disabled = vsc_disable_other_displays(newID)
            headlessActive = disabled > 0
            displayLog.info("create.headless new=\(newID, privacy: .public) disabled=\(disabled, privacy: .public)")
        } else if previousWasHeadless {
            // Leaving headless: the physical screens are still disabled. Bring
            // them back only after the replacement exists; restoring earlier
            // would leave a window with neither the virtual nor the physical
            // screen available.
            _ = vsc_set_main_display(newID)
            vsc_restore_displays()
            headlessActive = false
            displayLog.info("create.restore new=\(newID, privacy: .public)")
        }

        // 3. Commit the replacement, then release the old display.
        ref = newRef
        displayID = newID
        config = cfg
        if let oldRef {
            displayLog.info("destroy.old id=\(previousID, privacy: .public) uuid=\(self.displayUUID(previousID), privacy: .public)")
            vsc_destroy(oldRef)
        }

        startHiDPIRetryIfNeeded(cfg)
        let ms = String(format: "%.1f", (CFAbsoluteTimeGetCurrent() - started) * 1000)
        displayLog.info("create.done new=\(newID, privacy: .public) uuid=\(self.displayUUID(newID), privacy: .public) ms=\(ms, privacy: .public)")
        return true
    }

    public func destroy() {
        displayLog.info("destroy.request id=\(self.displayID, privacy: .public) uuid=\(self.displayUUID(self.displayID), privacy: .public) headless=\(self.headlessActive, privacy: .public)")
        restoreDisplaysIfNeeded()
        destroyVirtual()
    }

    /// Pure teardown of the virtual display handle, with no display restoration.
    private func destroyVirtual() {
        hidpiRetry?.cancel()
        hidpiRetry = nil
        if let r = ref {
            displayLog.info("destroy.virtual id=\(self.displayID, privacy: .public)")
            vsc_destroy(r)
        }
        ref = nil
        displayID = 0
        config = nil
    }

    /// WindowServer registers the 2x mode asynchronously and can take tens of
    /// seconds for some geometries. Poll once the initial switch has failed, so
    /// the desktop never stays stuck at 1x (half-size UI).
    private func startHiDPIRetryIfNeeded(_ cfg: VirtualDisplayConfig) {
        hidpiRetry?.cancel()
        hidpiRetry = nil
        guard cfg.hidpi, displayID != 0 else { return }

        let id = displayID
        let pw = cfg.physicalWidth
        let ph = cfg.physicalHeight
        let lw = UInt32((Double(pw) / cfg.scale).rounded())
        let lh = UInt32((Double(ph) / cfg.scale).rounded())
        if vsc_apply_hidpi_mode(id, pw, ph, lw, lh) { return }

        var attempts = 0
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + 0.5, repeating: 0.5)
        timer.setEventHandler { [weak self] in
            guard let self, self.displayID == id else { return }
            attempts += 1
            if vsc_apply_hidpi_mode(id, pw, ph, lw, lh) || attempts >= 120 {
                self.hidpiRetry?.cancel()
                self.hidpiRetry = nil
            }
        }
        timer.resume()
        hidpiRetry = timer
    }

    /// Bring back any other displays we disabled, once. Idempotent.
    private func restoreDisplaysIfNeeded() {
        if headlessActive {
            vsc_restore_displays()
            headlessActive = false
        }
    }

    /// Live change primitive: destroy + recreate at a new config.
    @discardableResult
    public func reconfigure(_ cfg: VirtualDisplayConfig) -> Bool { create(cfg) }

    deinit {
        restoreDisplaysIfNeeded()
        destroyVirtual()
    }
}
