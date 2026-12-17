import Foundation
import Darwin

/// LaunchAgent that keeps an eye on display presence while macvscr is closed.
///
/// Why a polling job: `launchd` has no "display connected" event, and the app
/// itself cannot watch anything after it has quit. A 30-second `StartInterval`
/// job runs `macvscr display watch`, which exits immediately when a real
/// display is present or when macvscr is already running. It is not a daemon —
/// there is no permanently running helper and no second display allocation.
///
/// The job is bootstrapped/removed immediately on toggle (unlike Launch at
/// Login, which only writes the plist). Booting out THIS job cannot kill the
/// menu-bar app, so there is no reason to defer it to next login.
public enum DisplayWatchAgent {
    /// Shared with npm/bin/macvscr.js — do not change without updating both.
    public static let label = "npm.macvscr-display-watch"
    public static let intervalSeconds = 30

    public static func agentDirectory(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        home.appendingPathComponent("Library/LaunchAgents", isDirectory: true)
    }

    public static func plistURL(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        agentDirectory(home: home).appendingPathComponent("\(label).plist")
    }

    public static func isEnabled(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Bool {
        FileManager.default.fileExists(atPath: plistURL(home: home).path)
    }

    public static func plistXML(program: String, intervalSeconds: Int = intervalSeconds) -> String {
        let p = LaunchAtLogin.escapeXML(program)
        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="0.0">
        <dict>
          <key>Label</key>
          <string>\(label)</string>
          <key>ProgramArguments</key>
          <array>
            <string>\(p)</string>
            <string>display</string>
            <string>watch</string>
          </array>
          <key>RunAtLoad</key>
          <true/>
          <key>StartInterval</key>
          <integer>\(intervalSeconds)</integer>
          <key>KeepAlive</key>
          <false/>
          <key>ProcessType</key>
          <string>Background</string>
          <key>StandardOutPath</key>
          <string>/tmp/macvscr-watch.out.log</string>
          <key>StandardErrorPath</key>
          <string>/tmp/macvscr-watch.err.log</string>
        </dict>
        </plist>
        """
    }

    /// Runs launchctl in the user's GUI domain. Injected so the plist logic can
    /// be unit tested without touching the real launchd.
    public static func systemLaunchctl(_ args: [String]) -> Int32 {
        let task = Process()
        task.launchPath = "/bin/launchctl"
        task.arguments = args
        task.standardOutput = nil
        task.standardError = nil
        do {
            try task.run()
            task.waitUntilExit()
            return task.terminationStatus
        } catch {
            return -1
        }
    }

    private static var domainTarget: String { "gui/\(getuid())" }
    private static var serviceTarget: String { "\(domainTarget)/\(label)" }

    /// Installs or removes the watch job. `program` must be the stable binary
    /// path so the job survives npx cache cleanup.
    @discardableResult
    public static func setEnabled(
        _ enabled: Bool,
        program: String,
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        launchctl: ([String]) -> Int32 = systemLaunchctl
    ) -> Bool {
        let fm = FileManager.default
        let plist = plistURL(home: home)

        if enabled {
            do {
                try fm.createDirectory(at: agentDirectory(home: home),
                                       withIntermediateDirectories: true)
                try plistXML(program: program).write(to: plist, atomically: true, encoding: .utf8)
            } catch {
                return false
            }
            // Ignore bootout failure: the job may not have been loaded yet.
            _ = launchctl(["bootout", serviceTarget])
            let status = launchctl(["bootstrap", domainTarget, plist.path])
            if status != 0 {
                // File stays on disk so the job still starts at next login;
                // report failure so the menu checkbox can roll back honestly.
                return false
            }
            return true
        }

        _ = launchctl(["bootout", serviceTarget])
        if fm.fileExists(atPath: plist.path) {
            do { try fm.removeItem(at: plist) } catch { return false }
        }
        return true
    }
}
