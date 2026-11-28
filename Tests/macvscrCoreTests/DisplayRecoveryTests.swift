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

    func testInPlaceFitsWhenNewGeometryIsWithinCapacity() {
        XCTAssertTrue(DisplayRecovery.canApplyInPlace(
            physicalWidth: 2560, physicalHeight: 1600,
            capacity: (width: 2560, height: 1600)),
            "1280x800@2x fits a 2560x1600 descriptor")
        XCTAssertTrue(DisplayRecovery.canApplyInPlace(
            physicalWidth: 1920, physicalHeight: 1200,
            capacity: (width: 2560, height: 1600)))
    }

    func testInPlaceRefusedWhenNewGeometryExceedsCapacity() {
        XCTAssertFalse(DisplayRecovery.canApplyInPlace(
            physicalWidth: 3840, physicalHeight: 2160,
            capacity: (width: 2560, height: 1600)),
            "4K cannot fit a 2560x1600 descriptor; caller must rebuild")
    }

    func testStartupFallbackKeepsLogicalSizeWithoutSilentShrink() {
        let cfg = VirtualDisplayConfig(logicalWidth: 1280, logicalHeight: 800,
                                       hidpi: true, refreshRate: 60,
                                       name: "Virtual Display", headless: true)
        let fb = DisplayRecovery.startupFallback(of: cfg)
        XCTAssertFalse(fb.hidpi)
        XCTAssertEqual(fb.scale, 1)
        XCTAssertEqual(fb.logicalWidth, 1280)
        XCTAssertEqual(fb.logicalHeight, 800)
        XCTAssertEqual(fb.physicalWidth, 1280, "must not shrink the desktop")
        XCTAssertEqual(fb.physicalHeight, 800)
        XCTAssertTrue(fb.headless)
    }
}
