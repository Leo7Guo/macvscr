import XCTest
@testable import macvscrCore

final class InstanceLockTests: XCTestCase {
    private var path: String!

    override func setUp() {
        super.setUp()
        path = NSTemporaryDirectory() + "macvscr-lock-\(UUID().uuidString)"
    }

    override func tearDown() {
        try? FileManager.default.removeItem(atPath: path)
        super.tearDown()
    }

    func testSecondAcquireFailsWhileHeld() {
        guard let first = InstanceLock.acquire(at: path) else {
            return XCTFail("first acquire should succeed")
        }
        XCTAssertNil(InstanceLock.acquire(at: path), "second instance must be rejected")
        InstanceLock.release(first)
    }

    func testLockCanBeReacquiredAfterRelease() {
        guard let first = InstanceLock.acquire(at: path) else {
            return XCTFail("first acquire should succeed")
        }
        InstanceLock.release(first)
        guard let second = InstanceLock.acquire(at: path) else {
            return XCTFail("lock should be free after release")
        }
        InstanceLock.release(second)
    }
}
