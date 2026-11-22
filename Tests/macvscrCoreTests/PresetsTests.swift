import XCTest
@testable import macvscrCore

final class PresetsTests: XCTestCase {
    func testNewSquarePresetsExist() {
        XCTAssertNotNil(Presets.find(key: "sq1200"), "1200×960 (5:4) preset missing")
        XCTAssertNotNil(Presets.find(key: "sq1000"), "1000×1000 (1:1) preset missing")
    }

    func test1200x960Geometry() {
        guard let p = Presets.find(key: "sq1200") else { return XCTFail() }
        XCTAssertEqual(p.logicalWidth, 1200)
        XCTAssertEqual(p.logicalHeight, 960)
        XCTAssertTrue(p.hidpi)
        XCTAssertEqual(p.menuLabel, "1200×960 @2x · 5:4")
        // Round-trips through the aspect snapping used when the preset is applied.
        let aspect = Geometry.aspectFrom(width: p.logicalWidth, height: p.logicalHeight)
        XCTAssertEqual(aspect, .standard(.w5x4))
        XCTAssertEqual(Geometry.height(forWidth: 1200, aspect: aspect), 960)
    }

    func test1000x1000Geometry() {
        guard let p = Presets.find(key: "sq1000") else { return XCTFail() }
        XCTAssertEqual(p.logicalWidth, 1000)
        XCTAssertEqual(p.logicalHeight, 1000)
        XCTAssertTrue(p.hidpi)
        XCTAssertEqual(p.menuLabel, "1000×1000 @2x · 1:1")
        let aspect = Geometry.aspectFrom(width: p.logicalWidth, height: p.logicalHeight)
        XCTAssertEqual(aspect, .standard(.w1x1))
        XCTAssertEqual(Geometry.height(forWidth: 1000, aspect: aspect), 1000)
    }

    func testWidthsMenuIncludesNewWidths() {
        XCTAssertTrue(Presets.widths.contains(1000), "Width submenu missing 1000")
        XCTAssertTrue(Presets.widths.contains(1200), "Width submenu missing 1200")
        XCTAssertTrue(Presets.widths.contains(1280), "Width submenu missing 1280 (13\" MacBook)")
        // Sorted ascending, matching the menu's display order.
        XCTAssertEqual(Presets.widths, Presets.widths.sorted())
    }

    func test13InchMacBookPresetExists() {
        XCTAssertNotNil(Presets.find(key: "mb13"), "13-inch MacBook preset missing")
    }

    func test13InchMacBookGeometry() {
        guard let p = Presets.find(key: "mb13") else { return XCTFail() }
        XCTAssertEqual(p.physicalWidth, 2560)
        XCTAssertEqual(p.physicalHeight, 1600)
        XCTAssertEqual(p.logicalWidth, 1280)
        XCTAssertEqual(p.logicalHeight, 800)
        XCTAssertTrue(p.hidpi)
        XCTAssertEqual(p.menuLabel, "1280×800 @2x · 13\" MacBook")
        // 1280×800 snaps to 16:10 and round-trips back to 800.
        let aspect = Geometry.aspectFrom(width: p.logicalWidth, height: p.logicalHeight)
        XCTAssertEqual(aspect, .standard(.w16x10))
        XCTAssertEqual(Geometry.height(forWidth: 1280, aspect: aspect), 800)
    }

    func testHeightsMenuIncludes800() {
        XCTAssertTrue(Presets.heights.contains(800), "Height submenu missing 800 (13\" MacBook)")
        XCTAssertEqual(Presets.heights, Presets.heights.sorted())
    }

    func testPortrait1798PresetExists() {
        XCTAssertNotNil(Presets.find(key: "portrait1798"), "1798×2192 portrait preset missing")
    }

    func testPortrait1798Geometry() {
        guard let p = Presets.find(key: "portrait1798") else { return XCTFail() }
        // 1798×2192 is the PHYSICAL panel; @2x halves it to a 899×1096 logical workspace.
        XCTAssertEqual(p.physicalWidth, 1798)
        XCTAssertEqual(p.physicalHeight, 2192)
        XCTAssertEqual(p.logicalWidth, 899)
        XCTAssertEqual(p.logicalHeight, 1096)
        XCTAssertTrue(p.hidpi)
        XCTAssertEqual(p.menuLabel, "899×1096 @2x · Portrait")
        // Portrait ratio is not a standard aspect → custom, but round-trips.
        let aspect = Geometry.aspectFrom(width: p.logicalWidth, height: p.logicalHeight)
        XCTAssertEqual(aspect, .custom(factor: 899.0 / 1096.0))
        XCTAssertEqual(Geometry.height(forWidth: 899, aspect: aspect), 1096)
    }

    func testWidthsAndHeightsIncludePortraitValues() {
        XCTAssertTrue(Presets.widths.contains(899), "Width submenu missing 899 (portrait logical)")
        XCTAssertTrue(Presets.heights.contains(1096), "Height submenu missing 1096 (portrait logical)")
        XCTAssertEqual(Presets.widths, Presets.widths.sorted())
        XCTAssertEqual(Presets.heights, Presets.heights.sorted())
    }

    func testUW2560PresetExists() {
        XCTAssertNotNil(Presets.find(key: "uw2560"), "2560×1080 @2x preset missing")
    }

    func testUW2560Geometry() {
        guard let p = Presets.find(key: "uw2560") else { return XCTFail() }
        // 5120×2160 physical @2x → 2560×1080 logical workspace.
        XCTAssertEqual(p.physicalWidth, 5120)
        XCTAssertEqual(p.physicalHeight, 2160)
        XCTAssertEqual(p.logicalWidth, 2560)
        XCTAssertEqual(p.logicalHeight, 1080)
        XCTAssertTrue(p.hidpi)
        XCTAssertEqual(p.menuLabel, "2560×1080 @2x · UW")
        let aspect = Geometry.aspectFrom(width: p.logicalWidth, height: p.logicalHeight)
        XCTAssertEqual(aspect, .custom(factor: 2560.0 / 1080.0))
        XCTAssertEqual(Geometry.height(forWidth: 2560, aspect: aspect), 1080)
    }
}
