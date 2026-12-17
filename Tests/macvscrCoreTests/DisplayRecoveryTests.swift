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

    func testHardwareCeilingRejectsOversizedVirtualDescriptors() {
        // 3440×1440 @2x = 6880×2880 made WindowServer assert on Intel UHD 630.
        let uw2x = VirtualDisplayConfig(logicalWidth: 3440, logicalHeight: 1440,
                                        hidpi: true, refreshRate: 60,
                                        name: "Virtual Display", headless: true)
        XCTAssertFalse(DisplayRecovery.fitsHardware(uw2x))

        let imac27 = VirtualDisplayConfig(logicalWidth: 2560, logicalHeight: 1440,
                                          hidpi: true, refreshRate: 60,
                                          name: "Virtual Display", headless: true)
        XCTAssertFalse(DisplayRecovery.fitsHardware(imac27),
                       "5120×2880 exceeds the UHD 630 ceiling")

        XCTAssertTrue(DisplayRecovery.fitsHardware(
            physicalWidth: DisplayRecovery.maxPhysicalWidth,
            physicalHeight: DisplayRecovery.maxPhysicalHeight))
        XCTAssertFalse(DisplayRecovery.fitsHardware(
            physicalWidth: DisplayRecovery.maxPhysicalWidth + 1,
            physicalHeight: 1080))
        XCTAssertTrue(DisplayRecovery.fitsHardware(
            physicalWidth: 3840, physicalHeight: 2160),
            "4K fits; only above 5120×2304 must be refused")
        XCTAssertTrue(DisplayRecovery.fitsHardware(
            physicalWidth: 5120, physicalHeight: 2160),
            "UW (2560×1080 @2x) must now be admitted")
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

    // MARK: - Adopting an external resolution change (UU / RustDesk)

    private var baseConfig: VirtualDisplayConfig {
        VirtualDisplayConfig(logicalWidth: 852, logicalHeight: 1005,
                             hidpi: true, refreshRate: 60, dpiPercent: 200,
                             name: "Virtual Display", headless: true)
    }

    func testAdoptExternal2xModeKeepsGeometryAndIdentity() {
        let adopted = DisplayRecovery.adoptedConfig(
            logicalWidth: 1280, logicalHeight: 800,
            pixelWidth: 2560, pixelHeight: 1600,
            refreshRate: 60, basedOn: baseConfig)
        XCTAssertEqual(adopted?.logicalWidth, 1280)
        XCTAssertEqual(adopted?.logicalHeight, 800)
        XCTAssertEqual(adopted?.physicalWidth, 2560)
        XCTAssertTrue(adopted?.hidpi ?? false)
        XCTAssertEqual(adopted?.dpiPercent, 200)
        XCTAssertEqual(adopted?.name, "Virtual Display")
        XCTAssertTrue(adopted?.headless ?? false,
                      "headless state must survive an external resolution change")
    }

    func testAdoptExternal1xModeDisablesHiDPI() {
        let adopted = DisplayRecovery.adoptedConfig(
            logicalWidth: 1280, logicalHeight: 800,
            pixelWidth: 1280, pixelHeight: 800,
            refreshRate: 50, basedOn: baseConfig)
        XCTAssertEqual(adopted?.hidpi, false)
        XCTAssertNil(adopted?.dpiPercent)
        XCTAssertEqual(adopted?.scale, 1)
        XCTAssertEqual(adopted?.refreshRate, 50)
    }

    func testAdoptExternalFractionalScaleRoundTrips() {
        let adopted = DisplayRecovery.adoptedConfig(
            logicalWidth: 1000, logicalHeight: 800,
            pixelWidth: 1500, pixelHeight: 1200,
            refreshRate: 60, basedOn: baseConfig)
        XCTAssertTrue(adopted?.hidpi ?? false)
        XCTAssertEqual(adopted?.dpiPercent, 150)
        XCTAssertEqual(adopted?.physicalWidth, 1500)
    }

    func testAdoptRejectsUnusableExternalGeometry() {
        // Beyond the GPU ceiling — adopting would break WindowServer.
        XCTAssertNil(DisplayRecovery.adoptedConfig(
            logicalWidth: 3440, logicalHeight: 1440,
            pixelWidth: 6880, pixelHeight: 2880,
            refreshRate: 60, basedOn: baseConfig))
        // Zero-sized or malformed modes.
        XCTAssertNil(DisplayRecovery.adoptedConfig(
            logicalWidth: 0, logicalHeight: 0,
            pixelWidth: 0, pixelHeight: 0,
            refreshRate: 60, basedOn: baseConfig))
        XCTAssertNil(DisplayRecovery.adoptedConfig(
            logicalWidth: 1280, logicalHeight: 800,
            pixelWidth: 640, pixelHeight: 400,
            refreshRate: 60, basedOn: baseConfig))
    }

    func testAdoptFallsBackToBaseRefreshRateWhenMissing() {
        let adopted = DisplayRecovery.adoptedConfig(
            logicalWidth: 1280, logicalHeight: 800,
            pixelWidth: 2560, pixelHeight: 1600,
            refreshRate: 0, basedOn: baseConfig)
        XCTAssertEqual(adopted?.refreshRate, 60)
    }
}
