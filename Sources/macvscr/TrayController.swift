import macvscrCore
import AppKit
import CoreGraphics
import VSCBridge
#if arch(arm64)
import Darwin
#endif

/// Owns the status item, the live virtual display, and the editable
/// width + aspect + hidpi state (all in LOGICAL pixels). The whole NSMenu is
/// rebuilt on every change so the headline and checkmarks always reflect reality.
///
/// Linking model: by default the aspect ratio is locked, so changing one
/// dimension derives the other. The Custom dialogs can unlock it:
///   - Width / Height Custom : a "Lock aspect ratio" checkbox.
///   - Aspect Custom         : a "Keep width | Keep height" switch.
/// Quick-pick submenus (Width / Height) are always aspect-locked and list the
/// SAME sizes; they differ only in which dimension is bolded.
final class TrayController: NSObject, NSMenuDelegate {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let display = VirtualDisplay()
    /// Controls the Mac's built-in panel (disconnect / reconnect) without
    /// going through the virtual-display policy layer.
    private let builtInDisplay = BuiltInDisplayController()

    /// Set when a DPI / configuration change needs a fresh menu. We close the
    /// open menu and rebuild in menuDidClose, so stale items never stay on
    /// screen and the next open always shows the committed state.
    private var menuNeedsRebuild = false

    /// User-defined presets (~/.macvscr/presets.json). Single source of truth
    /// shared with the management window.
    private let library = PresetLibrary()
    private var manager: PresetManagerWindowController?

    /// Shared state behind the Configuration checkbox menu. Keeps the checkbox
    /// values and the menu-bar checkmarks in lockstep.
    private let settings = SettingsModel()

    /// Display-driven automation switches (persisted in display-automation.json).
    private var automation = DisplayAutomationStore.load()
    /// Coalesces display-reconfiguration events; WindowServer needs a moment to
    /// settle before the display list can be trusted.
    private var automationCheck: DispatchWorkItem?
    /// True between register and remove, so the terminate path cannot remove
    /// the callback twice (quit() calls shutdown(), then willTerminate does).
    private var automationObserving = false

    /// CGDisplay callbacks carry an opaque refcon. Keep the closure in one
    /// static place so registration and removal use the exact same pointer.
    private static let reconfigCallback: CGDisplayReconfigurationCallBack = { _, _, refcon in
        guard let refcon else { return }
        Unmanaged<TrayController>.fromOpaque(refcon).takeUnretainedValue()
            .scheduleAutomationCheck()
    }

    /// Coalesces rapid preset picks so only the last requested mode is applied.
    private var pendingPresetSwitch: DispatchWorkItem?

