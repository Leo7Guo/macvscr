import XCTest
@testable import macvscrCore

final class CreateSessionTests: XCTestCase {
    func testFirstStepCreatesThenReuses() {
        var session = CreateSession()
        XCTAssertEqual(session.nextStep(), .create)
        session.created(true)
        XCTAssertEqual(session.attempts, 1)
        XCTAssertEqual(session.creates, 1)
        XCTAssertTrue(session.hasLiveObject)

        XCTAssertEqual(session.nextStep(), .reapply)
        XCTAssertEqual(session.attempts, 2)
        XCTAssertEqual(session.reapplies, 1)
        XCTAssertEqual(session.creates, 1, "retries must not create another object")
    }

    func testFailedCreateDoesNotLeaveLiveObject() {
        var session = CreateSession()
        XCTAssertEqual(session.nextStep(), .create)
        session.created(false)
        XCTAssertFalse(session.hasLiveObject)
        XCTAssertEqual(session.creates, 0)
        XCTAssertEqual(session.nextStep(), .create)
        XCTAssertEqual(session.attempts, 2)
    }

    func testDestroyHappensAtMostOnce() {
        var session = CreateSession()
        _ = session.nextStep()
        session.created(true)
        XCTAssertTrue(session.destroyOnce())
        XCTAssertFalse(session.destroyOnce())
        XCTAssertEqual(session.destroys, 1)
        XCTAssertFalse(session.hasLiveObject)
    }

    func testNewObjectIsCreatedAfterDestroyForFallback() {
        var session = CreateSession()
        _ = session.nextStep()
        session.created(true)
        _ = session.destroyOnce()
        XCTAssertEqual(session.nextStep(), .create)
        session.created(true)
        XCTAssertEqual(session.creates, 2)
        XCTAssertEqual(session.destroys, 1)
    }

    func testSuccessfulUpgradeKeepsSingleObjectWithoutDestroy() {
        var session = CreateSession()
        _ = session.nextStep()
        session.created(true)
        _ = session.nextStep()
        XCTAssertEqual(session.reapplies, 1)
        XCTAssertEqual(session.destroys, 0)
        XCTAssertTrue(session.hasLiveObject)
    }

    func testSummaryReportsProxyDestroyCount() {
        var session = CreateSession()
        _ = session.nextStep()
        session.created(true)
        _ = session.nextStep()
        _ = session.destroyOnce()
        XCTAssertEqual(session.summary, "attempts=2 creates=1 reapplies=1 destroys=1")
    }
}
