import XCTest
@testable import macvscrCore

final class AutoDisplayTests: XCTestCase {
    func testReal5KPanelHalvesToLogical() {
        let panel = AutoDisplay.resolvedPhysicalSize(mainWidth: 5120, mainHeight: 2880)
        XCTAssertEqual(panel.width, 5120)
        XCTAssertEqual(panel.height, 2880)
        let cfg = AutoDisplay.config(physicalWidth: panel.width, physicalHeight: panel.height)
        XCTAssertEqual(cfg.logicalWidth, 2560)
        XCTAssertEqual(cfg.logicalHeight, 1440)
        XCTAssertTrue(cfg.hidpi)
        XCTAssertEqual(cfg.physicalWidth, 5120)
        XCTAssertEqual(cfg.physicalHeight, 2880)
    }

    func testHeadlessFramebufferFallsBackTo5K() {
        // This machine's headless framebuffer is 900×720 — below the threshold.
        let panel = AutoDisplay.resolvedPhysicalSize(mainWidth: 900, mainHeight: 720)
        XCTAssertEqual(panel.width, 5120)
        XCTAssertEqual(panel.height, 2880)
    }

    func testNilSizeFallsBack() {
        let panel = AutoDisplay.resolvedPhysicalSize(mainWidth: nil, mainHeight: nil)
        XCTAssertEqual(panel.width, 5120)
        XCTAssertEqual(panel.height, 2880)
    }

    func testNarrowPanelFallsBack() {
        let panel = AutoDisplay.resolvedPhysicalSize(mainWidth: 1024, mainHeight: 768)
        XCTAssertEqual(panel.width, 5120)
    }

    func testOddPhysicalRoundsLogical() {
        let cfg = AutoDisplay.config(physicalWidth: 3001, physicalHeight: 2001)
        XCTAssertEqual(cfg.logicalWidth, 1501)
        XCTAssertEqual(cfg.logicalHeight, 1001)
    }
}
