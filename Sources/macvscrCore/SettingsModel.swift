import Foundation
import Combine

/// Observable mirror of the three persistent switches (HiDPI / Headless /
/// Launch at Login), shared by the menu bar and the configuration window.
///
/// State decisions live here (pure Foundation/Combine) so they can be unit
/// tested; SwiftUI `Binding` bridges live in the view layer. The actual display
/// and launch work is injected by `TrayController` through the action closures —
/// this type only reflects state and forwards intent.
public final class SettingsModel: ObservableObject {
    @Published public var hidpi: Bool = true
    @Published public var headless: Bool = false
    @Published public var launchAtLogin: Bool = false
    @Published public var quitWhenRealConnected: Bool = false
    @Published public var startWhenNoRealDisplay: Bool = false
    @Published public var headlessSupported: Bool = true
    /// Set when an action fails; drives an alert in the configuration window.
    @Published public var alertMessage: String?

    /// Overridable state read (injectable for tests; defaults to the real plist).
    public var readLaunchAtLogin: () -> Bool = { LaunchAtLogin.isEnabled() }

    // Injected by TrayController.
    public var setHiDPI: ((Bool) -> Void)?
    public var setHeadless: ((Bool) -> Void)?
    /// Returns whether the operation actually succeeded.
    public var setLaunchAtLogin: ((Bool) -> Bool)?
    public var setQuitWhenRealConnected: ((Bool) -> Bool)?
    public var setStartWhenNoRealDisplay: ((Bool) -> Bool)?

    public init() {}

    // MARK: Intents

    public func changeHiDPI(_ value: Bool) {
        hidpi = value
        setHiDPI?(value)
    }

    /// Headless must be refused when the private display SPI is unavailable.
    public func changeHeadless(_ value: Bool) {
        guard headlessSupported else { return }
        headless = value
        setHeadless?(value)
    }

    /// Forward the toggle; on failure roll back to the honest on-disk state and
    /// surface a message (unless the caller already supplied a more specific one).
    @discardableResult
    public func changeLaunchAtLogin(_ desired: Bool) -> Bool {
        let ok = setLaunchAtLogin?(desired) ?? false
        if ok {
            launchAtLogin = desired
        } else {
            launchAtLogin = readLaunchAtLogin()
            if alertMessage == nil {
                alertMessage = desired
                    ? "Could not enable Launch at Login. Check permissions for ~/Library/LaunchAgents and ~/.macvscr."
                    : "Could not disable Launch at Login. Check permissions for ~/Library/LaunchAgents."
            }
        }
        return ok
    }

    /// Auto-quit is enforced inside the running app, so saving the setting is
    /// all that is needed. Rollback mirrors the launch-at-login behaviour.
    @discardableResult
    public func changeQuitWhenRealConnected(_ desired: Bool) -> Bool {
        let ok = setQuitWhenRealConnected?(desired) ?? false
        if ok {
            quitWhenRealConnected = desired
        } else {
            if alertMessage == nil {
                alertMessage = "Could not save the display automation setting."
            }
        }
        return ok
    }

    /// Auto-start needs the watch LaunchAgent; the injected closure both saves
    /// the setting and installs/removes that job, returning real success.
    @discardableResult
    public func changeStartWhenNoRealDisplay(_ desired: Bool) -> Bool {
        let ok = setStartWhenNoRealDisplay?(desired) ?? false
        if ok {
            startWhenNoRealDisplay = desired
        } else {
            if alertMessage == nil {
                alertMessage = "Could not install the display watch agent. Check permissions for ~/Library/LaunchAgents."
            }
        }
        return ok
    }

    /// Re-read the source of truth. Called after any menu-bar action so an open
    /// configuration window stays in sync without being closed/reopened.
    public func refresh(hidpi: Bool, headless: Bool, launchAtLogin: Bool,
                        headlessSupported: Bool? = nil,
                        quitWhenRealConnected: Bool? = nil,
                        startWhenNoRealDisplay: Bool? = nil) {
        self.hidpi = hidpi
        self.headless = headless
        self.launchAtLogin = launchAtLogin
        if let headlessSupported { self.headlessSupported = headlessSupported }
        if let quitWhenRealConnected { self.quitWhenRealConnected = quitWhenRealConnected }
        if let startWhenNoRealDisplay { self.startWhenNoRealDisplay = startWhenNoRealDisplay }
    }
}
