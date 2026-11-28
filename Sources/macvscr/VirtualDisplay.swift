import Foundation
import CoreGraphics
import ColorSync
import os
import VSCBridge
import macvscrCore

/// Lifecycle log for display swaps. Kept internal so the menu/apply path can
/// emit the same timeline (subsystem: com.macvscr.display).
let displayLog = Logger(subsystem: "com.macvscr.display", category: "lifecycle")

/// Opt-in stderr trace (MACVSCR_DIAG=1) for headless/display debugging. Silent
/// by default; os_log is not capturable in some sandboxed test environments.
func vdiag(_ s: String) {
    guard ProcessInfo.processInfo.environment["MACVSCR_DIAG"] != nil else { return }
    FileHandle.standardError.write(Data(("VSC " + s + "\n").utf8))
}

/// Owns a single virtual display. Geometry changes are destroy + recreate
/// (the private SPI's applySettings alone does not reliably change maxPixels*).
///
/// Headless mode adds one lifecycle rule: other displays are disabled while
/// headless is active, so before tearing down the virtual display we must bring
/// them back — otherwise there would be a moment with zero active screens.
public final class VirtualDisplay {
    private var ref: VSCDisplayRef?
    /// Descriptor backing ceiling of `ref`; lets a smaller geometry be applied
    /// in place instead of destroying and rebuilding the only virtual display.
    private var refCapacity: (UInt32, UInt32)?
    /// 2x physical sizes pre-registered in the current descriptor's mode family.
    /// Switching to one of these only selects an existing mode.
    private var modeFamily: [(UInt32, UInt32)] = []
    /// Common 2x sizes pre-registered at creation so live switches never need a
    /// rebuild. The envelope is 2560x2048, enough for every 16:10 / portrait
    /// preset up to 1280x1000 logical.
    private static let commonModes: [(UInt32, UInt32)] = [
        (2560, 1600),   // 1280x800 @2x (MBP)
        (1920, 1508),   // 960x754 @2x  (UU 1/2)
        (1704, 2010),   // 852x1005 @2x (UU 1/3)
        (1920, 1528),   // 960x764 @2x  (RD 1/2)
        (1704, 2036),   // 852x1018 @2x (RD 1/3)
        (2560, 1440),   // 1280x720 @2x
        (1920, 1080),   // 960x540 @2x
    ]
    public private(set) var displayID: CGDirectDisplayID = 0
    public private(set) var config: VirtualDisplayConfig?

    /// Set when mirroring the dummy plug demonstrably drops the requested
    /// HiDPI mode. 2x always wins: the mirror is rolled back and not retried
    /// until the user changes the display policy explicitly.
    private var mirrorSuppressed = false

    /// True when we have disabled other physical displays via the headless SPI.
    private var headlessActive = false

    /// Display IDs we disabled by policy (mirror/real kept on, blacklist off).
    /// Kept separate from the bridge's reversible list so teardown can restore
    /// exactly what we touched, without resurrecting retired ghosts.
    private var policyDisabledIDs: [CGDirectDisplayID] = []
    /// Display IDs we mirrored onto the virtual display, to un-mirror on exit.
    private var policyMirroredIDs: [CGDirectDisplayID] = []

    /// A freshly enabled HDMI dummy plug can take a moment to register with
    /// WindowServer; the first mirror attempt then fails. Retry a few times so
    /// it still ends up mirroring the virtual display without recreating it.
    private var policyRetry: DispatchSourceTimer?

    /// External software (remote desktop tools, System Settings) can reconfigure
    /// the HDMI dummy plug at any moment, and that transaction drops our mirror
    /// set. A low-frequency watchdog repairs mirror/main without recreating the
    /// virtual display, so capture stays stable.
    private var policyWatchdog: DispatchSourceTimer?
    /// Consecutive failed watchdog repairs. Backoff grows and repair stops
    /// after a cap so a permanently failing mirror cannot blink forever.
    private var policyRepairFailures = 0
    private var policyRepairDelay: TimeInterval = 4
    private var policyGaveUp = false
    private static let policyRepairMaxFailures = 5

    /// User-authored display classification (mirror / real / disabled), loaded
    /// fresh on every apply so menu edits take effect without a restart.
    public var displayPolicy: DisplayPolicy = DisplayPolicyStore.load()

    /// Fired whenever the display actually scanning out changes (fallback to
    /// 1x at create time, or a later successful upgrade to HiDPI). The tray
    /// persists this value so a restart reuses the resolution that really
    /// worked instead of chasing a 2x mode that never registers.
    public var onEffectiveConfigChanged: ((VirtualDisplayConfig) -> Void)?
    /// Fired once when automatic mirror/main repair gives up, so the tray can
    /// report it without any further display transactions.
    public var onRepairFailure: ((String) -> Void)?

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

    /// Re-apply the current policy from disk (called when the user edits a
    /// display role in the menu). Does NOT recreate the virtual display, so
    /// there is no mode-family teardown and no extra blink.
    public func reapplyDisplayPolicy() {
        guard let cfg = config, cfg.headless else { return }
        policyRetry?.cancel()
        policyRetry = nil
        // An explicit user role edit is allowed to try mirroring again.
        mirrorSuppressed = false
        // Undo only what this layer touched, then build a fresh plan.
        restoreDisplayPolicy()
        applyDisplayPolicy(cfg)
    }

