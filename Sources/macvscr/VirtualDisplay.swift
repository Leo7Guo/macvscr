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
    public private(set) var displayID: CGDirectDisplayID = 0
    public private(set) var config: VirtualDisplayConfig?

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

    /// User-authored display classification (mirror / real / disabled), loaded
    /// fresh on every apply so menu edits take effect without a restart.
    public var displayPolicy: DisplayPolicy = DisplayPolicyStore.load()

    /// Fired whenever the display actually scanning out changes (fallback to
    /// 1x at create time, or a later successful upgrade to HiDPI). The tray
    /// persists this value so a restart reuses the resolution that really
    /// worked instead of chasing a 2x mode that never registers.
    public var onEffectiveConfigChanged: ((VirtualDisplayConfig) -> Void)?

    /// A created display whose promotion failed. Kept alive so the user can
    /// still switch to it manually instead of losing the only replacement.
    private var unclaimedRef: VSCDisplayRef?

    /// Retries the HiDPI mode selection while WindowServer registers it.
    private var hidpiRetry: DispatchSourceTimer?

    /// Background attempts to upgrade a 1x fallback back to the requested HiDPI
    /// config once the window server is willing to register the mode.
    private var upgradeTimer: DispatchSourceTimer?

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
        displayLog.info("policy.plan virtual=\(self.displayID, privacy: .public) mirror=\(plan.mirrorIDs, privacy: .public) real=\(plan.realIDs, privacy: .public) disable=\(plan.disableIDs, privacy: .public) main=\(plan.mainID, privacy: .public)")

        // Un-mirror anything that used to be a mirror but is now a real display,
        // so it does not stay frozen on a copy of the virtual screen.
        for id in policyMirroredIDs where !plan.mirrorIDs.contains(id) {
            _ = vsc_set_display_mirror(id, 0)
        }
        var newMirrors: [CGDirectDisplayID] = []
        for id in plan.mirrorIDs {
            if vsc_set_display_mirror(id, displayID) { newMirrors.append(id) }
        }
        policyMirroredIDs = newMirrors

        // If any mirror target failed, retry shortly — the dummy plug may still
        // have been coming online when we first tried.
        if newMirrors.count < plan.mirrorIDs.count {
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
        _ = vsc_set_main_display(plan.mainID)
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
            if attempt >= 4 {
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
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + 4, repeating: 4)
        timer.setEventHandler { [weak self] in
            guard let self, let cfg = self.config, cfg.headless, self.displayID != 0 else {
                self?.policyWatchdog?.cancel()
                self?.policyWatchdog = nil
                return
            }
            // Recompute from the policy rather than from `policyMirroredIDs`:
            // if the FIRST mirror attempt failed that array is empty, and a
            // bookkeeping-only check would never repair anything.
            let n = vsc_list_displays(nil, 0)
            var drifted = false
            if n > 0 {
                var raw = [VSCDisplayInfo](repeating: VSCDisplayInfo(), count: Int(n))
                let written = vsc_list_displays(&raw, Int32(n))
                for info in raw.prefix(Int(written)) where !info.isVirtual && info.id != 0 {
                    let fp = DisplayFingerprint(vendor: info.vendor,
                                                model: info.model,
                                                serial: info.serial)
                    guard self.displayPolicy.role(for: fp) == .mirror else { continue }
                    if CGDisplayIsInMirrorSet(info.id) == 0
                        || CGDisplayMirrorsDisplay(info.id) != self.displayID {
                        drifted = true
                        break
                    }
                }
            }
            if drifted {
                // Drop stale IDs so retryMirrorTargets re-applies all mirrors.
                self.policyMirroredIDs.removeAll()
                self.retryMirrorTargets()
                vdiag("policy.watchdog repair mirror main=\(CGMainDisplayID())")
            }
            let expected = self.expectedMainDisplayID()
            if expected != 0 && CGMainDisplayID() != expected {
                _ = vsc_set_main_display(expected)
                vdiag("policy.watchdog repair main=\(CGMainDisplayID()) expected=\(expected)")
            }
        }
        timer.resume()
        policyWatchdog = timer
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
        vdiag("create.begin old=\(previousID) new=\(cfg.logicalWidth)x\(cfg.logicalHeight) px=\(cfg.physicalWidth)x\(cfg.physicalHeight) hidpi=\(cfg.hidpi) headless=\(cfg.headless)")

        // 0. Reuse a display left behind by a previous process when it already
        //    covers the requested config; otherwise record the occupied slot.
        if oldRef == nil, previousID == 0, let adopted = adoptOrphan(for: cfg) {
            return adopted
        }

        // Keep the target's physical ceiling even for the 1x fallback, so every
        // retry re-applies settings on ONE object instead of recreating it
        // (each recreation reconfigures WindowServer and blinks a real monitor).
        let capacity: (UInt32, UInt32) = (cfg.physicalWidth, cfg.physicalHeight)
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
                                  previousWasHeadless: previousWasHeadless, fallback: false,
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

        // 2. HiDPI never registered: fall back to a capturable 1x screen. The
        //    same object is re-used (its ceiling is still the target physical
        //    size), so this path adds no display reconfiguration. The object is
        //    destroyed at most once, and only if every fallback also fails.
        for fb in [DisplayRecovery.fallback(of: cfg)] + DisplayRecovery.safeFallbacks(after: cfg) {
            guard ensureObject(fb, label: "fallback=1x size=\(fb.logicalWidth)x\(fb.logicalHeight)") else { continue }
            let v = validate(pendingID, fb, physical: (fb.logicalWidth, fb.logicalHeight))
            guard v.valid else {
                displayLog.error("create.fallback.invalid size=\(fb.logicalWidth)x\(fb.logicalHeight) reason=\(v.summary, privacy: .public)")
                continue
            }
            displayLog.error("create.fallback.start size=\(fb.logicalWidth)x\(fb.logicalHeight) after=\(lastReason, privacy: .public)")
            vdiag("create.fallback id=\(pendingID) size=\(fb.logicalWidth)x\(fb.logicalHeight) reason=\(lastReason)")
            let ok = commit(pending!, pendingID, cfg: fb, oldRef: oldRef, previousID: previousID,
                            previousWasHeadless: previousWasHeadless, fallback: true,
                            started: started, session: session)
            guard ok else { return false }
            startUpgradeTimer(to: cfg, capacity: capacity)
            return true
        }

        if session.destroyOnce(), let r = pending {
            displayLog.info("create.destroy id=\(pendingID, privacy: .public) uuid=\(self.displayUUID(pendingID), privacy: .public)")
            vsc_destroy(r)
        }
        displayLog.error("create.fail reason=\(lastReason, privacy: .public) keptOld=\(oldRef != nil, privacy: .public) \(session.summary, privacy: .public)")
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
            guard let r = vsc_create(&c, &id, &applied), id != kCGNullDirectDisplay else { return nil }
            return (r, id, applied)
        }
    }

    private func reapply(_ ref: VSCDisplayRef, _ cfg: VirtualDisplayConfig,
                         capacity: (UInt32, UInt32)) -> Bool {
        withConfig(cfg, capacity: capacity) { c in
            vsc_reapply_settings(ref, &c)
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
        if exact.valid {
            displayLog.info("create.adopt id=\(id, privacy: .public) modes=\(exact.modeCount, privacy: .public) target=2x")
            adopt(id, cfg: cfg)
            return true
        }
        // Never adopt a leftover display at 1x when the requested HiDPI mode is
        // missing. An adopted display has no local CGVirtualDisplay ref, so we
        // cannot re-apply settings to register the 2x mode family — we would be
        // stuck at 1x forever (and the watchdog can only re-select a mode that
        // is not there). Return nil so create() builds a fresh display we own,
        // with the right mode family. Leave the leftover online; the headless
        // promote step will take main and disable it.
        if cfg.hidpi {
            displayLog.error("create.slot_occupied id=\(id, privacy: .public) reason=\(exact.summary, privacy: .public) action=rebuild (no 2x mode family on leftover)")
            // Mark the leftover retired so create() builds a fresh descriptor
            // (a reused object cannot re-register the HiDPI mode family), but
            // DO NOT disable it here: at this point it may be the only online
            // screen, and disabling the last display kills WindowServer's
            // hiservices XPC service (zero-display state). The headless
            // promote step in commit() disables it only AFTER the replacement
            // is online, which is safe. vsc_remember_disabled skips retired
            // IDs, so teardown never resurrects it.
            vsc_mark_retired(id)
            displayLog.info("create.retire_leftover id=\(id, privacy: .public) marked=1 deferredDisable=1")
            vdiag("adoptOrphan retire id=\(id) marked -> fresh create (disable deferred to commit)")
            return nil
        }
        let fallbackCfg = DisplayRecovery.fallback(of: cfg)
        let oneX = validate(id, fallbackCfg)
        if oneX.valid {
            displayLog.error("create.adopt id=\(id, privacy: .public) modes=\(oneX.modeCount, privacy: .public) fallback=1x upgrade=blocked reason=\(exact.summary, privacy: .public)")
            adopt(id, cfg: fallbackCfg)
            onEffectiveConfigChanged?(fallbackCfg)
            return true
        }
        displayLog.error("create.slot_occupied id=\(id, privacy: .public) reason=\(exact.summary, privacy: .public) action=rebuild")
        return nil
    }

    private func adopt(_ id: CGDirectDisplayID, cfg: VirtualDisplayConfig) {
        ref = nil
        displayID = id
        config = cfg
        // We now own `id`; every OTHER virtual screen is an orphan from an
        // earlier process and must not stay online alongside it.
        retireOrphanVirtualDisplays(keeping: id)
        if cfg.headless {
            applyDisplayPolicy(cfg)
            displayLog.info("create.adopt.headless id=\(id, privacy: .public) disabled=\(self.policyDisabledIDs.count, privacy: .public)")
            // The promote + policy transaction above can drop the HiDPI mode
            // family. An adopted display has no local ref to re-apply settings,
            // so re-select and let the retry timer keep trying in case modes
            // register slightly later.
            _ = reassertHiDPI(nil, id, cfg, context: "adopt.headless")
        }
        headlessActive = cfg.headless
        // A reused display may be scanning out the 1x mode. Keep retrying the
        // 2x switch until it succeeds (or we run out of attempts).
        startHiDPIRetryIfNeeded(cfg)
    }

    private func commit(_ newRef: VSCDisplayRef, _ newID: CGDirectDisplayID,
                        cfg: VirtualDisplayConfig, oldRef: VSCDisplayRef?,
                        previousID: CGDirectDisplayID, previousWasHeadless: Bool,
                        fallback: Bool, started: CFAbsoluteTime,
                        session: CreateSession) -> Bool {
        // Publish the new display as current BEFORE any policy work: the retry
        // timer, watchdog and mirror helpers all guard on `config?.headless`
        // and `displayID`, so leaving them stale makes every repair a no-op.
        ref = newRef
        displayID = newID
        config = cfg

        // Bring up the new display before the old handle is released. Do NOT
        // force-promote to main here: the policy decides whether a real display
        // or the virtual one owns the menu bar, and promoting then immediately
        // handing main back is exactly the blink the user wants to avoid.
        if cfg.headless {
            // displayID must be current before applyDisplayPolicy so the plan
            // can exclude our own screen from mirror/disable targets.
            displayID = newID
            // Establish HiDPI BEFORE the policy transaction. Both reassert and
            // the policy commit a global CGConfigureDisplay transaction; doing
            // the mode switch last tears down the mirror set that applyDisplay-
            // Policy just created and can push the display back to 1x.
            if !fallback {
                _ = reassertHiDPI(newRef, newID, cfg, context: "commit.headless.enter")
            }
            applyDisplayPolicy(cfg)
            displayLog.info("create.headless new=\(newID, privacy: .public) disabled=\(self.policyDisabledIDs.count, privacy: .public) mirrored=\(self.policyMirroredIDs.count, privacy: .public) intent=\(cfg.headless, privacy: .public)")
            vdiag("commit.headless new=\(newID) disabled=\(self.policyDisabledIDs.count) mirrored=\(self.policyMirroredIDs.count) fallback=\(fallback) main=\(CGMainDisplayID())")
        } else if previousWasHeadless {
            // Leaving headless: un-mirror and re-enable exactly what we touched
            // (no blanket restore), then give the new display the menu bar.
            restoreDisplayPolicy()
            vsc_restore_displays()
            _ = vsc_set_main_display(newID)
            displayLog.info("create.restore new=\(newID, privacy: .public)")
            if !fallback {
                _ = reassertHiDPI(newRef, newID, cfg, context: "commit.headless.exit")
            }
        }

        // Report the config that is REALLY scanning out (fallback 1x may differ
        // from the requested 2x), so the tray persists what worked.
        if fallback { onEffectiveConfigChanged?(cfg) }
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
        if fallback {
            displayLog.error("create.fallback new=\(newID, privacy: .public) fallback=1x logical=\(cfg.logicalWidth)x\(cfg.logicalHeight) uuid=\(self.displayUUID(newID), privacy: .public)")
        } else {
            startHiDPIRetryIfNeeded(cfg)
        }
        let ms = String(format: "%.1f", (CFAbsoluteTimeGetCurrent() - started) * 1000)
        // WindowServer reconfiguration proxy: our own destroys for this create.
        let destroys = session.destroys + (oldRef != nil ? 1 : 0)
        displayLog.info("create.done new=\(newID, privacy: .public) uuid=\(self.displayUUID(newID), privacy: .public) fallback=\(fallback, privacy: .public) ms=\(ms, privacy: .public) \(session.summary, privacy: .public) destroysTotal=\(destroys, privacy: .public)")
        return true
    }

    /// Keeps trying to upgrade a 1x fallback to the requested HiDPI config by
    /// re-applying settings on the SAME object (no new display, no destroy).
    private func startUpgradeTimer(to cfg: VirtualDisplayConfig, capacity: (UInt32, UInt32)) {
        upgradeTimer?.cancel()
        var attempts = 0
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + 20, repeating: 30)
        timer.setEventHandler { [weak self] in
            guard let self, let r = self.ref, self.config?.hidpi == false else {
                self?.upgradeTimer?.cancel()
                self?.upgradeTimer = nil
                return
            }
            attempts += 1
            if attempts > 6 {
                self.upgradeTimer?.cancel()
                self.upgradeTimer = nil
                return
            }
            let applied = self.reapply(r, cfg, capacity: capacity)
            let id = vsc_display_id(r)
            let v = self.validate(id, cfg)
            vdiag("upgrade.tick attempt=\(attempts) id=\(id) applied=\(applied) valid=\(v.valid) \(v.summary)")
            if v.valid {
                _ = vsc_set_main_display(id)
                let disabled = vsc_disable_other_displays(id)
                self.displayID = id
                self.config = cfg
                self.headlessActive = cfg.headless
                displayLog.info("upgrade.ok new=\(id, privacy: .public) attempt=\(attempts, privacy: .public) applied=\(applied, privacy: .public) disabled=\(disabled, privacy: .public) uuid=\(self.displayUUID(id), privacy: .public)")
                if cfg.headless { self.applyDisplayPolicy(cfg) }
                self.onEffectiveConfigChanged?(cfg)
                self.upgradeTimer?.cancel()
                self.upgradeTimer = nil
            } else {
                displayLog.error("upgrade.retry attempt=\(attempts, privacy: .public) applied=\(applied, privacy: .public) reason=\(v.summary, privacy: .public)")
            }
        }
        timer.resume()
        upgradeTimer = timer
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
        upgradeTimer?.cancel()
        upgradeTimer = nil
        policyRetry?.cancel()
        policyRetry = nil
        policyWatchdog?.cancel()
        policyWatchdog = nil
        if let r = ref {
            displayLog.info("destroy.virtual id=\(self.displayID, privacy: .public)")
            vsc_destroy(r)
        }
        ref = nil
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
                    _ = self.reapply(ref, cfg, capacity: (pw, ph))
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
                _ = self.reapply(ref, cfg, capacity: (pw, ph))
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

    /// Live change primitive: destroy + recreate at a new config.
    @discardableResult
    public func reconfigure(_ cfg: VirtualDisplayConfig) -> Bool { create(cfg) }

    deinit {
        restoreDisplaysIfNeeded()
        destroyVirtual()
    }
}