    /// Written before the first display transaction and removed once startup
    /// has been stable for a few seconds. Its presence at launch means the
    /// previous run died mid-startup, so we must not hammer WindowServer again.
    private static var startupMarkerURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".macvscr/startup.inflight")
    }

    private var logicalWidth: UInt32 = 3440
    private var aspect: Geometry.Aspect = .standard(.w21x9)
    private var hidpi = true
    /// DPI scaling % (only meaningful when `hidpi`); `nil` = 200% (default).
    private var dpiPercent: Int? = nil
    /// Headless: virtual display becomes main; all other displays are disabled.
    private var headless = false
    /// Refresh rate in Hz. Lower values ease capture/encode load over remote
    /// desktop software (ToDesk/VNC), which struggles with a 60Hz HiDPI dummy.
    private var refreshRate: Double = 60

    /// Last successfully applied (committed) snapshot (drives the checkmarks).
    private var applied: VirtualDisplayConfig?

    /// Global preview state (10s auto-revert). Shared with the management window.
    let preview = PreviewState.shared

    private var logicalHeight: UInt32 { Geometry.height(forWidth: logicalWidth, aspect: aspect) }
    private var scale: Double { hidpi ? Double(dpiPercent ?? 200) / 100 : 1 }
    private var physicalWidth: UInt32 { Geometry.physicalFrom(logical: logicalWidth, scale: scale) }
    private var physicalHeight: UInt32 { Geometry.physicalFrom(logical: logicalHeight, scale: scale) }
    private var densitySuffix: String { hidpi ? Geometry.densitySuffix(scale: scale) : "" }

    // MARK: Lifecycle

    func start(initial: VirtualDisplayConfig) {
        statusItem.button?.image = NSImage(systemSymbolName: "display", accessibilityDescription: "macvscr")
        statusItem.button?.image?.isTemplate = true

        logicalWidth = initial.logicalWidth
        aspect = Geometry.aspectFromExact(width: initial.logicalWidth, height: initial.logicalHeight)
        hidpi = initial.hidpi
        dpiPercent = initial.dpiPercent
        headless = initial.headless
        refreshRate = initial.refreshRate

        // Crash-loop guard: a marker from the previous run means it died before
        // startup finished. Attach to whatever is on screen instead of
        // creating/reconfiguring immediately (that loop is what saturates the
        // CPU and makes WindowServer assert).
        if FileManager.default.fileExists(atPath: Self.startupMarkerURL.path) {
            display.enterCrashRecovery()
        }
        try? FileManager.default.createDirectory(
            at: Self.startupMarkerURL.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        try? Data().write(to: Self.startupMarkerURL)

        // Persist what actually scans out. A HiDPI request that falls back to
        // 1x is reported by VirtualDisplay; writing ONLY that value (never the
        // requested 2x) stops the next launch from chasing an unregistrable
        // mode and blinking the display again.
        display.onEffectiveConfigChanged = { [weak self] effective in
            guard let self else { return }
            // A preset preview must never overwrite the committed config.
            guard self.preview.active == nil else { return }
            self.applied = effective
            self.hidpi = effective.hidpi
            self.dpiPercent = effective.dpiPercent
            self.logicalWidth = effective.logicalWidth
            self.aspect = Geometry.aspectFromExact(width: effective.logicalWidth,
                                              height: effective.logicalHeight)
            self.persist(effective)
            self.rebuildMenu()
            self.syncSettings()
        }
        display.onRepairFailure = { [weak self] body in
            self?.notify(title: L10n.s("Display repair stopped"), body: body)
        }
        if display.create(initial) {
            let effective = display.config ?? initial
            applied = effective
            // Always persist the geometry that actually went live, including
            // a rebuild/rollback outcome, so the next boot restores it.
            persist(effective)
            displayLog.info("startup.persist source=\(effective == initial ? "requested" : "effective", privacy: .public) target=\(effective.logicalWidth, privacy: .public)x\(effective.logicalHeight, privacy: .public) hidpi=\(effective.hidpi, privacy: .public)")
            if effective != initial, effective.hidpi != initial.hidpi {
                DispatchQueue.main.async { [weak self] in
                    self?.presentStartupFallback(requested: initial, effective: effective)
                }
            }
        } else {
            // Persisted config could not go live. Only then fall back to the
            // built-in 1280x800 MBP geometry, and say so — never silently.
            let fallback = VirtualDisplayConfig(logicalWidth: 1280, logicalHeight: 800,
                                               hidpi: true, name: "Virtual Display",
                                               headless: initial.headless)
            if initial != fallback, display.create(fallback) {
                let effective = display.config ?? fallback
                applied = effective
                persist(effective)
                displayLog.error("startup.fallback source=default target=\(effective.logicalWidth, privacy: .public)x\(effective.logicalHeight, privacy: .public) after=\(initial.logicalWidth, privacy: .public)x\(initial.logicalHeight, privacy: .public)")
                DispatchQueue.main.async { [weak self] in
                    self?.presentStartupFallback(requested: initial, effective: effective)
                }
            } else {
                DispatchQueue.main.async { [weak self] in
                    self?.presentStartupNoDisplay(initial)
                }
            }
        }
        rebuildMenu()

        // Watch display reconfiguration for the "real monitor plugged in"
        // case. Registration happens after startup so our own virtual display
        // appearing does not count as a physical one.
        CGDisplayRegisterReconfigurationCallback(
            Self.reconfigCallback, Unmanaged.passUnretained(self).toOpaque())
        automationObserving = true
        scheduleAutomationCheck(delay: 2)

        // Wire the shared settings model. The Configuration checkbox menu calls
        // these closures; a change immediately flows back to the menu-bar
        // checkmarks via syncSettings(). Each returns the resulting state so a
        // failed toggle visually rolls back in the checkbox itself.
        settings.setHiDPI = { [weak self] value in
            guard let self, self.hidpi != value else { return }
            self.hidpi = value
            // Apply first, then dismiss the menu. Rebuilding while it is open
            // swaps the instance and leaves stale items drawn on screen, so
            // the rebuild is deferred to menuDidClose.
            self.apply(rebuildMenu: false)
            self.closeMenuAfterChange()
        }
        settings.setHeadless = { [weak self] value in
            guard let self, VirtualDisplay.headlessSupported, self.headless != value else { return }
            self.headless = value
            self.apply(rebuildMenu: false)
            self.closeMenuAfterChange()
        }
        settings.setLaunchAtLogin = { [weak self] value in
            guard let self else { return false }
            let ok = LaunchAtLogin.setEnabled(value)
            if !ok {
                let msg = value
                    ? L10n.s("Could not enable Launch at Login. Check permissions for ~/Library/LaunchAgents and ~/.macvscr.")
                    : L10n.s("Could not disable Launch at Login. Check permissions for ~/Library/LaunchAgents.")
                let alert = NSAlert()
                alert.messageText = msg
                alert.alertStyle = .warning
                alert.runModal()
            }
            self.syncSettings()
            return ok
        }
        settings.setQuitWhenRealConnected = { [weak self] value in
            guard let self else { return false }
            var next = self.automation
            next.quitWhenRealConnected = value
            let ok = DisplayAutomationStore.save(next)
            if ok {
                self.automation = next
                if value { self.scheduleAutomationCheck(delay: 0.5) }
            }
            return ok
        }
        settings.setStartWhenNoRealDisplay = { [weak self] value in
            guard let self else { return false }
            var next = self.automation
            next.startWhenNoRealDisplay = value
            let saved = DisplayAutomationStore.save(next)
            guard saved else { return false }
            if value {
                guard let program = self.stableWatchProgram() else { return false }
                guard DisplayWatchAgent.setEnabled(true, program: program) else { return false }
            } else {
                // Removing the job is best-effort; a stale job would keep
                // restarting macvscr, so only report success after bootout.
                // Disabling does not need to refresh the stable binary.
                guard DisplayWatchAgent.setEnabled(
                    false, program: LaunchAtLogin.stableBinaryURL().path) else { return false }
            }
            self.automation = next
            return true
        }
        syncSettings()

        // If the setting file was edited by hand (or an older build left it
        // on), reconcile the watch job at startup instead of silently doing
        // nothing until the user toggles the checkbox.
        if automation.startWhenNoRealDisplay, !DisplayWatchAgent.isEnabled(),
           let program = stableWatchProgram() {
            if DisplayWatchAgent.setEnabled(true, program: program) {
                displayLog.info("auto.watch.installed reason=setting_without_agent")
            } else {
                displayLog.error("auto.watch.install.failed reason=startup_reconcile")
            }
        }

        // Keep the tray in sync with user-managed presets, and expose the live
        // config + apply path to the management window.
        NotificationCenter.default.addObserver(self, selector: #selector(presetsChanged),
                                               name: PresetLibrary.didChangeNotification, object: nil)
        manager = PresetManagerWindowController(
            library: library,
            preview: preview,
            liveConfig: { [weak self] in
                self?.currentLiveConfig() ?? (width: 3440, height: 1440, hidpi: true, dpiPercent: nil)
            },
            apply: { [weak self] preset in self?.startPreview(preset) },
            save: { [weak self] preset in self?.library.update(preset) },
            confirm: { [weak self] preset in
                guard let self else { return }
                self.library.update(preset)
                self.commitPreview(preset)
            },
            revert: { [weak self] in self?.revertPreview() })

        // Startup survived the risky window: clear the crash marker. If we are
        // attached to a leftover (no owned ref) that is still a valid screen,
        // so this counts as a stable start too.
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
            guard let self, self.display.displayID != 0 else { return }
            try? FileManager.default.removeItem(at: Self.startupMarkerURL)
        }
    }

    @objc private func presetsChanged() { rebuildMenu() }

    /// Push the tray's real state into the shared model so an open
    /// configuration window always reflects reality.
    private func syncSettings() {
        settings.refresh(hidpi: hidpi, headless: headless,
                         launchAtLogin: LaunchAtLogin.isEnabled(),
                         headlessSupported: VirtualDisplay.headlessSupported,
                         quitWhenRealConnected: automation.quitWhenRealConnected,
                         startWhenNoRealDisplay: automation.startWhenNoRealDisplay)
    }

    /// Stable binary for the watch LaunchAgent. Also refreshes the copy in
    /// ~/.macvscr so a newly built app does not leave the job on old code.
    private func stableWatchProgram() -> String? {
        LaunchAtLogin.ensureStableApp()
    }

    // MARK: Display-driven automation

    /// Called from CGDisplayReconfigurationCallback and once at startup.
    /// Coalesced because a single plug/unplug generates several notifications
    /// and WindowServer's display list settles over the next second or so.
    private func scheduleAutomationCheck(delay: TimeInterval = 1.5) {
        automationCheck?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.automationCheck = nil
            self.automation = DisplayAutomationStore.load()
            guard self.automation.quitWhenRealConnected else { return }
            guard let hasReal = DisplayPresenceBridge.hasRealDisplay(), hasReal else {
                displayLog.info("auto.quit.skip reason=no_real_display_or_unknown")
                return
            }
            displayLog.info("auto.quit reason=real_display_connected action=terminate")
            self.shutdown()
            NSApp.terminate(nil)
        }
        automationCheck = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    // MARK: Menu

    /// Dismiss the open menu after a DPI / configuration change. The deferred
    /// rebuild runs from menuDidClose, never while the menu is still on screen.
    private func closeMenuAfterChange() {
        menuNeedsRebuild = true
        // Checkbox clicks live inside the Config submenu (and DPI picks inside
        // the DPI submenu). Cancelling only the root menu leaves the open
        // submenu drawn as a stale leftover, so cancel submenus first.
        for item in statusItem.menu?.items ?? [] {
            item.submenu?.cancelTracking()
        }
        statusItem.menu?.cancelTracking()
    }

    /// Rebuild once the menu closes after an in-place change. Called as
    /// NSMenuDelegate so we never replace the menu while it is on screen.
    func menuDidClose(_ menu: NSMenu) {
        guard menuNeedsRebuild else { return }
        menuNeedsRebuild = false
        rebuildMenu()
    }

    private func rebuildMenu() {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self

        let head = menu.addItem(
            withTitle: String(
                format: L10n.s("Active: %@×%@%@"),
                "\(logicalWidth)", "\(logicalHeight)",
                (hidpi ? " " + densitySuffix : "")
                    + (headless ? "  · " + L10n.s("Headless") : "")),
            action: nil, keyEquivalent: "")
        head.isEnabled = false

        let phys = menu.addItem(
            withTitle: physicalHeadline(),
            action: nil, keyEquivalent: "")
        phys.isEnabled = false

        menu.addItem(.separator())

        // NSMenu renders its own submenu disclosure arrow, so no "▸" in titles.
        let presets = menu.addItem(withTitle: L10n.s("Resolution"), action: nil, keyEquivalent: "")
        presets.submenu = presetsSubmenu()

        let widths = menu.addItem(withTitle: L10n.s("Width"), action: nil, keyEquivalent: "")
        widths.submenu = widthSubmenu()

        let heights = menu.addItem(withTitle: L10n.s("Height"), action: nil, keyEquivalent: "")
        heights.submenu = heightSubmenu()

        let ratios = menu.addItem(withTitle: L10n.s("Aspect"), action: nil, keyEquivalent: "")
        ratios.submenu = ratioSubmenu()

        // DPI scaling submenu — only meaningful when HiDPI (Retina) is on.
        if hidpi {
            let dpi = menu.addItem(withTitle: L10n.s("DPI"), action: nil, keyEquivalent: "")
            dpi.submenu = dpiSubmenu()
        }

        // Config: one submenu holding the three switches as live checkboxes in
        // a custom view. Clicks hit NSButtons, not menu items, so the menu stays
        // open for repeated tick/untick (see SettingsMenuView).
        let config = menu.addItem(withTitle: L10n.s("Config"), action: nil, keyEquivalent: "")
        config.submenu = configurationSubmenu()

        menu.addItem(.separator())

        // Built-in display control (upstream v0.6.0): a disabled "Not Detected"
        // row on Macs with no internal panel; a disconnected panel stays
        // actionable so it can be reconnected.
        let builtInStatus = try? builtInDisplay.status()
        let builtInTitle = (builtInStatus?.displayID != nil)
            ? L10n.s("Built-in Display")
            : L10n.s("Built-in Display (Not Detected)")
        let builtInItem = menu.addItem(
            withTitle: builtInTitle,
            action: #selector(toggleBuiltInDisplay),
            keyEquivalent: "")
        builtInItem.target = self
        builtInItem.isEnabled = builtInStatus.map {
            $0.displayID != nil && (!$0.isConnected || $0.canDisconnect)
        } ?? false
        builtInItem.state = (builtInStatus?.isConnected ?? false) ? .on : .off
        if builtInStatus?.isConnected == true && builtInStatus?.canDisconnect == false {
            builtInItem.toolTip = L10n.s("Start macvscr's virtual display or connect another active display on this Mac before disconnecting the built-in display.")
        }

        menu.addItem(.separator())
        let quit = menu.addItem(withTitle: L10n.s("Quit"), action: #selector(quit), keyEquivalent: "q")
        quit.target = self

        statusItem.menu = menu
    }

    /// Submenu hosting the three checkboxes. The view's handlers forward to the
    /// shared SettingsModel and return the resulting state for visual rollback.
    private func configurationSubmenu() -> NSMenu {
        let m = NSMenu(); m.autoenablesItems = false
        let view = SettingsMenuView(
            hidpi: hidpi,
            headless: headless,
            launch: LaunchAtLogin.isEnabled(),
            headlessSupported: VirtualDisplay.headlessSupported,
            quitWhenRealConnected: automation.quitWhenRealConnected,
            startWhenNoRealDisplay: automation.startWhenNoRealDisplay)

        view.onHiDPI = { [weak self] value in
            guard let self else { return !value }
            self.settings.changeHiDPI(value)
            return self.hidpi
        }
        view.onHeadless = { [weak self] value in
            guard let self, VirtualDisplay.headlessSupported else { return !value }
            self.settings.changeHeadless(value)
            return self.headless
        }
        view.onLaunch = { [weak self] value in
            guard let self else { return !value }
            let ok = self.settings.changeLaunchAtLogin(value)
            return ok ? self.settings.launchAtLogin : !value
        }
        view.onQuitWhenRealConnected = { [weak self] value in
            guard let self else { return !value }
            return self.settings.changeQuitWhenRealConnected(value)
        }
        view.onStartWhenNoRealDisplay = { [weak self] value in
            guard let self else { return !value }
            return self.settings.changeStartWhenNoRealDisplay(value)
        }

        let item = NSMenuItem()
        item.view = view
        m.addItem(item)

        // Refresh rate: lower Hz reduces the capture/encode load that remote
        // desktop software (ToDesk/VNC) puts on a HiDPI virtual screen.
        m.addItem(.separator())
        let refresh = m.addItem(withTitle: L10n.s("Refresh rate"), action: nil, keyEquivalent: "")
        refresh.submenu = refreshRateSubmenu()

        // Blacklist / whitelist for physical screens. A dummy plug defaults to
        // the blacklist (mirror only, never main / never part of resolution
        // decisions); an unrecognised screen defaults to the whitelist.
        m.addItem(.separator())
        let displays = m.addItem(withTitle: L10n.s("Displays"), action: nil, keyEquivalent: "")
        displays.submenu = displaysSubmenu()

        m.addItem(.separator())
        let language = m.addItem(withTitle: L10n.s("Language"), action: nil, keyEquivalent: "")
        language.submenu = languageSubmenu()
        return m
    }

    /// One submenu per online physical display, with the three roles. The
    /// current role is checked; "Auto" removes a manual override.
    private func displaysSubmenu() -> NSMenu {
        let m = NSMenu(); m.autoenablesItems = false
        let n = vsc_list_displays(nil, 0)
        var raw = [VSCDisplayInfo](repeating: VSCDisplayInfo(), count: max(0, Int(n)))
        let written = n > 0 ? vsc_list_displays(&raw, n) : 0
        let policy = DisplayPolicyStore.load()
        var shown = 0

        for info in raw.prefix(Int(written)) where !info.isVirtual && info.id != 0 {
            let fp = DisplayFingerprint(vendor: info.vendor, model: info.model, serial: info.serial)
            let name = "Display \(fp.vendorHex):\(fp.modelHex)"
            let item = m.addItem(withTitle: name, action: nil, keyEquivalent: "")
            let sub = NSMenu(); sub.autoenablesItems = false
            item.submenu = sub

            let auto = sub.addItem(withTitle: L10n.s("Auto (%@)").replacingOccurrences(of: "%@", with: Self.roleTitle(DisplayClassifier.autoRole(for: fp))),
                                   action: #selector(setDisplayRole(_:)), keyEquivalent: "")
            auto.target = self
            auto.representedObject = ["id": fp.key, "role": "auto"]
            if policy.overrides[fp.key] == nil { auto.state = .on }

            for role in DisplayRole.allCases {
                let r = sub.addItem(withTitle: Self.roleTitle(role),
                                    action: #selector(setDisplayRole(_:)), keyEquivalent: "")
                r.target = self
                r.representedObject = ["id": fp.key, "role": role.rawValue]
                if policy.overrides[fp.key] == role { r.state = .on }
            }
            shown += 1
        }

        if shown == 0 {
            let none = m.addItem(withTitle: L10n.s("No physical display"), action: nil, keyEquivalent: "")
            none.isEnabled = false
        } else {
            m.addItem(.separator())
            let reset = m.addItem(withTitle: L10n.s("Restore All to Auto"),
                                  action: #selector(resetDisplayRoles), keyEquivalent: "")
            reset.target = self
        }
        return m
    }

    /// User-facing labels for the three persisted roles. "Blacklist" here means
    /// "must not become main / must not take part in resolution decisions";
    /// the dummy plug stays a mirror of the virtual screen, while a blacklisted
    /// real screen is kept off.
    private static func roleTitle(_ role: DisplayRole) -> String {
        switch role {
        case .real:     return L10n.s("Whitelist · normal")
        case .mirror:   return L10n.s("Blacklist · mirror only")
        case .disabled: return L10n.s("Blacklist · disabled")
        }
    }

    /// Language submenu: Follow System / 简体中文 / English. Selecting rebuilds
    /// every menu immediately; the choice is persisted in UserDefaults.
    private func languageSubmenu() -> NSMenu {
        let m = NSMenu()
        let current = L10n.mode
        let options: [(LanguageMode, String)] = [
            (.system, L10n.s("Follow System")),
            (.zhHans, L10n.zhHansName),
            (.en, L10n.englishName),
        ]
        for (mode, title) in options {
            let item = m.addItem(withTitle: title, action: #selector(setLanguage(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = mode.rawValue
            item.state = (mode == current) ? .on : .off
        }
        return m
    }

    @objc private func setLanguage(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let mode = LanguageMode(rawValue: raw) else { return }
        L10n.mode = mode
        rebuildMenu()
    }

    @objc private func setDisplayRole(_ sender: NSMenuItem) {
        guard let data = sender.representedObject as? [String: String],
              let key = data["id"], let fp = DisplayFingerprint(key: key),
              let raw = data["role"] else { return }
        var policy = DisplayPolicyStore.load()
        if raw == "auto" {
            policy.clearOverride(for: fp)
        } else if let role = DisplayRole(rawValue: raw) {
            policy.setRole(role, for: fp)
        }
        DisplayPolicyStore.save(policy)
        // Re-apply the live policy without recreating the display (no blink).
        display.reapplyDisplayPolicy()
        rebuildMenu()
    }

    @objc private func resetDisplayRoles() {
        var policy = DisplayPolicyStore.load()
        policy.clearAll()
        DisplayPolicyStore.save(policy)
        display.reapplyDisplayPolicy()
        rebuildMenu()
    }

    private static let refreshRates: [Double] = [30, 60, 120]

    private func refreshRateSubmenu() -> NSMenu {
        let m = NSMenu(); m.autoenablesItems = false
        for hz in Self.refreshRates {
            let item = m.addItem(withTitle: "\(Int(hz)) Hz",
                                 action: #selector(pickRefreshRate(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = hz
            if hz == refreshRate { item.state = .on }
        }
        return m
    }

    @objc private func pickRefreshRate(_ s: NSMenuItem) {
        guard let hz = s.representedObject as? Double, hz != refreshRate else { return }
        refreshRate = hz
        apply()   // full rebuild: refresh rate is baked into the display mode
    }

    /// The Resolution list comes straight from the built-in catalog in code.
    /// It ships with the app: no dependency on `~/.macvscr/presets.json`, so
    /// stale rows from older versions can never leak a "Custom Preset" prefix
    /// into the tray. Order is defined by `Presets.all`.
    private func presetsSubmenu() -> NSMenu {
        let m = NSMenu(); m.autoenablesItems = false

        for c in Presets.defaultPresets {
            // HiDPI is a global switch: render the row with the LIVE density so
            // the label never claims @2X while HiDPI is off (and vice versa).
            let title = c.menuLabel(hidpi: hidpi, dpiPercent: dpiPercent)
            let item = m.addItem(withTitle: title, action: #selector(applyCustomPreset(_:)), keyEquivalent: "")
            item.target = self
            // Carry the preset value itself — no lookup in the on-disk library.
            item.representedObject = c
            if isActive(c) {
                item.state = .on
            }
        }
        return m
    }

    /// Width list: each size with the WIDTH bolded; physical in parens when HiDPI.
    private func widthSubmenu() -> NSMenu {
        let m = NSMenu(); m.autoenablesItems = false
        for w in Presets.widths {
            let h = Geometry.height(forWidth: w, aspect: aspect)
            let item = m.addItem(withTitle: "", action: #selector(pickWidth(_:)), keyEquivalent: "")
            item.attributedTitle = resolutionTitle(w, boldWidth: true, h, hidpi: hidpi)
            item.target = self
            item.representedObject = Int(w)
            if w == logicalWidth { item.state = .on }
        }
        addCustomItem(to: m, action: #selector(customWidth),
                      isPreset: Presets.widths.contains(logicalWidth),
                      value: "\(logicalWidth)")
        return m
    }

    /// Height list: the SAME sizes as Width, but the HEIGHT is bolded.
    private func heightSubmenu() -> NSMenu {
        let m = NSMenu(); m.autoenablesItems = false
        let heightIsPreset = Presets.widths.contains {
            Geometry.height(forWidth: $0, aspect: aspect) == logicalHeight
        }
        for w in Presets.widths {
            let h = Geometry.height(forWidth: w, aspect: aspect)
            let item = m.addItem(withTitle: "", action: #selector(pickHeight(_:)), keyEquivalent: "")
            item.attributedTitle = resolutionTitle(w, boldWidth: false, h, hidpi: hidpi)
            item.target = self
            item.representedObject = Int(h)
            if h == logicalHeight { item.state = .on }
        }
        addCustomItem(to: m, action: #selector(customHeight),
                      isPreset: heightIsPreset,
                      value: "\(logicalHeight)")
        return m
    }

    private func ratioSubmenu() -> NSMenu {
        let m = NSMenu(); m.autoenablesItems = false
        for r in Geometry.Ratio.allCases {
            let h = Geometry.height(forWidth: logicalWidth, aspect: .standard(r))
            let item = m.addItem(withTitle: "\(r.label)  →  \(logicalWidth)×\(h)",
                                 action: #selector(pickRatio(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = r.rawValue
            if case .standard(let cur) = aspect, cur == r { item.state = .on }
        }
        let isStandard: Bool
        if case .standard = aspect { isStandard = true } else { isStandard = false }
        addCustomItem(to: m, action: #selector(customRatio),
                      isPreset: isStandard,
                      value: isStandard ? "" : reducedRatio())
        return m
    }

    /// "W × H" with the picked dimension bolded; physical resolution in dim
    /// parentheses when HiDPI is on.
    private func resolutionTitle(_ w: UInt32, boldWidth: Bool, _ h: UInt32, hidpi: Bool) -> NSAttributedString {
        let base = NSFont.menuFont(ofSize: 0)
        let bold = NSFontManager.shared.convert(base, toHaveTrait: .boldFontMask)
        let a = NSMutableAttributedString()
        a.append(NSAttributedString(string: "\(w)", attributes: [.font: boldWidth ? bold : base]))
        a.append(NSAttributedString(string: " × ", attributes: [.font: base]))
        a.append(NSAttributedString(string: "\(h)", attributes: [.font: boldWidth ? base : bold]))
        if hidpi {
            let pw = Geometry.physicalFrom(logical: w, scale: scale)
            let ph = Geometry.physicalFrom(logical: h, scale: scale)
            a.append(NSAttributedString(
                string: "  (\(pw)×\(ph))",
                attributes: [.font: base, .foregroundColor: NSColor.secondaryLabelColor]))
        }
        return a
    }

    /// Appends the trailing "Custom…" item. When the current value is not one of
    /// the presets, it is checked and shows the value: "Custom: 3000".
    private func addCustomItem(to menu: NSMenu, action: Selector, isPreset: Bool, value: String) {
        menu.addItem(.separator())
        let title = isPreset ? L10n.s("Custom…")
            : (value.isEmpty ? L10n.s("Custom")
                             : String(format: L10n.s("Custom: %@"), value))
        let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
        item.target = self
        if !isPreset { item.state = .on }
    }

    private func widthForHeight(_ h: UInt32) -> UInt32 {
        UInt32((Double(h) * aspect.factor).rounded())
    }

    /// Current resolution as a reduced W:H ratio string (e.g. "43:18"), shown in
    /// the Aspect submenu's Custom item when the aspect isn't a standard ratio.
    private func reducedRatio() -> String {
        Geometry.reducedRatio(width: logicalWidth, height: logicalHeight)
    }

    /// True when `p` describes the committed (live) configuration. Every row
    /// is treated alike: geometry, density AND the effective DPI percentage
    /// must match, so a non-default DPI preset also gets its checkmark.
    private func isActive(_ p: CustomPreset) -> Bool {
        guard let a = applied else { return false }
        // The tray honours the global HiDPI switch when applying a preset, so
        // compare against the live density rather than the preset's stored one.
        let dpiMatches = !hidpi || (a.dpiPercent ?? 200) == (dpiPercent ?? 200)
        // With HiDPI off, presets that only differ in density are equivalent;
        // match their shared logical geometry.
        let geometryMatches = a.logicalWidth == p.logicalWidth
            && a.logicalHeight == p.logicalHeight
        return geometryMatches && a.hidpi == hidpi && dpiMatches
    }

    /// "Physical: W×H · aspect" with an appended "· @NNN%" only when a non-default
    /// DPI scaling is set.
    private func physicalHeadline() -> String {
        let aspectText = aspect.label == "custom" ? L10n.s("Custom") : aspect.label
        var s = String(format: L10n.s("Physical: %@×%@   ·  %@"),
                       "\(physicalWidth)", "\(physicalHeight)", aspectText)
        if let pct = dpiPercent, pct != 200 { s += "   ·  @\(pct)%" }
        s += "   ·  \(Int(refreshRate))Hz"
        return s
    }

    /// DPI scaling presets (25% steps). 200% = the default.
    private static let dpiPresets: [Int] = [125, 150, 175, 200, 225, 250, 275, 300]

    /// Effective DPI percent (nil → 200).
    private var effectiveDpiPercent: Int { dpiPercent ?? 200 }

    /// PPI for the current config (matches VirtualDisplayConfig.ppi: 109×scale).
    private var currentPPI: Double { hidpi ? 109 * scale : 109 }

    /// Physical screen size in mm for the current config.
    private func screenMM() -> (w: Double, h: Double) {
        let pxPerMM = currentPPI / 25.4
        return (Double(physicalWidth) / pxPerMM, Double(physicalHeight) / pxPerMM)
    }

    /// "logical WxH · NNN ppi · WW×HH cm" for a candidate DPI %, under the
    /// default Keep-Physical behavior (physical px held at the current value).
    private func dpiAnnotation(forPercent pct: Int) -> String {
        let s = Double(pct) / 100
        let ppi = 109 * s
        let lw = Geometry.logicalFrom(physical: physicalWidth, scale: s)
        let lh = Geometry.logicalFrom(physical: physicalHeight, scale: s)
        let pxPerMM = ppi / 25.4
        let wCM = Double(physicalWidth) / pxPerMM / 10
        let hCM = Double(physicalHeight) / pxPerMM / 10
        return "\(lw)×\(lh) · \(Int(ppi)) ppi · \(String(format: "%.1f", wCM))×\(String(format: "%.1f", hCM)) cm"
    }

    private func dpiSubmenu() -> NSMenu {
        let m = NSMenu(); m.autoenablesItems = false
        let cur = effectiveDpiPercent
        for pct in Self.dpiPresets {
            let item = m.addItem(
                withTitle: "\(pct)%   (\(dpiAnnotation(forPercent: pct)))",
                action: #selector(pickDpi(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = pct
            if pct == cur { item.state = .on }
        }
        // Custom — checked when the current value isn't one of the presets.
        let isPreset = Self.dpiPresets.contains(cur)
        m.addItem(.separator())
        let title = isPreset ? L10n.s("Custom…")
            : String(format: L10n.s("Custom: %@"), "\(cur)%")
        let custom = m.addItem(withTitle: title, action: #selector(customDpi), keyEquivalent: "")
        custom.target = self
        if !isPreset { custom.state = .on }
        return m
    }

    // MARK: Actions

    @objc func applyCustomPreset(_ s: NSMenuItem) {
        guard let c = s.representedObject as? CustomPreset else { return }
        // Debounce: rapid picks collapse to the last one, so WindowServer never
        // sees a queue of overlapping mode transactions.
        pendingPresetSwitch?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingPresetSwitch = nil
            // Tray selection = committed, not a timed preview. HiDPI is a global
            // switch here: take geometry from the preset but keep the LIVE
            // density so picking a row never silently re-enables @2X. The
            // management window still edits/applies a preset's own density.
            var effective = c
            effective.hidpi = self.hidpi
            effective.dpiPercent = self.dpiPercent
            self.commitPreview(effective)
        }
        pendingPresetSwitch = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
    }

    @objc func manageCustomPresets() {
        manager?.present()
    }

    /// Snapshot of the currently-applied geometry (defaults for new presets).
    func currentLiveConfig() -> (width: UInt32, height: UInt32, hidpi: Bool, dpiPercent: Int?) {
        (logicalWidth, logicalHeight, hidpi, dpiPercent)
    }

    @objc func pickWidth(_ s: NSMenuItem) {
        guard let w = s.representedObject as? Int else { return }
        logicalWidth = UInt32(w); apply()
    }

    @objc func pickHeight(_ s: NSMenuItem) {
        guard let h = s.representedObject as? Int else { return }
        logicalWidth = widthForHeight(UInt32(h)); apply()
    }

    @objc func pickRatio(_ s: NSMenuItem) {
        guard let raw = s.representedObject as? String, let r = Geometry.Ratio(rawValue: raw) else { return }
        aspect = .standard(r); apply()
    }

    @objc func customWidth() {
        let aspect = self.aspect
        let oldHeight = self.logicalHeight
        let hidpi = self.hidpi
        let suffix = self.densitySuffix
        let res = PromptPanel.run(
            title: L10n.s("Custom width"),
            message: L10n.s("Enter a width in logical pixels."),
            initial: "\(logicalWidth)",
            checkbox: (L10n.s("Lock aspect ratio"), true),
            preview: { input, lock, _ in
                guard let w = UInt32(input.trimmingCharacters(in: .whitespaces)) else { return nil }
                let h = lock ? Geometry.height(forWidth: w, aspect: aspect) : oldHeight
                return "\(w) × \(h)\(hidpi ? "  ·  " + suffix : "")"
            })
        guard let s = res.value, let w = UInt32(s.trimmingCharacters(in: .whitespaces)) else { return }
        logicalWidth = w
        if !res.checkbox { self.aspect = Geometry.aspectFromExact(width: w, height: oldHeight) }
        apply()
    }

    @objc func customHeight() {
        let aspect = self.aspect
        let oldWidth = self.logicalWidth
        let hidpi = self.hidpi
        let suffix = self.densitySuffix
        let res = PromptPanel.run(
            title: L10n.s("Custom height"),
            message: L10n.s("Enter a height in logical pixels."),
            initial: "\(logicalHeight)",
            checkbox: (L10n.s("Lock aspect ratio"), true),
            preview: { input, lock, _ in
                guard let h = UInt32(input.trimmingCharacters(in: .whitespaces)) else { return nil }
                let w = lock ? UInt32((Double(h) * aspect.factor).rounded()) : oldWidth
                return "\(w) × \(h)\(hidpi ? "  ·  " + suffix : "")"
            })
        guard let s = res.value, let h = UInt32(s.trimmingCharacters(in: .whitespaces)) else { return }
        if res.checkbox {
            logicalWidth = UInt32((Double(h) * aspect.factor).rounded())
        } else {
            self.aspect = Geometry.aspectFromExact(width: oldWidth, height: h)
        }
        apply()
    }

    @objc func customRatio() {
        let width = self.logicalWidth
        let height = self.logicalHeight
        let hidpi = self.hidpi
        let suffix = self.densitySuffix
        let res = PromptPanel.run(
            title: L10n.s("Custom aspect"),
            message: L10n.s("Enter an aspect as W:H (e.g. 21:9)."),
            initial: "21:9",
            segment: ([L10n.s("Keep width"), L10n.s("Keep height")], 0),
            preview: { input, _, seg in
                let parts = input.replacingOccurrences(of: " ", with: "").split(separator: ":")
                guard parts.count == 2, let a = Double(parts[0]), let b = Double(parts[1]), b > 0 else { return nil }
                let f = a / b
                if seg == 0 {
                    let h = UInt32((Double(width) / f).rounded())
                    return "\(width) × \(h)\(hidpi ? "  ·  " + suffix : "")"
                } else {
                    let w = UInt32((Double(height) * f).rounded())
                    return "\(w) × \(height)\(hidpi ? "  ·  " + suffix : "")"
                }
            })
        guard let s = res.value else { return }
        let parts = s.replacingOccurrences(of: " ", with: "").split(separator: ":")
        guard parts.count == 2, let a = Double(parts[0]), let b = Double(parts[1]), b > 0 else { return }
        let f = a / b
        aspect = Geometry.aspectFrom(factor: f)
        if res.segment == 1 { logicalWidth = UInt32((Double(height) * f).rounded()) }
        apply()
    }

    @objc private func toggleBuiltInDisplay() {
        do {
            let state = try builtInDisplay.status()
            if state.isConnected {
                try builtInDisplay.disconnect()
            } else {
                try builtInDisplay.reconnect()
            }
        } catch {
            let alert = NSAlert()
            alert.messageText = L10n.s("Could not change the built-in display")
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
        rebuildMenu()
    }

    @objc func pickDpi(_ s: NSMenuItem) {
        guard let pct = s.representedObject as? Int else { return }
        // Default behavior = Keep Logical: logical resolution stays; physical
        // pixels re-derive for the new scale.
        dpiPercent = (pct == 200) ? nil : pct
        apply(rebuildMenu: false)
        closeMenuAfterChange()
    }

    @objc func customDpi() {
        let curPct = effectiveDpiPercent
        let pw = physicalWidth, ph = physicalHeight   // current physical (held if Keep Physical)
        let lw = logicalWidth, lh = logicalHeight     // current logical (held if Keep Logical)
        let res = PromptPanel.run(
            title: L10n.s("Custom DPI scaling"),
            message: String(
                format: L10n.s("Now:  physical %@×%@\n         logical %@×%@\nEnter 100–400."),
                "\(pw)", "\(ph)", "\(lw)", "\(lh)"),
            initial: "\(curPct)",
            segment: ([L10n.s("Keep Physical"), L10n.s("Keep Logical")], 1),
            suffix: "%",
            preview: { input, _, seg in
                guard let pct = Int(input.trimmingCharacters(in: .whitespaces)),
                      (100...400).contains(pct) else { return nil }
                let s = Double(pct) / 100
                let ppi = 109 * s
                let pxPerMM = ppi / 25.4
                // Compute BOTH physical and logical for the candidate scale.
                let (newPW, newPH, newLW, newLH): (UInt32, UInt32, UInt32, UInt32)
                if seg == 0 {
                    // Keep Physical: physical held; logical = physical / scale.
                    newPW = pw; newPH = ph
                    newLW = Geometry.logicalFrom(physical: pw, scale: s)
                    newLH = Geometry.logicalFrom(physical: ph, scale: s)
                } else {
                    // Keep Logical: logical held; physical = logical × scale.
                    newLW = lw; newLH = lh
                    newPW = Geometry.physicalFrom(logical: lw, scale: s)
                    newPH = Geometry.physicalFrom(logical: lh, scale: s)
                }
                // cm is always derived from the (new) physical pixel count.
                let wCM = Double(newPW) / pxPerMM / 10
                let hCM = Double(newPH) / pxPerMM / 10
                return "physical \(newPW)×\(newPH)\nlogical \(newLW)×\(newLH) · \(Int(ppi)) ppi · \(String(format: "%.1f", wCM))×\(String(format: "%.1f", hCM)) cm"
            })
        guard let s = res.value,
              let pct = Int(s.trimmingCharacters(in: .whitespaces)),
              (100...400).contains(pct) else { return }
        let newScale = Double(pct) / 100
        dpiPercent = (pct == 200) ? nil : pct
        if res.segment == 0 {
            // Keep Physical: re-derive logical from the held physical count.
            logicalWidth = Geometry.logicalFrom(physical: pw, scale: newScale)
            aspect = Geometry.aspectFromExact(width: logicalWidth,
                                         height: Geometry.logicalFrom(physical: ph, scale: newScale))
        }
        // Keep Logical: logicalWidth/Height unchanged; scale change flows through apply().
        apply(rebuildMenu: false)
        closeMenuAfterChange()
    }

    @objc func quit() { shutdown(); NSApp.terminate(nil) }

    /// Apple Silicon (macOS 26/27) cannot reliably switch a CGVirtualDisplay's
    /// mode at runtime: applySettings either kills WindowServer's display proxy
    /// or falls back to a 1024x576 safe mode. The one path proven to land the
    /// EXACT requested resolution is a fresh process startup — startup creates
    /// a brand-new descriptor with the target geometry already registered and
    /// validates it with the pixel fallback. So on arm64 we persist the target
    /// config and relaunch ourselves instead of re-moding in place.
    #if arch(arm64)
    private func restartToApply(_ cfg: VirtualDisplayConfig) {
        // Persist first: the relaunched process reads config.json at startup.
        persist(cfg)
        applied = cfg

        let pid = ProcessInfo.processInfo.processIdentifier
        let uid = getuid()
        let exe = Bundle.main.executablePath ?? ""
        let bundle = Bundle.main.bundlePath
        let launchScript = """
        #!/bin/sh
        i=0
        while kill -0 \(pid) 2>/dev/null && [ $i -lt 100 ]; do sleep 0.1; i=$((i+1)); done
        if launchctl print gui/\(uid)/npm.macvscr >/dev/null 2>&1; then
          launchctl kickstart -k gui/\(uid)/npm.macvscr >/dev/null 2>&1
        elif [ -d "\(bundle)" ]; then
          open -a "\(bundle)" >/dev/null 2>&1
        elif [ -x "\(exe)" ]; then
          "\(exe)" >/dev/null 2>&1 &
        fi
        """
        let tmp = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("macvscr-relaunch-\(pid).sh")
        try? launchScript.write(to: tmp, atomically: true, encoding: .utf8)
        chmod(tmp.path, S_IRUSR | S_IWUSR | S_IXUSR)

        let task = Process()
        task.launchPath = "/bin/sh"
        task.arguments = [tmp.path]
        task.standardOutput = nil
        task.standardError = nil
        try? task.run()

        displayLog.info("apply.relaunch arm64 target=\(cfg.logicalWidth)x\(cfg.logicalHeight) pid=\(pid) action=restart_process")
        shutdown()
        NSApp.terminate(nil)
    }
    #endif

    /// Release the virtual display before the process exits, so a restart does
    /// not inherit a stale registration (SIGTERM/SIGINT path).
    func shutdown() {
        pendingPresetSwitch?.cancel()
        pendingPresetSwitch = nil
        automationCheck?.cancel()
        automationCheck = nil
        if automationObserving {
            CGDisplayRemoveReconfigurationCallback(
                Self.reconfigCallback, Unmanaged.passUnretained(self).toOpaque())
            automationObserving = false
        }
        display.shutdown()
        try? FileManager.default.removeItem(at: Self.startupMarkerURL)
    }

    // MARK: Apply

    private func apply(rebuildMenu: Bool = true) {
        let cfg = VirtualDisplayConfig(logicalWidth: logicalWidth,
                                       logicalHeight: logicalHeight,
                                       hidpi: hidpi,
                                       refreshRate: refreshRate,
                                       dpiPercent: dpiPercent,
                                       name: "Virtual Display",
                                       headless: headless)
        // Refuse over-spec configs before any display transaction. On the
        // Intel UHD 630 a 3440×1440 @2x (=6880×2880) descriptor asserts inside
        // WindowServer's reconfigureDisplays().
        guard DisplayRecovery.fitsHardware(cfg) else {
            displayLog.error("apply.rejected target=\(self.logicalWidth)x\(self.logicalHeight) physical=\(cfg.physicalWidth)x\(cfg.physicalHeight) reason=exceeds_gpu_ceiling")
            notify(title: L10n.s("Resolution too large"),
                   body: L10n.s("This screen exceeds the GPU limit (max 4096×2304). Current screen unchanged."))
            if rebuildMenu { self.rebuildMenu() }
            return
        }
        // Skip the destroy+recreate only when the LIVE mode matches too. An
        // external tool (RustDesk "change resolution") can switch the display
        // while our config snapshot is unchanged; comparing only `display.config`
        // would then silently leave the user on the wrong resolution.
        let started = CFAbsoluteTimeGetCurrent()
        let target = "\(cfg.logicalWidth)x\(cfg.logicalHeight)@\(Int(cfg.refreshRate)) hidpi=\(cfg.hidpi) headless=\(cfg.headless)"
        if display.matches(cfg) {
            displayLog.info("apply.skip target=\(target, privacy: .public)")
            applied = cfg
            persist(cfg)
        } else {
            #if arch(arm64)
            // Runtime mode switching is unreliable on Apple Silicon/macOS 27
            // (proxy crash or 1024x576 fallback). The startup path lands the
            // exact geometry, so persist + relaunch instead of re-moding live.
            restartToApply(cfg)
            return
            #else
            displayLog.info("apply.begin target=\(target, privacy: .public)")
            let ok = display.reconfigure(cfg)
            let ms = String(format: "%.1f", (CFAbsoluteTimeGetCurrent() - started) * 1000)
            displayLog.info("apply.done ok=\(ok, privacy: .public) ms=\(ms, privacy: .public) target=\(target, privacy: .public)")
            if ok {
                // Persist what actually went live (post-verify), not merely the
                // request: a rebuild that internally rolled back must not be
                // recorded as the requested size.
                let effective = display.config ?? cfg
                applied = effective
                persist(effective)
                displayLog.info("apply.persist actual=\(effective.logicalWidth, privacy: .public)x\(effective.logicalHeight, privacy: .public) hidpi=\(effective.hidpi, privacy: .public)")
            } else {
                displayLog.error("apply.failed target=\(target, privacy: .public) keeping=\(self.applied?.logicalWidth ?? 0)x\(self.applied?.logicalHeight ?? 0)")
                presentApplyFailure(target)
            }
            #endif
        }
        if rebuildMenu { self.rebuildMenu() }
        syncSettings()
    }

    /// Explicit failure: "pick X, get X" or an error. Never silently downgrade.
    /// Delivered as a non-modal notification so the menu stays usable.
    private func presentApplyFailure(_ target: String) {
        notify(title: L10n.s("Cannot switch to %@").replacingOccurrences(of: "%@", with: target),
               body: L10n.s("Current screen unchanged."))
    }

    /// Startup could not register the requested HiDPI mode. Remote stays alive
    /// on an explicitly reported 1x screen of the same logical size; the saved
    /// config is intentionally left untouched so the next boot retries 2x.
    private func presentStartupFallback(requested: VirtualDisplayConfig,
                                        effective: VirtualDisplayConfig) {
        notify(title: L10n.s("Target mode was not registered"),
               body: L10n.s("Current screen unchanged."))    }

    /// No virtual display could be created at all. Say exactly what is left.
    private func presentStartupNoDisplay(_ requested: VirtualDisplayConfig) {
        notify(title: L10n.s("Cannot create virtual display"),
               body: L10n.s("Current screen unchanged."))
    }

    private func notify(title: String, body: String) {
        let n = NSUserNotification()
        n.title = title
        n.informativeText = body
        NSUserNotificationCenter.default.deliver(n)
    }

    // MARK: Preview (10s auto-revert, driven from the management window)

    /// Begin / refresh a preview of `p` on the live display. Does NOT persist
    /// and does NOT change the committed config — `applied` is preserved so the
    /// timer can restore it. Re-arming resets the countdown.
    func startPreview(_ p: CustomPreset) {
        preview.active = p
        let cfg = VirtualDisplayConfig(logicalWidth: p.logicalWidth,
                                       logicalHeight: p.logicalHeight,
                                       hidpi: p.hidpi,
                                       refreshRate: refreshRate,
                                       dpiPercent: p.dpiPercent,
                                       name: "Virtual Display",
                                       headless: headless)
        #if arch(arm64)
        // Live preview would require a runtime mode switch, which is unsafe on
        // Apple Silicon/macOS 27. Skip it; committing via apply() relaunches.
        displayLog.info("preview.skipped arm64 target=\(cfg.logicalWidth)x\(cfg.logicalHeight)")
        #else
        if display.config != cfg { _ = display.reconfigure(cfg) }
        #endif
        rebuildMenu()
        preview.arm(onExpire: { [weak self] in self?.revertPreview() },
                    onTick:    { [weak self] in self?.preview.objectWillChange.send() })
    }

    /// Revert to the last committed config (timer expiry, or a failed preview).
    func revertPreview() {
        guard let cfg = applied else { preview.clear(); rebuildMenu(); return }
        #if arch(arm64)
        // No live preview was applied on arm64, so nothing to revert in place.
        #else
        if display.config != cfg { _ = display.reconfigure(cfg) }
        #endif
        preview.clear()
        rebuildMenu()
    }

    /// Commit the currently-previewed preset (or a given one) as the new
    /// committed config: stops the timer, updates `applied` + persistence.
    func commitPreview(_ p: CustomPreset) {
        logicalWidth = p.logicalWidth
        aspect = Geometry.aspectFromExact(width: p.logicalWidth, height: p.logicalHeight)
        hidpi = p.hidpi
        dpiPercent = p.dpiPercent
        preview.clear()
        apply()
    }

    // MARK: Persistence (~/.macvscr/config.json)

    private func persist(_ cfg: VirtualDisplayConfig) { ConfigStore.save(cfg) }
    static func loadPersisted() -> VirtualDisplayConfig? { ConfigStore.load() }
}