    /// Enumerate online displays and build the headless plan. Virtual displays
    /// (including our own) are never targets: mirroring or disabling the only
    /// screen we own would re-create the zero-display crash.
    private func applyDisplayPolicy(_ cfg: VirtualDisplayConfig) {
        guard cfg.headless else { return }
        let n = vsc_list_displays(nil, 0)
        guard n > 0 else { return }
        var raw = [VSCDisplayInfo](repeating: VSCDisplayInfo(), count: Int(n))
        let written = vsc_list_displays(&raw, Int32(n))
        let displays: [DisplayPlan.Display] = raw.prefix(Int(written)).map { info in
            DisplayPlan.Display(
                id: info.id,
                fingerprint: DisplayFingerprint(vendor: info.vendor,
                                                model: info.model,
                                                serial: info.serial),
                isVirtual: info.isVirtual,
                isBuiltin: info.builtin,
                isMain: info.isMain)
        }
        displayPolicy = DisplayPolicyStore.load()
        let plan = DisplayPlan.make(displays: displays, virtualID: displayID,
                                    policy: displayPolicy, headless: true)
        // 2x always wins: once a mirror was proven to drop the HiDPI mode, do
        // not retry it until the user explicitly edits the display policy.
        let mirrorTargets = mirrorSuppressed ? [] : plan.mirrorIDs
        displayLog.info("policy.plan virtual=\(self.displayID, privacy: .public) mirror=\(mirrorTargets, privacy: .public) real=\(plan.realIDs, privacy: .public) disable=\(plan.disableIDs, privacy: .public) main=\(plan.mainID, privacy: .public) suppressed=\(self.mirrorSuppressed, privacy: .public)")

        // Un-mirror anything that used to be a mirror but is now a real display,
        // so it does not stay frozen on a copy of the virtual screen.
        for id in policyMirroredIDs where !mirrorTargets.contains(id) {
            _ = vsc_set_display_mirror(id, 0)
        }
        var newMirrors: [CGDirectDisplayID] = []
        for id in mirrorTargets {
            if vsc_set_display_mirror(id, displayID) { newMirrors.append(id) }
        }
        policyMirroredIDs = newMirrors

        // If any mirror target failed, retry shortly — the dummy plug may still
        // have been coming online when we first tried.
        if newMirrors.count < mirrorTargets.count {
            startPolicyRetryIfNeeded()
        } else {
            policyRetry?.cancel()
            policyRetry = nil
        }

        var newDisabled: [CGDirectDisplayID] = []
        for id in plan.disableIDs {
            // Un-mirror before disabling; a disabled mirror often comes back
            // stuck in a mirror set on the next enable.
            _ = vsc_set_display_mirror(id, 0)
            if vsc_set_display_enabled(id, false) { newDisabled.append(id) }
        }
        policyDisabledIDs = newDisabled

        // Set main LAST: back-to-back global display transactions make the
        // mirror call get rejected while WindowServer is still settling the
        // main-display change. A real display owns the menu bar when present;
        // otherwise the virtual display stays main (classic headless).
        _ = promoteWithRetry(plan.mainID, attempts: 20, interval: 0.25)
        // Keep repairing mirror/main if an external tool rewrites the dummy
        // plug's mode later — that transaction silently drops our mirror set.
        startPolicyWatchdogIfNeeded()
    }

    /// Permanently retire every virtual display except the one we hold. A
    /// CGVirtualDisplay belongs to the process that created it; when that
    /// process exits without releasing it, the screen stays online forever
    /// with nobody able to destroy it. Left alone it steals the menu bar,
    /// confuses capture, and shows up as a second "virtual display".
    ///
    /// Called only after our replacement is confirmed online, so disabling an
    /// orphan can never create a zero-display state. Orphans are marked retired
    /// first (no restore path may resurrect them) and disabled through the
    /// policy helper, which deliberately does NOT record them for teardown.
    @discardableResult
    private func retireOrphanVirtualDisplays(keeping keepID: CGDirectDisplayID) -> Bool {
        let n = vsc_list_displays(nil, 0)
        guard n > 0 else { return false }
        var raw = [VSCDisplayInfo](repeating: VSCDisplayInfo(), count: Int(n))
        let written = vsc_list_displays(&raw, Int32(n))
        let displays: [DisplayPlan.Display] = raw.prefix(Int(written)).map { info in
            DisplayPlan.Display(
                id: info.id,
                fingerprint: DisplayFingerprint(vendor: info.vendor,
                                                model: info.model,
                                                serial: info.serial),
                isVirtual: info.isVirtual,
                isBuiltin: info.builtin,
                isMain: info.isMain)
        }
        let orphans = DisplayPlan.orphanVirtualIDs(in: displays, keeping: keepID)
        guard !orphans.isEmpty else { return false }
        var retired = 0
        for id in orphans {
            // Mark before disabling: vsc_remember_disabled skips retired IDs,
            // so a later teardown cannot bring the ghost back online.
            vsc_mark_retired(id)
            if vsc_set_display_enabled(id, false) {
                retired += 1
                displayLog.info("orphan.retire id=\(id, privacy: .public) kept=\(keepID, privacy: .public)")
            } else {
                displayLog.error("orphan.disable.fail id=\(id, privacy: .public) kept=\(keepID, privacy: .public)")
            }
        }
        vdiag("orphan.retire ids=\(orphans) kept=\(keepID) disabled=\(retired)")
        return retired > 0
    }

    /// Mirror every policy-selected target that is not mirrored yet. Idempotent
    /// and blink-free: already-mirrored displays are left untouched.
    private func retryMirrorTargets() {
        guard !mirrorSuppressed else { return }
        guard displayID != 0, let cfg = config, cfg.headless else { return }
        let n = vsc_list_displays(nil, 0)
        guard n > 0 else { return }
        var raw = [VSCDisplayInfo](repeating: VSCDisplayInfo(), count: Int(n))
        let written = vsc_list_displays(&raw, Int32(n))
        for info in raw.prefix(Int(written)) where !info.isVirtual && info.id != 0 {
            let fp = DisplayFingerprint(vendor: info.vendor, model: info.model, serial: info.serial)
            guard displayPolicy.role(for: fp) == .mirror else { continue }
            guard !policyMirroredIDs.contains(info.id) else { continue }
            if vsc_set_display_mirror(info.id, displayID) {
                policyMirroredIDs.append(info.id)
                // Mirroring can reassign main; put it back on our display so
                // the menu bar does not end up on the HDMI dummy plug.
                _ = vsc_set_main_display(displayID)
                displayLog.info("policy.mirror.retry.ok id=\(info.id, privacy: .public) main=\(CGMainDisplayID(), privacy: .public)")
            }
        }
    }

