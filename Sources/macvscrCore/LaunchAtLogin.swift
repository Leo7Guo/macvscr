import Foundation

/// Manages the user LaunchAgent that starts macvscr at login.
///
/// Design notes
/// ------------
/// * Uses the SAME label and plist path as `macvscr setup` (the npm wrapper),
///   so the menu switch and the CLI see one consistent state.
/// * Toggling only adds/removes the plist file; it deliberately does NOT call
///   `launchctl bootstrap`/`bootout`. bootstrap would start a second instance
///   right now (the user already has one), and bootout could terminate the very
///   process showing the menu. The job is `RunAtLoad`, so the plist takes effect
///   at the next login — which is exactly what "launch at login" means.
/// * The plist carries no resolution flags on purpose: `~/.macvscr/config.json`
///   is the single source of truth and the binary restores geometry, HiDPI, DPI
///   and headless from it at startup. Writing flags here would go stale as soon
///   as the user changes a setting from the menu.
/// * The plist points at a stable copy of the binary in `~/.macvscr/macvscr.app`
///   so it keeps working after npx cache cleanup or a source-tree rebuild.
public enum LaunchAtLogin {
    /// Shared with npm/bin/macvscr.js — do not change without updating both.
    public static let label = "npm.macvscr"

    // MARK: Paths

    public static func agentDirectory(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        home.appendingPathComponent("Library/LaunchAgents", isDirectory: true)
    }

    public static func plistURL(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        agentDirectory(home: home).appendingPathComponent("\(label).plist")
    }

    public static func stableAppURL(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        home.appendingPathComponent(".macvscr/macvscr.app", isDirectory: true)
    }

    public static func stableBinaryURL(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        stableAppURL(home: home)
            .appendingPathComponent("Contents/MacOS/macvscr", isDirectory: false)
    }

    // MARK: State

    /// True when the LaunchAgent plist is installed. This is the honest meaning
    /// of "Launch at Login": the job will be loaded at the next login.
    public static func isEnabled(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Bool {
        FileManager.default.fileExists(atPath: plistURL(home: home).path)
    }

    // MARK: Plist generation (pure, unit-testable)

    public static func escapeXML(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    /// The LaunchAgent plist. No resolution flags — see the design notes above.
    public static func plistXML(program: String) -> String {
        let p = escapeXML(program)
        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
          <key>Label</key>
          <string>\(label)</string>
          <key>ProgramArguments</key>
          <array>
            <string>\(p)</string>
          </array>
          <key>RunAtLoad</key>
          <true/>
          <key>KeepAlive</key>
          <dict>
            <key>SuccessfulExit</key>
            <false/>
          </dict>
          <key>ProcessType</key>
          <string>Interactive</string>
          <key>StandardOutPath</key>
          <string>/tmp/macvscr.out.log</string>
          <key>StandardErrorPath</key>
          <string>/tmp/macvscr.err.log</string>
        </dict>
        </plist>
        """
    }

    /// Info.plist for the stable .app bundle the agent launches.
    public static func appInfoXML(version: String) -> String {
        let v = escapeXML(version)
        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
          <key>CFBundleExecutable</key><string>macvscr</string>
          <key>CFBundleIdentifier</key><string>local.macvscr.app</string>
          <key>CFBundleName</key><string>macvscr</string>
          <key>CFBundleDisplayName</key><string>macvscr</string>
          <key>CFBundleIconFile</key><string>AppIcon.icns</string>
          <key>CFBundlePackageType</key><string>APPL</string>
          <key>CFBundleShortVersionString</key><string>\(v)</string>
          <key>CFBundleVersion</key><string>\(v)</string>
          <key>LSMinimumSystemVersion</key><string>13.0</string>
          <key>LSUIElement</key><true/>
          <key>NSHighResolutionCapable</key><true/>
        </dict>
        </plist>
        """
    }

    // MARK: Stable app

    /// Ensure `~/.macvscr/macvscr.app` exists and holds the current binary,
    /// returning the executable path. No-op (returns the path) when the running
    /// binary already IS the stable one.
    @discardableResult
    public static func ensureStableApp(
        currentExecutable: String? = Bundle.main.executableURL?.path,
        version: String = "0.7.0",
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> String? {
        let fm = FileManager.default
        let destBin = stableBinaryURL(home: home)
        let destPath = destBin.path
        let std = { (p: String) in (p as NSString).standardizingPath }

        if let src = currentExecutable, std(src) == std(destPath),
           fm.fileExists(atPath: destPath) {
            return destPath  // already running from the stable app
        }

        guard let src = currentExecutable, fm.fileExists(atPath: src) else {
            // No source to copy; an existing stable app is still usable.
            return fm.fileExists(atPath: destPath) ? destPath : nil
        }

        do {
            let contents = stableAppURL(home: home).appendingPathComponent("Contents", isDirectory: true)
            try fm.createDirectory(at: contents.appendingPathComponent("MacOS"),
                                   withIntermediateDirectories: true)
            try fm.createDirectory(at: contents.appendingPathComponent("Resources"),
                                   withIntermediateDirectories: true)

            // Replace so the agent always runs the newest build. Removing first
            // also avoids "text file busy" style issues on executables.
            if fm.fileExists(atPath: destPath) { try? fm.removeItem(at: destBin) }
            try fm.copyItem(atPath: src, toPath: destPath)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: destPath)

            let resources = contents.appendingPathComponent("Resources", isDirectory: true)
            if let icon = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
               fm.fileExists(atPath: icon.path) {
                let dest = resources.appendingPathComponent("AppIcon.icns")
                try? fm.removeItem(at: dest)
                try? fm.copyItem(at: icon, to: dest)
            }

            try appInfoXML(version: version)
                .write(to: contents.appendingPathComponent("Info.plist"),
                       atomically: true, encoding: .utf8)

            // Refresh Launch Services so Finder shows the icon immediately.
            try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: stableAppURL(home: home).path)

            return destPath
        } catch {
            return fm.fileExists(atPath: destPath) ? destPath : nil
        }
    }

    // MARK: Toggle

    /// Installs or removes the LaunchAgent plist. Returns true on success.
    /// `currentExecutable` is used to (re)create the stable app when enabling.
    @discardableResult
    public static func setEnabled(
        _ enabled: Bool,
        currentExecutable: String? = Bundle.main.executableURL?.path,
        version: String = "0.7.0",
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> Bool {
        let fm = FileManager.default
        let plist = plistURL(home: home)

        if enabled {
            guard let program = ensureStableApp(currentExecutable: currentExecutable,
                                                version: version, home: home) else {
                return false
            }
            do {
                try fm.createDirectory(at: agentDirectory(home: home),
                                       withIntermediateDirectories: true)
                try plistXML(program: program)
                    .write(to: plist, atomically: true, encoding: .utf8)
                return true
            } catch {
                return false
            }
        } else {
            guard fm.fileExists(atPath: plist.path) else { return true }
            do {
                try fm.removeItem(at: plist)
                return true
            } catch {
                return false
            }
        }
    }
}
