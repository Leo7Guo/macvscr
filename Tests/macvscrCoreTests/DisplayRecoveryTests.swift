import XCTest
@testable import macvscrCore

final class DisplayRecoveryTests: XCTestCase {
    func testValidationAcceptsFullyRegisteredDisplay() {
        let v = DisplayValidation(online: true, hasUUID: true, hasMode: true,
                                  hasTargetMode: true, invalidIdentity: false,
                                  suspiciousFlags: false, modeCount: 3)
        XCTAssertTrue(v.valid)
    }

    func testValidationRejectsMissingUUID() {
        let v = DisplayValidation(online: true, hasUUID: false, hasMode: true,
                                  hasTargetMode: true, invalidIdentity: false,
                                  suspiciousFlags: false, modeCount: 3)
        XCTAssertFalse(v.valid, "uuid=none must never be treated as success")
    }

    func testValidationRejectsPhantomIdentityAndFlags() {
        let phantom = DisplayValidation(online: true, hasUUID: true, hasMode: true,
                                        hasTargetMode: true, invalidIdentity: true,
                                        suspiciousFlags: true, modeCount: 0)
        XCTAssertFalse(phantom.valid)
    }

    func testValidationRejectsMissingTargetMode() {
        let v = DisplayValidation(online: true, hasUUID: true, hasMode: true,
                                  hasTargetMode: false, invalidIdentity: false,
                                  suspiciousFlags: false, modeCount: 8)
        XCTAssertFalse(v.valid)
    }

    func testValidationRejectsDisplayStillAtWrongMode() {
        // The 2x mode exists in the family, but the display is scanning out 1x.
        // Accepting it would leave the HiDPI watchdog running forever, issuing
        // transactions that break mirroring and steal the main display.
        let v = DisplayValidation(online: true, hasUUID: true, hasMode: true,
                                  hasTargetMode: true, invalidIdentity: false,
                                  suspiciousFlags: false, modeCount: 8,
                                  currentIsTarget: false)
        XCTAssertFalse(v.valid)
        XCTAssertTrue(v.summary.contains("current=false"))
    }

    func testBackoffSchedule() {
        XCTAssertEqual(DisplayRecovery.delay(afterAttempt: 1), 1)
        XCTAssertEqual(DisplayRecovery.delay(afterAttempt: 2), 2)
        XCTAssertEqual(DisplayRecovery.delay(afterAttempt: 3), 5)
        XCTAssertEqual(DisplayRecovery.delay(afterAttempt: 4), 10)
        XCTAssertEqual(DisplayRecovery.delay(afterAttempt: 9), 10, "caps at the last delay")
        XCTAssertEqual(DisplayRecovery.budget, 60)
    }

    func testFallbackIsOneXWithSameLogicalSize() {
        let cfg = VirtualDisplayConfig(logicalWidth: 852, logicalHeight: 1005,
                                       hidpi: true, refreshRate: 60,
                                       name: "Virtual Display", headless: true)
        let fb = DisplayRecovery.fallback(of: cfg)
        XCTAssertFalse(fb.hidpi)
        XCTAssertEqual(fb.scale, 1)
        XCTAssertEqual(fb.physicalWidth, 852)
        XCTAssertEqual(fb.physicalHeight, 1005)
        XCTAssertEqual(fb.logicalWidth, cfg.logicalWidth)
        XCTAssertEqual(fb.logicalHeight, cfg.logicalHeight)
        XCTAssertTrue(fb.headless)
    }

    func testSafeFallbacksSkipRequestedSize() {
        let cfg = VirtualDisplayConfig(logicalWidth: 852, logicalHeight: 1005,
                                       hidpi: true, name: "Virtual Display")
        let sizes = DisplayRecovery.safeFallbacks(after: cfg)
        XCTAssertFalse(sizes.contains { $0.logicalWidth == 852 && $0.logicalHeight == 1005 })
        XCTAssertFalse(sizes.isEmpty)
        XCTAssertTrue(sizes.allSatisfy { !$0.hidpi })
    }
}