    /// Re-try mirroring a few times with backoff, then stop. Never recreates
    /// the virtual display, so there is no extra blink.
    private func startPolicyRetryIfNeeded() {
        policyRetry?.cancel()
        policyRetry = nil
        guard let cfg = config, cfg.headless, displayID != 0 else { return }
        var attempt = 0
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + 1, repeating: 1)
        timer.setEventHandler { [weak self] in
            guard let self, let cfg = self.config, cfg.headless else {
                self?.policyRetry?.cancel()
                self?.policyRetry = nil
                return
            }
            attempt += 1
            // Only retry mirroring; do not re-apply the whole policy (that
            // would un-mirror then re-mirror, causing visible blinks).
            self.retryMirrorTargets()
            if attempt >= 2 {
                self.policyRetry?.cancel()
                self.policyRetry = nil
            }
        }
        timer.resume()
        policyRetry = timer
    }

    /// Which display should own the menu bar right now, per the current policy.
    private func expectedMainDisplayID() -> CGDirectDisplayID {
        guard let cfg = config else { return displayID }
        let n = vsc_list_displays(nil, 0)
        guard n > 0 else { return displayID }
        var raw = [VSCDisplayInfo](repeating: VSCDisplayInfo(), count: Int(n))
        let written = vsc_list_displays(&raw, Int32(n))
        let displays = raw.prefix(Int(written)).map { info in
            DisplayPlan.Display(
                id: info.id,
                fingerprint: DisplayFingerprint(vendor: info.vendor,
                                                model: info.model,
                                                serial: info.serial),
                isVirtual: info.isVirtual,
                isBuiltin: info.builtin,
                isMain: info.isMain)
        }
        return DisplayPlan.make(displays: displays, virtualID: displayID,
                                policy: displayPolicy, headless: cfg.headless).mainID
    }

    /// Repair mirror/main state that an external display transaction tore down.
    /// Low frequency and idempotent: only screens that actually drifted are
    /// touched, and the virtual display is never recreated.
    private func startPolicyWatchdogIfNeeded() {
        guard config?.headless == true, displayID != 0 else { return }
        policyWatchdog?.cancel()
        policyWatchdog = nil
        policyGaveUp = false
        policyRepairFailures = 0
        policyRepairDelay = 4
        schedulePolicyWatchdog(after: 4)
    }

    /// One-shot watchdog with exponential backoff (4/8/16/32/60s). A repair
    /// that cannot change state must not repeat at a fixed fast interval: every
    /// attempt is a WindowServer transaction and blinks the physical screen.
    private func schedulePolicyWatchdog(after delay: TimeInterval) {
        guard config?.headless == true, displayID != 0, !policyGaveUp else { return }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + delay)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            self.policyWatchdog?.cancel()
            self.policyWatchdog = nil
            guard self.config?.headless == true, self.displayID != 0 else { return }
            if self.repairPolicyOnce() {
                self.policyRepairFailures = 0
                self.policyRepairDelay = 4
                self.schedulePolicyWatchdog(after: 4)
            } else {
                self.policyRepairFailures += 1
                if self.policyRepairFailures >= Self.policyRepairMaxFailures {
                    self.policyGaveUp = true
                    displayLog.error("policy.watchdog.giveup failures=\(self.policyRepairFailures, privacy: .public) action=stop_repair_to_avoid_flicker")
                    self.onRepairFailure?(String(
                        format: L10n.s("Mirror/main auto-repair failed repeatedly; stopped retrying to avoid flicker. Current main display %@."),
                        "\(CGMainDisplayID())"))
                } else {
                    self.policyRepairDelay = min(self.policyRepairDelay * 2, 60)
                    displayLog.error("policy.watchdog.backoff failures=\(self.policyRepairFailures, privacy: .public) next=\(self.policyRepairDelay, privacy: .public)s")
                    self.schedulePolicyWatchdog(after: self.policyRepairDelay)
                }
            }
        }
        timer.resume()
        policyWatchdog = timer
    }

    /// Try to repair mirror/main once. Returns false when a needed change was
    /// attempted but the system state did not actually change.
    private func repairPolicyOnce() -> Bool {
        var attempted = false
        var failed = false
        let n = vsc_list_displays(nil, 0)
        if n > 0 {
            var raw = [VSCDisplayInfo](repeating: VSCDisplayInfo(), count: Int(n))
            let written = vsc_list_displays(&raw, Int32(n))
            var drifted = false
            if !mirrorSuppressed {
                for info in raw.prefix(Int(written)) where !info.isVirtual && info.id != 0 {
                    let fp = DisplayFingerprint(vendor: info.vendor,
                                                model: info.model,
                                                serial: info.serial)
                    guard displayPolicy.role(for: fp) == .mirror else { continue }
                    if CGDisplayIsInMirrorSet(info.id) == 0
                        || CGDisplayMirrorsDisplay(info.id) != displayID {
                        drifted = true
                        break
                    }
                }
            }
            if drifted {
                attempted = true
                policyMirroredIDs.removeAll()
                retryMirrorTargets()
                // Verify the repair actually landed.
                for info in raw.prefix(Int(written)) where !info.isVirtual && info.id != 0 {
                    let fp = DisplayFingerprint(vendor: info.vendor,
                                                model: info.model,
                                                serial: info.serial)
                    guard displayPolicy.role(for: fp) == .mirror else { continue }
                    if CGDisplayIsInMirrorSet(info.id) == 0
                        || CGDisplayMirrorsDisplay(info.id) != displayID {
                        failed = true
                        break
                    }
                }
                vdiag("policy.watchdog repair mirror failed=\(failed)")
            }
        }
        let expected = expectedMainDisplayID()
        if expected != 0 && CGMainDisplayID() != expected {
            attempted = true
            _ = promoteWithRetry(expected, attempts: 8, interval: 0.25)
            if CGMainDisplayID() != expected { failed = true }
            vdiag("policy.watchdog repair main=\(CGMainDisplayID()) expected=\(expected) failed=\(failed)")
        }
        return !(attempted && failed)
    }

    /// Undo the policy changes above: un-mirror, re-enable, hand the virtual
    /// display back the menu bar. Idempotent.
    private func restoreDisplayPolicy() {
        policyWatchdog?.cancel()
        policyWatchdog = nil
        if !policyMirroredIDs.isEmpty {
            for id in policyMirroredIDs { _ = vsc_set_display_mirror(id, 0) }
            policyMirroredIDs.removeAll()
        }
        if !policyDisabledIDs.isEmpty {
            for id in policyDisabledIDs { _ = vsc_set_display_enabled(id, true) }
            policyDisabledIDs.removeAll()
        }
    }

    @discardableResult
    public func create(_ cfg: VirtualDisplayConfig, allowStartupFallback: Bool = true) -> Bool {
        let started = CFAbsoluteTimeGetCurrent()
        let previousID = displayID
        let previousWasHeadless = headlessActive
        let previousConfig = config
        let oldRef = ref
        hidpiRetry?.cancel()
        hidpiRetry = nil
        if let stale = unclaimedRef {
            vsc_destroy(stale)
            unclaimedRef = nil
        }

        displayLog.info("create.begin old=\(previousID, privacy: .public) oldUUID=\(self.displayUUID(previousID), privacy: .public) new=\(cfg.logicalWidth)x\(cfg.logicalHeight) physical=\(cfg.physicalWidth)x\(cfg.physicalHeight) hz=\(Int(cfg.refreshRate), privacy: .public) hidpi=\(cfg.hidpi, privacy: .public) headless=\(cfg.headless, privacy: .public)")
        vdiag("create.begin old=\(previousID) new=\(cfg.logicalWidth)x\(cfg.logicalHeight) px=\(cfg.physicalWidth)x\(cfg.physicalHeight) hidpi=\(cfg.hidpi) headless=\(cfg.headless)")

        // 0. Reuse a display left behind by a previous process when it already
        //    covers the requested config; otherwise record the occupied slot.
        if oldRef == nil, previousID == 0, let adopted = adoptOrphan(for: cfg) {
            return adopted
        }

        // Keep a generous descriptor ceiling and pre-register the common 2x
        // sizes, so a later switch is a pure mode selection (no rebuild, no
        // re-apply, stable UUID, no mirror transaction).
        let capacity: (UInt32, UInt32) = (max(cfg.physicalWidth, 2560),
                                          max(cfg.physicalHeight, 2400))
        modeFamily = Self.commonModes
        if !modeFamily.contains(where: { $0 == (cfg.physicalWidth, cfg.physicalHeight) }) {
            modeFamily.append((cfg.physicalWidth, cfg.physicalHeight))
        }
        var session = CreateSession()
        var pending: VSCDisplayRef?
        var pendingID: CGDirectDisplayID = 0
        var lastReason = "none"

        func ensureObject(_ config: VirtualDisplayConfig, label: String) -> Bool {
            switch session.nextStep() {
            case .create:
                guard let (r, id, applied) = makeDisplay(config, capacity: capacity) else {
                    session.created(false)
                    lastReason = "vsc_create_null"
                    displayLog.error("create.null attempt=\(session.attempts, privacy: .public) \(label, privacy: .public)")
                    return false
                }
                pending = r
                pendingID = id
                session.created(true)
                displayLog.info("create.applied attempt=\(session.attempts, privacy: .public) id=\(id, privacy: .public) applied=\(applied, privacy: .public) uuid=\(self.displayUUID(id), privacy: .public) physical=\(config.physicalWidth)x\(config.physicalHeight) hidpi=\(config.hidpi, privacy: .public) \(label, privacy: .public)")
                return true
            case .reapply:
                guard let r = pending else { return false }
                let applied = reapply(r, config, capacity: capacity)
                pendingID = vsc_display_id(r)
                displayLog.info("create.reuse attempt=\(session.attempts, privacy: .public) id=\(pendingID, privacy: .public) applied=\(applied, privacy: .public) uuid=\(self.displayUUID(pendingID), privacy: .public) \(label, privacy: .public)")
                return true
            }
        }

        // 1. Create once + validate with bounded backoff. Retries only re-apply
        //    settings; the old display stays alive until a replacement passes
        //    every check, so there is never a moment with zero displays.
        let deadline = Date().addingTimeInterval(DisplayRecovery.budget)
        while true {
            if ensureObject(cfg, label: "phase=2x"), pending != nil {
                let v = validate(pendingID, cfg)
                vdiag("create.phase2x attempt=\(session.attempts) id=\(pendingID) valid=\(v.valid) modes=\(v.modeCount) \(v.summary)")
                if v.valid {
                    displayLog.info("create.valid attempt=\(session.attempts, privacy: .public) new=\(pendingID, privacy: .public) uuid=\(self.displayUUID(pendingID), privacy: .public)")
                    return commit(pending!, pendingID, cfg: cfg, oldRef: oldRef, previousID: previousID,
                                  previousWasHeadless: previousWasHeadless,
                                  started: started, session: session)
                }
                lastReason = v.summary
                displayLog.error("create.invalid attempt=\(session.attempts, privacy: .public) reason=\(v.summary, privacy: .public)")
            }
            let now = Date()
            if now >= deadline { break }
            let delay = min(DisplayRecovery.delay(afterAttempt: session.attempts), deadline.timeIntervalSince(now))
            Thread.sleep(forTimeInterval: max(0.2, delay))
        }

        // Release the failed object exactly once before any fallback; keeping it
        // alive would occupy the single virtual-display slot.
        if session.destroyOnce(), let r = pending {
            displayLog.info("create.destroy id=\(pendingID, privacy: .public) uuid=\(self.displayUUID(pendingID), privacy: .public)")
            vsc_destroy(r)
            pending = nil
        }
        // Never self-destruct: with an old display alive, keep it untouched and
        // fail. At startup (no old display) guarantee a capturable screen with
        // an explicitly reported 1x fallback of the SAME logical size; no
        // smaller sizes, no silent downgrade.
        if oldRef == nil && allowStartupFallback {
            let fb = DisplayRecovery.startupFallback(of: cfg)
            if let (r, id, applied) = makeDisplay(fb, capacity: capacity) {
                let v = validate(id, fb, physical: (fb.logicalWidth, fb.logicalHeight))
                if v.valid {
                    displayLog.error("create.startup_fallback requested=\(cfg.logicalWidth)x\(cfg.logicalHeight)@2x effective=\(fb.logicalWidth)x\(fb.logicalHeight)@1x applied=\(applied, privacy: .public) reason=\(lastReason, privacy: .public)")
                    return commit(r, id, cfg: fb, oldRef: nil, previousID: 0,
                                  previousWasHeadless: false, started: started, session: session)
                }
                displayLog.error("create.startup_fallback.invalid size=\(fb.logicalWidth)x\(fb.logicalHeight) reason=\(v.summary, privacy: .public)")
                vsc_destroy(r)
            }
        }
        displayLog.error("create.fail reason=\(lastReason, privacy: .public) keptOld=\(oldRef != nil, privacy: .public) \(session.summary, privacy: .public) action=\(oldRef != nil ? "keep_current" : "no_virtual_display")")
        if let previousConfig, oldRef != nil {
            displayLog.info("create.fail.watchdog id=\(previousID, privacy: .public) target=\(previousConfig.logicalWidth)x\(previousConfig.logicalHeight) hidpi=\(previousConfig.hidpi, privacy: .public)")
            startHiDPIRetryIfNeeded(previousConfig)
        }
        return false
    }

    // MARK: - Resilient creation helpers

    /// Build the C config for `cfg`. `capacity` is the descriptor's backing
    /// ceiling: the target physical size even for a 1x fallback, so the same
    /// object can later be upgraded to 2x in place.
    private func withConfig<T>(_ cfg: VirtualDisplayConfig, capacity: (UInt32, UInt32),
                               _ body: (inout VSCDisplayConfig) -> T) -> T {
        let pw = cfg.physicalWidth
        let ph = cfg.physicalHeight
        // Geometry-encoded name => a distinct EDID-ish identity per physical size,
        // so macOS does not confuse window layouts across different geometries.
        let effectiveName = "\(cfg.name) \(pw)x\(ph)"
        return effectiveName.withCString { namePtr in
            var c = VSCDisplayConfig(
                width: pw,
                height: ph,
                refreshRate: cfg.refreshRate,
                scale: cfg.scale,
                ppi: cfg.ppi,
                name: namePtr,
                headless: cfg.headless,
                maxWidth: capacity.0,
                maxHeight: capacity.1
            )
            return body(&c)
        }
    }

    private func makeDisplay(_ cfg: VirtualDisplayConfig, capacity: (UInt32, UInt32))
        -> (VSCDisplayRef, CGDirectDisplayID, Bool)? {
        withConfig(cfg, capacity: capacity) { c in
            var id: UInt32 = 0
            var applied = false
            let family = modeFamily
            let widths = family.map { $0.0 }
            let heights = family.map { $0.1 }
            return widths.withUnsafeBufferPointer { wp in
                heights.withUnsafeBufferPointer { hp in
                    guard let r = vsc_create(&c, wp.baseAddress, hp.baseAddress, UInt32(family.count),
                                             &id, &applied), id != kCGNullDirectDisplay else { return nil }
                    return (r, id, applied)
                }
            }
        }
    }

    private func reapply(_ ref: VSCDisplayRef, _ cfg: VirtualDisplayConfig,
                         capacity: (UInt32, UInt32)) -> Bool {
        withConfig(cfg, capacity: capacity) { c in
            let family = modeFamily
            let widths = family.map { $0.0 }
            let heights = family.map { $0.1 }
            return widths.withUnsafeBufferPointer { wp in
                heights.withUnsafeBufferPointer { hp in
                    vsc_reapply_settings(ref, &c, wp.baseAddress, hp.baseAddress, UInt32(family.count))
                }
            }
        }
    }

    /// Re-assert the requested HiDPI mode after a global CGConfigureDisplay
    /// transaction (headless promote + disable, headless exit + restore, or a
    /// reused display). Such a transaction can drop the virtual display's
    /// HiDPI mode family, so selecting a mode alone is not enough — the
    /// settings must be re-applied to re-register the 2x mode first.
    ///
    /// `ref` is nil for an adopted display left by a previous process: there is
    /// no local CGVirtualDisplay object to re-apply settings on, so we can only
    /// re-select an already-registered mode (the retry timer keeps trying).
    /// Returns whether the target mode is current afterwards.
    @discardableResult
    private func reassertHiDPI(_ ref: VSCDisplayRef?, _ id: CGDirectDisplayID,
                               _ cfg: VirtualDisplayConfig, context: String) -> Bool {
        guard cfg.hidpi, id != 0 else { return true }
        let capacity = (cfg.physicalWidth, cfg.physicalHeight)
        let lw = UInt32((Double(cfg.physicalWidth) / cfg.scale).rounded())
        let lh = UInt32((Double(cfg.physicalHeight) / cfg.scale).rounded())
        if let ref {
            _ = reapply(ref, cfg, capacity: capacity)
        }
        let ok = vsc_apply_hidpi_mode(id, cfg.physicalWidth, cfg.physicalHeight, lw, lh)
        displayLog.info("hidpi.reassert context=\(context, privacy: .public) id=\(id, privacy: .public) hasRef=\(ref != nil, privacy: .public) ok=\(ok, privacy: .public) target=\(cfg.logicalWidth)x\(cfg.logicalHeight)@2x")
        return ok
    }

    /// Verify that `id` is really scanning the requested 2x mode and keep
    /// re-asserting it if a transaction (mirror, orphan retire, main change)
    /// dropped it. Never accepts a 1x result for a HiDPI request.
    private func ensureTargetMode(_ ref: VSCDisplayRef?, _ id: CGDirectDisplayID,
                                  _ cfg: VirtualDisplayConfig, context: String) -> Bool {
        guard cfg.hidpi, id != 0 else { return true }
        for attempt in 1...12 {
            let v = validate(id, cfg)
            if v.online && v.currentIsTarget {
                displayLog.info("mode.verify.ok context=\(context, privacy: .public) id=\(id, privacy: .public) attempt=\(attempt, privacy: .public)")
                return true
            }
            if attempt % 3 == 1, let ref {
                _ = reapply(ref, cfg, capacity: refCapacity ?? (cfg.physicalWidth, cfg.physicalHeight))
            }
            _ = vsc_apply_hidpi_mode(id, cfg.physicalWidth, cfg.physicalHeight,
                                     cfg.logicalWidth, cfg.logicalHeight)
            Thread.sleep(forTimeInterval: 0.25)
        }
        displayLog.error("mode.verify.fail context=\(context, privacy: .public) id=\(id, privacy: .public) target=\(cfg.logicalWidth)x\(cfg.logicalHeight)@2x")
        return false
    }

    private func validate(_ id: CGDirectDisplayID, _ cfg: VirtualDisplayConfig,
                          physical: (UInt32, UInt32)? = nil) -> DisplayValidation {
        var raw = VSCDisplayValidation()
        let pw = physical?.0 ?? cfg.physicalWidth
        let ph = physical?.1 ?? cfg.physicalHeight
        _ = vsc_validate_display(id, cfg.logicalWidth, cfg.logicalHeight, pw, ph, &raw)
        // The requested logical size for a HiDPI config is physical / scale;
        // for a 1x fallback it equals the physical size.
        let scale = physical == nil ? cfg.scale : 1.0
        let lw = UInt32((Double(pw) / scale).rounded())
        let lh = UInt32((Double(ph) / scale).rounded())
        let currentIsTarget = raw.hasMode
            && raw.currentPixelWidth == pw && raw.currentPixelHeight == ph
            && raw.currentWidth == lw && raw.currentHeight == lh
        return DisplayValidation(online: raw.online, hasUUID: raw.hasUUID,
                                 hasMode: raw.hasMode, hasTargetMode: raw.hasTargetMode,
                                 invalidIdentity: raw.invalidIdentity,
                                 suspiciousFlags: raw.suspiciousFlags,
                                 modeCount: Int(raw.modeCount),
                                 currentIsTarget: currentIsTarget)
    }

    private func adoptOrphan(for cfg: VirtualDisplayConfig) -> Bool? {
        let id = vsc_online_virtual_display()
        vdiag("adoptOrphan scan found=\(id)")
        guard id != 0 else { return nil }
        let exact = validate(id, cfg)
        vdiag("adoptOrphan id=\(id) valid=\(exact.valid) modes=\(exact.modeCount) summary=\(exact.summary)")
        // Never adopt: a CGVirtualDisplay belongs to the process that created
        // it, so an "adopted" screen would become an orphan again the moment we
        // exit and we could not destroy it. Retire the leftover and build one
        // we own — never leave a second virtual display online.
        let others = onlineNonVirtualDisplays(excluding: id)
        guard !others.isEmpty else {
            displayLog.error("create.orphan.blocked id=\(id, privacy: .public) reason=\(exact.summary, privacy: .public) action=fail_no_other_display (refusing to risk zero displays)")
            return false
        }
        vsc_mark_retired(id)
        guard vsc_set_display_enabled(id, false) else {
            displayLog.error("create.orphan.disable.fail id=\(id, privacy: .public) summary=\(exact.summary, privacy: .public) others=\(others, privacy: .public)")
            return false
        }
        displayLog.info("create.leftover.retired id=\(id, privacy: .public) others=\(others, privacy: .public) summary=\(exact.summary, privacy: .public)")
        return nil
    }

    /// Online displays that are not virtual (used to prove the machine keeps a
    /// capturable screen while a stale virtual display is retired).
    private func onlineNonVirtualDisplays(excluding id: CGDirectDisplayID) -> [CGDirectDisplayID] {
        let n = vsc_list_displays(nil, 0)
        guard n > 0 else { return [] }
        var raw = [VSCDisplayInfo](repeating: VSCDisplayInfo(), count: Int(n))
        let written = vsc_list_displays(&raw, Int32(n))
        return raw.prefix(Int(written)).compactMap { info in
            guard info.id != id, !info.isVirtual else { return nil }
            return info.id
        }
    }

    private func commit(_ newRef: VSCDisplayRef, _ newID: CGDirectDisplayID,
                        cfg: VirtualDisplayConfig, oldRef: VSCDisplayRef?,
                        previousID: CGDirectDisplayID, previousWasHeadless: Bool,
                        started: CFAbsoluteTime,
                        session: CreateSession) -> Bool {
        // Publish the new display as current BEFORE any policy work: the retry
        // timer, watchdog and mirror helpers all guard on `config?.headless`
        // and `displayID`, so leaving them stale makes every repair a no-op.
        ref = newRef
        refCapacity = (max(cfg.physicalWidth, 2560), max(cfg.physicalHeight, 2400))
        displayID = newID
        config = cfg
        if !cfg.hidpi { mirrorSuppressed = false }

        // A display ID can be reused right after the previous process's leftover
        // was retired; the new object then inherits the disabled state and
        // every main-promotion transaction fails. Re-enable before policy work.
        if CGDisplayIsActive(newID) == 0 {
            let enabled = vsc_set_display_enabled(newID, true)
            displayLog.info("create.enable id=\(newID, privacy: .public) ok=\(enabled, privacy: .public)")
            Thread.sleep(forTimeInterval: 0.3)
        }

        if cfg.headless {
            // Establish HiDPI BEFORE the policy transaction, then verify AFTER
            // it: the mirror commit can tear the 2x mode down again.
            _ = reassertHiDPI(newRef, newID, cfg, context: "commit.headless.enter")
            applyDisplayPolicy(cfg)
            displayLog.info("create.headless new=\(newID, privacy: .public) disabled=\(self.policyDisabledIDs.count, privacy: .public) mirrored=\(self.policyMirroredIDs.count, privacy: .public) intent=\(cfg.headless, privacy: .public)")
            vdiag("commit.headless new=\(newID) disabled=\(self.policyDisabledIDs.count) mirrored=\(self.policyMirroredIDs.count) main=\(CGMainDisplayID())")

            // 2x always wins over mirroring. If the mirror transaction dropped
            // the requested mode, roll the mirror back rather than silently
            // committing a 1x screen.
            if cfg.hidpi,
               !ensureTargetMode(newRef, newID, cfg, context: "commit.post_policy"),
               !policyMirroredIDs.isEmpty {
                let mirrored = policyMirroredIDs
                for id in mirrored { _ = vsc_set_display_mirror(id, 0) }
                policyMirroredIDs.removeAll()
                mirrorSuppressed = true
                displayLog.error("policy.mirror.conflict unmirrored=\(mirrored, privacy: .public) reason=2x_lost")
                if !ensureTargetMode(newRef, newID, cfg, context: "commit.mirror_rolled_back") {
                    displayLog.error("create.mode.fail new=\(newID, privacy: .public) action=abort_mirror_then_2x")
                    vsc_destroy(newRef)
                    ref = nil
                    refCapacity = nil
                    displayID = 0
                    config = nil
                    return false
                }
                // The mirror transaction may have moved the menu bar to the
                // dummy. Re-promote the virtual display: RustDesk captures the
                // main display, so this is what keeps the remote screen right.
                _ = promoteWithRetry(newID, attempts: 20, interval: 0.25)
            }
        } else if previousWasHeadless {
            // Leaving headless: un-mirror and re-enable exactly what we touched
            // (no blanket restore), then give the new display the menu bar.
            restoreDisplayPolicy()
            vsc_restore_displays()
            _ = vsc_set_main_display(newID)
            displayLog.info("create.restore new=\(newID, privacy: .public)")
            _ = reassertHiDPI(newRef, newID, cfg, context: "commit.headless.exit")
        }

        // Headless expresses configuration intent, not "we disabled something":
        // with zero physical displays disabled==0 but headless is still on.
        headlessActive = cfg.headless

        if let oldRef {
            displayLog.info("destroy.old id=\(previousID, privacy: .public) uuid=\(self.displayUUID(previousID), privacy: .public)")
            vsc_destroy(oldRef)
        }
        // Release our own previous handle first, then retire anything that is
        // still lingering from an earlier process. This never touches the old
        // display we just destroyed, and can never leave a zero-display state
        // because `newID` is confirmed online before we get here.
        if retireOrphanVirtualDisplays(keeping: newID) {
            // Disabling an orphan commits another global display transaction;
            // put the mirror/main state back without recreating anything.
            retryMirrorTargets()
            _ = vsc_set_main_display(newID)
        }
        startHiDPIRetryIfNeeded(cfg)

        let ms = String(format: "%.1f", (CFAbsoluteTimeGetCurrent() - started) * 1000)
        // WindowServer reconfiguration proxy: our own destroys for this create.
        let destroys = session.destroys + (oldRef != nil ? 1 : 0)
        displayLog.info("create.done new=\(newID, privacy: .public) uuid=\(self.displayUUID(newID), privacy: .public) hidpi=\(cfg.hidpi, privacy: .public) ms=\(ms, privacy: .public) \(session.summary, privacy: .public) destroysTotal=\(destroys, privacy: .public)")
        return true
    }

    public func destroy() {
        displayLog.info("destroy.request id=\(self.displayID, privacy: .public) uuid=\(self.displayUUID(self.displayID), privacy: .public) headless=\(self.headlessActive, privacy: .public)")
        restoreDisplaysIfNeeded()
        destroyVirtual()
    }

    /// Graceful termination path used by SIGTERM/SIGINT and app quit: release
    /// our own display so the next process can create one (a killed process can
    /// leave the virtual display registered until logout).
    public func shutdown() {
        displayLog.info("shutdown.request id=\(self.displayID, privacy: .public)")
        destroy()
    }

    /// Pure teardown of the virtual display handle, with no display restoration.
    private func destroyVirtual() {
        hidpiRetry?.cancel()
        hidpiRetry = nil
        policyRetry?.cancel()
        policyRetry = nil
        policyWatchdog?.cancel()
        policyWatchdog = nil
        if let r = ref {
            displayLog.info("destroy.virtual id=\(self.displayID, privacy: .public)")
            vsc_destroy(r)
        }
        ref = nil
        refCapacity = nil
        displayID = 0
        config = nil
    }

    /// True when the live display is scanning out exactly `cfg`'s mode. An
    /// external tool (RustDesk "change resolution", display settings, another
    /// virtual-display utility) can switch the mode behind our back while the
    /// persisted config still says something else — compare the real mode, not
    /// just our config snapshot.
    public func matches(_ cfg: VirtualDisplayConfig) -> Bool {
        guard config == cfg, displayID != 0,
              let m = CGDisplayCopyDisplayMode(displayID) else { return false }
        return m.pixelWidth == Int(cfg.physicalWidth)
            && m.pixelHeight == Int(cfg.physicalHeight)
            && m.width == Int(cfg.logicalWidth)
            && m.height == Int(cfg.logicalHeight)
    }

    /// WindowServer registers the 2x mode asynchronously and can take tens of
    /// seconds for some geometries. Fast retry gets us onto 2x at startup; once
    /// there, a low-frequency watchdog restores the exact mode if an external
    /// tool switches it (RustDesk "change resolution" does exactly this). The
    /// watchdog only touches the mode when it actually differs, so it does not
    /// generate display-config transactions — and thus no remote-view SWITCH —
    /// while everything is already correct.
    private func startHiDPIRetryIfNeeded(_ cfg: VirtualDisplayConfig) {
        hidpiRetry?.cancel()
        hidpiRetry = nil
        guard cfg.hidpi, displayID != 0 else { return }

        let id = displayID
        let pw = cfg.physicalWidth
        let ph = cfg.physicalHeight
        let lw = UInt32((Double(pw) / cfg.scale).rounded())
        let lh = UInt32((Double(ph) / cfg.scale).rounded())

        func isTargetMode() -> Bool {
            guard let m = CGDisplayCopyDisplayMode(id) else { return false }
            return m.pixelWidth == Int(pw) && m.pixelHeight == Int(ph)
                && m.width == Int(lw) && m.height == Int(lh)
        }

        var attempts = 0
        var watching = false
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + 0.5, repeating: 0.5)
        timer.setEventHandler { [weak self] in
            guard let self, self.displayID == id else {
                vdiag("hidpi.timer skip self.id=\(self?.displayID ?? 0) expected=\(id)")
                return
            }
            if isTargetMode() {
                if !watching {
                    watching = true
                    timer.schedule(deadline: .now() + 3, repeating: 3)
                    displayLog.info("hidpi.watchdog.on id=\(id, privacy: .public) target=\(lw)x\(lh) px=\(pw)x\(ph)")
                }
                return
            }
            if watching {
                // External change: restore the exact requested mode on the
                // SAME display (no destroy/create, so the display ID and any
                // remote capture target stay stable).
                let switched = vsc_apply_hidpi_mode(id, pw, ph, lw, lh)
                displayLog.info("hidpi.watchdog.restore id=\(id, privacy: .public) switched=\(switched, privacy: .public)")
                if !switched, let ref = self.ref {
                    _ = self.reapply(ref, cfg, capacity: self.refCapacity ?? (pw, ph))
                }
                // A mode-switch transaction can drop the mirror set and hand
                // the menu bar back to the dummy plug. Re-assert both without
                // recreating the display, so remote capture stays stable.
                self.retryMirrorTargets()
                _ = vsc_set_main_display(id)
                return
            }
            attempts += 1
            // A headless display-config transaction can drop the HiDPI mode
            // family entirely. Switching modes alone then can never succeed —
            // re-apply settings periodically to re-register the 2x mode when
            // we own the display (nil ref = adopted display, re-select only).
            if vsc_apply_hidpi_mode(id, pw, ph, lw, lh) {
                watching = true
                timer.schedule(deadline: .now() + 3, repeating: 3)
                displayLog.info("hidpi.watchdog.on id=\(id, privacy: .public) after=\(attempts, privacy: .public) attempts")
                return
            }
            if attempts >= 120 {
                displayLog.error("hidpi.retry.exhausted id=\(id, privacy: .public) target=\(lw)x\(lh)@2x")
                self.hidpiRetry?.cancel()
                self.hidpiRetry = nil
                return
            }
            if attempts % 2 == 0, let ref = self.ref {
                _ = self.reapply(ref, cfg, capacity: self.refCapacity ?? (pw, ph))
            }
        }
        timer.resume()
        hidpiRetry = timer
    }

    /// Bring back any other displays we disabled, once. Idempotent.
    private func restoreDisplaysIfNeeded() {
        if headlessActive {
            restoreDisplayPolicy()
            vsc_restore_displays()
            headlessActive = false
        }
    }

    /// Live change primitive.
    /// 1. If the target 2x size is already in the descriptor's mode family, only
    ///    select it — no re-apply, no destroy, stable UUID, mirror untouched.
    /// 2. Otherwise fall back to a safe rebuild guarded by another online
    ///    (non-virtual) display, so remote capture is never lost; if the rebuild
    ///    fails, the old configuration is rebuilt.
    @discardableResult
    public func reconfigure(_ cfg: VirtualDisplayConfig) -> Bool {
        if ref != nil {
            if let cap = refCapacity,
               DisplayRecovery.canApplyInPlace(physicalWidth: cfg.physicalWidth,
                                               physicalHeight: cfg.physicalHeight,
                                               capacity: (width: cap.0, height: cap.1)),
               modeFamily.contains(where: { $0 == (cfg.physicalWidth, cfg.physicalHeight) }),
               selectExisting(cfg) {
                return true
            }
            return safeRebuild(cfg)
        }
        return create(cfg)
    }

    /// Pure mode selection inside the already-registered family. Never calls
    /// applySettings, never destroys, never touches the mirror.
    private func selectExisting(_ cfg: VirtualDisplayConfig) -> Bool {
        let started = CFAbsoluteTimeGetCurrent()
        let id = displayID
        let previousWasHeadless = headlessActive
        let ok = vsc_apply_hidpi_mode(id, cfg.physicalWidth, cfg.physicalHeight,
                                      cfg.logicalWidth, cfg.logicalHeight)
        let v = validate(id, cfg)
        displayLog.info("mode.select id=\(id, privacy: .public) target=\(cfg.logicalWidth)x\(cfg.logicalHeight) ok=\(ok, privacy: .public) valid=\(v.valid, privacy: .public) \(v.summary, privacy: .public)")
        guard ok, v.valid else { return false }

        config = cfg
        headlessActive = cfg.headless
        if cfg.headless && !previousWasHeadless {
            applyDisplayPolicy(cfg)
        } else if !cfg.headless && previousWasHeadless {
            restoreDisplayPolicy()
            vsc_restore_displays()
            _ = vsc_set_main_display(id)
        }
        startHiDPIRetryIfNeeded(cfg)
        onEffectiveConfigChanged?(cfg)
        let ms = String(format: "%.1f", (CFAbsoluteTimeGetCurrent() - started) * 1000)
        displayLog.info("mode.select.done id=\(id, privacy: .public) logical=\(cfg.logicalWidth)x\(cfg.logicalHeight) hidpi=\(cfg.hidpi, privacy: .public) ms=\(ms, privacy: .public)")
        return true
    }

    /// Rebuild the descriptor for a size that is not in the current family or
    /// exceeds its envelope. Requires another online non-virtual display (the
    /// dummy plug) so remote always has a capture target. On failure the old
    /// configuration is rebuilt; this returns false so the caller reports it.
    private func safeRebuild(_ cfg: VirtualDisplayConfig) -> Bool {
        guard let oldCfg = config, ref != nil else { return create(cfg) }
        let others = onlineNonVirtualDisplays(excluding: displayID)
        guard !others.isEmpty else {
            displayLog.error("reconfigure.rebuild.refused target=\(cfg.logicalWidth)x\(cfg.logicalHeight) reason=no_other_display_keep_current")
            return false
        }
        let started = CFAbsoluteTimeGetCurrent()
        displayLog.info("reconfigure.rebuild.begin target=\(cfg.logicalWidth)x\(cfg.logicalHeight) physical=\(cfg.physicalWidth)x\(cfg.physicalHeight, privacy: .public) others=\(others, privacy: .public)")
        destroyVirtual()
        if create(cfg, allowStartupFallback: false) {
            // A descriptor that is online but not main / not mirrored is a
            // degraded state (the remote would capture the dummy instead).
            // Treat it as failure and restore the old configuration.
            let mainOK = CGMainDisplayID() == displayID
            let mirrorOK = !cfg.headless || others.isEmpty || !policyMirroredIDs.isEmpty
            if !mainOK || !mirrorOK {
                displayLog.error("reconfigure.rebuild.degraded target=\(cfg.logicalWidth)x\(cfg.logicalHeight) mainOK=\(mainOK, privacy: .public) mirrorOK=\(mirrorOK, privacy: .public) action=restore")
                destroyVirtual()
                if create(oldCfg, allowStartupFallback: false) {
                    displayLog.error("reconfigure.rebuild.restored logical=\(oldCfg.logicalWidth)x\(oldCfg.logicalHeight) reason=degraded")
                }
                return false
            }
            let ms = String(format: "%.1f", (CFAbsoluteTimeGetCurrent() - started) * 1000)
            displayLog.info("reconfigure.rebuild.done target=\(cfg.logicalWidth)x\(cfg.logicalHeight) ms=\(ms, privacy: .public)")
            return true
        }
        displayLog.error("reconfigure.rebuild.fail target=\(cfg.logicalWidth)x\(cfg.logicalHeight) restoring=\(oldCfg.logicalWidth)x\(oldCfg.logicalHeight)")
        if create(oldCfg, allowStartupFallback: false) {
            displayLog.error("reconfigure.rebuild.restored logical=\(oldCfg.logicalWidth)x\(oldCfg.logicalHeight) hidpi=\(oldCfg.hidpi, privacy: .public)")
            return false
        }
        displayLog.error("reconfigure.rebuild.no_display old=\(oldCfg.logicalWidth)x\(oldCfg.logicalHeight) others=\(others, privacy: .public)")
        return false
    }

    deinit {
        restoreDisplaysIfNeeded()
        destroyVirtual()
    }
}
