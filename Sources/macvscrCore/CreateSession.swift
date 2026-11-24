import Foundation

/// Tracks one create/reuse cycle so retries never recreate a
/// `CGVirtualDisplay` just to try again (each recreation makes WindowServer
/// reconfigure displays and blinks a physical monitor). Pure state so the
/// create path can be unit-tested without the window server.
public struct CreateSession: Equatable, Sendable {
    public enum Step: Equatable, Sendable {
        case create
        case reapply
    }

    public private(set) var attempts = 0
    public private(set) var creates = 0
    public private(set) var reapplies = 0
    public private(set) var destroys = 0
    public private(set) var hasLiveObject = false

    public init() {}

    /// Decide the next step: create the object once, then only re-apply
    /// settings while it is alive.
    public mutating func nextStep() -> Step {
        attempts += 1
        if hasLiveObject {
            reapplies += 1
            return .reapply
        }
        return .create
    }

    /// Record the outcome of a create step.
    public mutating func created(_ ok: Bool) {
        guard ok else { return }
        hasLiveObject = true
        creates += 1
    }

    /// Destroy at most once. Returns true when a live object was released.
    public mutating func destroyOnce() -> Bool {
        guard hasLiveObject else { return false }
        hasLiveObject = false
        destroys += 1
        return true
    }

    /// Proxy metric for WindowServer reconfigurations: our own destroy count.
    public var summary: String {
        "attempts=\(attempts) creates=\(creates) reapplies=\(reapplies) destroys=\(destroys)"
    }
}
