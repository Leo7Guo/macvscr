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
        XCTAssertEqual(p.menuLabel, "5:4 • 1200x960 @2X")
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
        XCTAssertEqual(p.menuLabel, "1:1 • 1000x1000 @2X")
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

    func testBuiltinsAreSeededAsEditablePresets() {
        let seeded = Presets.defaultPresets
        XCTAssertEqual(seeded.count, Presets.all.count,
                       "every built-in resolution must become an editable row")
        XCTAssertEqual(Set(seeded.map { $0.resolutionLabel }).count, seeded.count,
                       "seeded rows must not contain duplicate resolutions")
        for p in Presets.all {
            XCTAssertTrue(seeded.contains { $0.menuLabel == p.menuLabel },
                          "missing seeded row for \(p.key)")
        }
    }

    func testDefaultPresetGeometryAndLabel() {
        guard let p = Presets.find(key: "mb13") else { return XCTFail() }
        XCTAssertEqual(p.physicalWidth, 2560)
        XCTAssertEqual(p.physicalHeight, 1600)
        XCTAssertEqual(p.logicalWidth, 1280)
        XCTAssertEqual(p.logicalHeight, 800)
        XCTAssertTrue(p.hidpi)
        XCTAssertEqual(p.menuLabel, "MBP • 1280x800 @2X")
        // 1280×800 snaps to 16:10 and round-trips back to 800.
        let aspect = Geometry.aspectFrom(width: p.logicalWidth, height: p.logicalHeight)
        XCTAssertEqual(aspect, .standard(.w16x10))
        XCTAssertEqual(Geometry.height(forWidth: 1280, aspect: aspect), 800)
    }

    func testHeightsMenuIncludes800() {
        XCTAssertTrue(Presets.heights.contains(800), "Height submenu missing 800 (13\" MacBook)")
        XCTAssertEqual(Presets.heights, Presets.heights.sorted())
    }

    func testPortraitPresetRemoved() {        XCTAssertNil(Presets.find(key: "portrait1798"), "899x1096 preset must not be offered")
        XCTAssertFalse(Presets.widths.contains(899), "Width submenu must not offer 899")
        XCTAssertFalse(Presets.heights.contains(1096), "Height submenu must not offer 1096")
        XCTAssertEqual(Presets.widths, Presets.widths.sorted())
        XCTAssertEqual(Presets.heights, Presets.heights.sorted())
    }

    func testUnifiedNamingForOneXAndTwoX() {
        XCTAssertEqual(Presets.find(key: "1080p")?.menuLabel, "16:9 • 1920x1080",
                       "1x presets carry no @2X suffix")
        XCTAssertEqual(Presets.find(key: "4k")?.menuLabel, "16:9 • 1920x1080 @2X")
        XCTAssertEqual(Presets.find(key: "1440p")?.menuLabel, "16:9 • 2560x1440")
        XCTAssertEqual(Presets.find(key: "imac27")?.menuLabel, "16:9 • 2560x1440 @2X")
    }

    /// The tray renders preset names with the GLOBAL HiDPI switch, so a 2x
    /// preset must read as plain 1x while HiDPI is off — and a 1x preset must
    /// gain @2X while it is on. The stored preset value is left untouched.
    func testTrayLabelFollowsGlobalHiDPI() {
        // The tray renders CustomPreset rows with the LIVE density, regardless
        // of what the row itself stored at edit time.
        let retina = CustomPreset(name: "16:9", logicalWidth: 1920, logicalHeight: 1080, hidpi: true)
        let oneX = CustomPreset(name: "16:9", logicalWidth: 1920, logicalHeight: 1080, hidpi: false)
        XCTAssertEqual(retina.menuLabel(hidpi: true, dpiPercent: nil), "16:9 • 1920x1080 @2X")
        XCTAssertEqual(retina.menuLabel(hidpi: false, dpiPercent: nil), "16:9 • 1920x1080")
        XCTAssertEqual(oneX.menuLabel(hidpi: true, dpiPercent: nil), "16:9 • 1920x1080 @2X")
        XCTAssertEqual(oneX.menuLabel(hidpi: false, dpiPercent: nil), "16:9 • 1920x1080")
        XCTAssertEqual(retina.menuLabel(hidpi: true, dpiPercent: 150), "16:9 • 1920x1080 @1.5X")
        // Stored labels are unchanged so the management window still reflects
        // each preset's own HiDPI setting.
        XCTAssertEqual(retina.menuLabel, "16:9 • 1920x1080 @2X")
        XCTAssertEqual(oneX.menuLabel, "16:9 • 1920x1080")
    }

    func testUWPresetExists() {
        guard let uw = Presets.find(key: "uw") else { return XCTFail("UW preset missing") }
        XCTAssertEqual(uw.name, "UW")
        XCTAssertEqual(uw.logicalWidth, 2560)
        XCTAssertEqual(uw.logicalHeight, 1080)
        XCTAssertEqual(uw.physicalWidth, 5120)
        XCTAssertEqual(uw.physicalHeight, 2160)
        XCTAssertTrue(uw.hidpi)
        XCTAssertEqual(uw.menuLabel, "UW • 2560x1080 @2X")
    }

    func testUWPortraitPresetsExistWithStableNames() {
        guard let third = Presets.find(key: "uw13") else { return XCTFail("1/3UW preset missing") }
        XCTAssertEqual(third.name, "1/3UW")
        XCTAssertEqual(third.logicalWidth, 852)
        XCTAssertEqual(third.logicalHeight, 1005)
        XCTAssertEqual(third.physicalWidth, 1704)
        XCTAssertEqual(third.physicalHeight, 2010)
        XCTAssertTrue(third.hidpi)
        XCTAssertEqual(third.menuLabel, "1/3UW • 852x1005 @2X")

        guard let half = Presets.find(key: "uw12") else { return XCTFail("1/2UW preset missing") }
        XCTAssertEqual(half.name, "1/2UW")
        XCTAssertEqual(half.logicalWidth, 960)
        XCTAssertEqual(half.logicalHeight, 754)
        XCTAssertEqual(half.physicalWidth, 1920)
        XCTAssertEqual(half.physicalHeight, 1508)
        XCTAssertTrue(half.hidpi)
        XCTAssertEqual(half.menuLabel, "1/2UW • 960x754 @2X")
    }

    /// The tray resolution list is code-built: the three remote-desktop
    /// favourites must lead it, and no row may carry a generated
    /// "Custom Preset N" prefix (those came from stale presets.json files).
    func testBuiltinOrderStartsWithRemoteFavourites() {
        let names = Presets.defaultPresets.map(\.name)
        XCTAssertEqual(Array(names.prefix(4)), ["MBP", "UW", "1/3UW", "1/2UW"])
        XCTAssertEqual(Presets.defaultPresets[0].logicalWidth, 1280)
        XCTAssertEqual(Presets.defaultPresets[0].logicalHeight, 800)
    }

    func testNoGenericCustomPresetNames() {
        let names = Presets.defaultPresets.map(\.name)
        XCTAssertFalse(names.contains { $0.localizedCaseInsensitiveContains("Custom Preset") },
                       "built-in list must never contain generated names")
        XCTAssertFalse(names.contains { $0.trimmingCharacters(in: .whitespaces).isEmpty })
    }

    func testUW2560PresetExists() {
        XCTAssertNotNil(Presets.find(key: "uw"), "2560×1080 @2x UW preset missing")
    }

    func testUW2560Geometry() {
        guard let p = Presets.find(key: "uw") else { return XCTFail() }
        // 5120×2160 physical @2x → 2560×1080 logical workspace.
        XCTAssertEqual(p.physicalWidth, 5120)
        XCTAssertEqual(p.physicalHeight, 2160)
        XCTAssertEqual(p.logicalWidth, 2560)
        XCTAssertEqual(p.logicalHeight, 1080)
        XCTAssertTrue(p.hidpi)
        XCTAssertEqual(p.menuLabel, "UW • 2560x1080 @2X")
        let aspect = Geometry.aspectFrom(width: p.logicalWidth, height: p.logicalHeight)
        XCTAssertEqual(aspect, .custom(factor: 2560.0 / 1080.0))
        XCTAssertEqual(Geometry.height(forWidth: 2560, aspect: aspect), 1080)
    }
}
