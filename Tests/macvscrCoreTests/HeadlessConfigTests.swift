import XCTest
@testable import macvscrCore

final class HeadlessConfigTests: XCTestCase {
    func testDefaultHeadlessIsFalse() {
        let c = VirtualDisplayConfig(logicalWidth: 1920, logicalHeight: 1080,
                                     hidpi: true, name: "Virtual Display")
        XCTAssertFalse(c.headless)
    }

    func testHeadlessCanBeEnabled() {
        let c = VirtualDisplayConfig(logicalWidth: 2560, logicalHeight: 1440,
                                     hidpi: true, name: "Virtual Display", headless: true)
        XCTAssertTrue(c.headless)
    }

    func testEncodeContainsHeadless() throws {
        let c = VirtualDisplayConfig(logicalWidth: 1280, logicalHeight: 800,
                                     hidpi: true, name: "V", headless: true)
        let data = try JSONEncoder().encode(c)
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(obj["headless"] as? Bool, true)
    }

    /// Old config.json written before this feature has no "headless" key.
    /// Decoding must succeed and default it to false.
    func testDecodeMissingHeadlessDefaultsFalse() throws {
        let json = """
        {"logicalWidth":960,"logicalHeight":960,"hidpi":true,"refreshRate":60,"name":"Virtual Display"}
        """.data(using: .utf8)!
        let c = try JSONDecoder().decode(VirtualDisplayConfig.self, from: json)
        XCTAssertFalse(c.headless)
        XCTAssertEqual(c.logicalWidth, 960)
        XCTAssertEqual(c.logicalHeight, 960)
    }

    func testDecodeHeadlessTrue() throws {
        let json = """
        {"logicalWidth":5120,"logicalHeight":2880,"hidpi":true,"refreshRate":60,"name":"V","headless":true}
        """.data(using: .utf8)!
        let c = try JSONDecoder().decode(VirtualDisplayConfig.self, from: json)
        XCTAssertTrue(c.headless)
    }

    func testRoundTripPreservesHeadless() throws {
        let c = VirtualDisplayConfig(logicalWidth: 3440, logicalHeight: 1440,
                                     hidpi: true, dpiPercent: 150, name: "V", headless: true)
        let data = try JSONEncoder().encode(c)
        let back = try JSONDecoder().decode(VirtualDisplayConfig.self, from: data)
        XCTAssertEqual(back, c)
    }

    func testHeadlessIsPartOfEquality() {
        let a = VirtualDisplayConfig(logicalWidth: 1920, logicalHeight: 1080,
                                     hidpi: true, name: "V", headless: false)
        let b = VirtualDisplayConfig(logicalWidth: 1920, logicalHeight: 1080,
                                     hidpi: true, name: "V", headless: true)
        XCTAssertNotEqual(a, b)
    }
}
