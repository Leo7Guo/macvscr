import Foundation

/// Process-wide single-instance guard. Two macvscr processes would each try to
/// own the single virtual-display slot, and the second one can only produce
/// ghost IDs / tear down the first one's mirror. The lock file lives next to
/// config.json and is released automatically when the process exits.
public enum InstanceLock {
    /// Try to take an exclusive, non-blocking lock. Returns the open fd on
    /// success (keep it open for the process lifetime) or nil when another
    /// instance already holds it.
    public static func acquire(at path: String) -> Int32? {
        let fd = open(path, O_CREAT | O_RDWR, 0o644)
        guard fd >= 0 else { return nil }
        if flock(fd, LOCK_EX | LOCK_NB) != 0 {
            close(fd)
            return nil
        }
        return fd
    }

    /// Release a lock previously returned by `acquire`.
    public static func release(_ fd: Int32) {
        guard fd >= 0 else { return }
        _ = flock(fd, LOCK_UN)
        close(fd)
    }
}
