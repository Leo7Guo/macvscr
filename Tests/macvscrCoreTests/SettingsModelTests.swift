import XCTest
@testable import macvscrCore

final class SettingsModelTests: XCTestCase {

    // MARK: HiDPI

    func testChangeHiDPIForwardsIntentAndReflectsState() {
        let m = SettingsModel()
        var received: [Bool] = []
        m.setHiDPI = { received.append($0) }

        m.changeHiDPI(false)
        XCTAssertFalse(m.hidpi)
        XCTAssertEqual(received, [false])

        m.changeHiDPI(true)
        XCTAssertTrue(m.hidpi)
        XCTAssertEqual(received, [false, true])
    }

    // MARK: Headless

    func testChangeHeadlessForwardsWhenSupported() {
        let m = SettingsModel()
        m.headlessSupported = true
        var received: [Bool] = []
        m.setHeadless = { received.append($0) }

        m.changeHeadless(true)
        XCTAssertTrue(m.headless)
        XCTAssertEqual(received, [true])
    }

    func testChangeHeadlessRefusedWhenUnsupported() {
        let m = SettingsModel()
        m.headlessSupported = false
        var called = false
        m.setHeadless = { _ in called = true }

        m.changeHeadless(true)
        XCTAssertFalse(m.headless, "state must not flip when the SPI is unavailable")
        XCTAssertFalse(called, "action must not be forwarded when unsupported")
    }

    // MARK: Launch at Login

    func testLaunchToggleSuccessUpdatesState() {
        let m = SettingsModel()
        m.readLaunchAtLogin = { true }
        m.setLaunchAtLogin = { _ in true }

        let ok = m.changeLaunchAtLogin(true)
        XCTAssertTrue(ok)
        XCTAssertTrue(m.launchAtLogin)
        XCTAssertNil(m.alertMessage)
    }

    func testLaunchToggleFailureRollsBackToDiskState() {
        let m = SettingsModel()
        m.readLaunchAtLogin = { false }        // plist absent on disk
        m.setLaunchAtLogin = { _ in false }

        let ok = m.changeLaunchAtLogin(true)
        XCTAssertFalse(ok)
        XCTAssertFalse(m.launchAtLogin, "must roll back to the honest on-disk state")
        XCTAssertNotNil(m.alertMessage)
    }

    func testLaunchFailureKeepsSpecificCallerMessage() {
        let m = SettingsModel()
        m.readLaunchAtLogin = { false }
        m.setLaunchAtLogin = { _ in false }
        m.alertMessage = "custom specific error"

        _ = m.changeLaunchAtLogin(true)
        XCTAssertEqual(m.alertMessage, "custom specific error")
    }

    func testLaunchToggleOffSuccessClearsState() {
        let m = SettingsModel()
        m.launchAtLogin = true
        m.setLaunchAtLogin = { _ in true }

        _ = m.changeLaunchAtLogin(false)
        XCTAssertFalse(m.launchAtLogin)
    }

    // MARK: Refresh (menu bar → open window sync)

    func testRefreshPushesAllStatesFromSourceOfTruth() {
        let m = SettingsModel()
        m.hidpi = true; m.headless = true; m.launchAtLogin = true

        m.refresh(hidpi: false, headless: false, launchAtLogin: false, headlessSupported: false)

        XCTAssertFalse(m.hidpi)
        XCTAssertFalse(m.headless)
        XCTAssertFalse(m.launchAtLogin)
        XCTAssertFalse(m.headlessSupported)
    }

    func testRefreshKeepsHeadlessSupportWhenOmitted() {
        let m = SettingsModel()
        m.headlessSupported = false

        m.refresh(hidpi: true, headless: false, launchAtLogin: false)

        XCTAssertFalse(m.headlessSupported, "omitted param must not reset support flag")
    }

    // MARK: Display automation

    func testAutomationTogglesRollBackOnFailure() {
        let m = SettingsModel()
        m.setQuitWhenRealConnected = { _ in false }
        m.setStartWhenNoRealDisplay = { _ in false }

        XCTAssertFalse(m.changeQuitWhenRealConnected(true))
        XCTAssertFalse(m.quitWhenRealConnected)
        XCTAssertFalse(m.changeStartWhenNoRealDisplay(true))
        XCTAssertFalse(m.startWhenNoRealDisplay)
        XCTAssertNotNil(m.alertMessage)
    }

    func testRefreshPushesAutomationStates() {
        let m = SettingsModel()
        m.refresh(hidpi: true, headless: false, launchAtLogin: false,
                  quitWhenRealConnected: true, startWhenNoRealDisplay: true)
        XCTAssertTrue(m.quitWhenRealConnected)
        XCTAssertTrue(m.startWhenNoRealDisplay)

        // Omitted automation params must not silently reset the switches.
        m.refresh(hidpi: true, headless: false, launchAtLogin: false)
        XCTAssertTrue(m.quitWhenRealConnected)
        XCTAssertTrue(m.startWhenNoRealDisplay)
    }
}
