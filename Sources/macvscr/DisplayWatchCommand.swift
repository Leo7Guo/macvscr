import Foundation
import macvscrCore
import Darwin

/// One-shot worker invoked by the `npm.macvscr-display-watch` LaunchAgent.
///
/// It never creates a virtual display itself: it only decides whether the main
/// menu-bar app should be started. `main.swift` routes here BEFORE taking the
/// instance lock, so this check works whether or not macvscr is running.
enum DisplayWatchCommand {
    static func run() -> Int32 {
        let settings = DisplayAutomationStore.load()
        guard settings.startWhenNoRealDisplay else { return 0 }

        // A display list we cannot read is "unknown", never "headless":
        // launching a virtual display on top of a live monitor on a bad read
        // would be much worse than waiting for the next 30-second poll.
        guard let hasReal = DisplayPresenceBridge.hasRealDisplay(), !hasReal else { return 0 }

        let lockPath = NSHomeDirectory() + "/.macvscr/instance.lock"
        guard let fd = InstanceLock.acquire(at: lockPath) else {
            // Already running (the lock is held for the process lifetime).
            return 0
        }
        InstanceLock.release(fd)

        let uid = getuid()
        let service = "gui/\(uid)/\(LaunchAtLogin.label)"
        let stable = LaunchAtLogin.stableBinaryURL().path
        let program = FileManager.default.fileExists(atPath: stable)
            ? stable
            : (Bundle.main.executableURL?.path ?? "")

        if DisplayWatchAgent.systemLaunchctl(["print", service]) == 0 {
            let status = DisplayWatchAgent.systemLaunchctl(["kickstart", service])
            if status == 0 { return 0 }
            log("kickstart failed (status \(status)); falling back to direct launch")
        }

        guard !program.isEmpty, FileManager.default.isExecutableFile(atPath: program) else {
            log("no executable found; cannot start macvscr")
            return 1
        }
        let task = Process()
        task.launchPath = program
        task.arguments = []
        task.standardOutput = nil
        task.standardError = nil
        do {
            try task.run()
        } catch {
            log("launch failed: \(error.localizedDescription)")
            return 1
        }
        log("started macvscr from \(program)")
        return 0
    }

    /// Diagnostic command: `macvscr display presence`. Prints how macvscr
    /// classifies every online display for the automation decision, so a
    /// surprising quit/start can be explained without guessing.
    static func presence() -> Int32 {
        let policy = DisplayPolicyStore.load()
        guard let displays = DisplayPresenceBridge.snapshot(policy: policy) else {
            FileHandle.standardError.write(Data("macvscr: display list unavailable\n".utf8))
            return 1
        }
        for d in displays {
            print("id=\(d.id) active=\(d.isActive) builtin=\(d.isBuiltin) virtual=\(d.isVirtual) main=\(d.isMain) role=\(policy.role(for: d.fingerprint).rawValue) fingerprint=\(d.fingerprint.key)")
        }
        print("real=\(DisplayPresence.realDisplayIDs(in: displays, policy: policy))")
        return 0
    }

    private static func log(_ message: String) {
        FileHandle.standardError.write(Data("macvscr watch: \(message)\n".utf8))
    }
}
