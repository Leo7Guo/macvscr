import XCTest
@testable import macvscrCore

final class LaunchAtLoginTests: XCTestCase {
    private var tmpHome: URL!

    override func setUp() {
        super.setUp()
        tmpHome = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("macvscr-login-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tmpHome, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tmpHome)
        super.tearDown()
    }

    func testPathsUseSharedLabel() {
        XCTAssertEqual(LaunchAtLogin.label, "npm.macvscr")
        XCTAssertTrue(LaunchAtLogin.plistURL(home: tmpHome).lastPathComponent == "npm.macvscr.plist")
        XCTAssertTrue(LaunchAtLogin.plistURL(home: tmpHome).path.contains("Library/LaunchAgents"))
        XCTAssertTrue(LaunchAtLogin.stableBinaryURL(home: tmpHome).path.hasSuffix(".macvscr/macvscr.app/Contents/MacOS/macvscr"))
    }

    func testInitiallyDisabled() {
        XCTAssertFalse(LaunchAtLogin.isEnabled(home: tmpHome))
    }

    func testEscapeXML() {
        XCTAssertEqual(LaunchAtLogin.escapeXML("a&b<c>d"), "a&amp;b&lt;c&gt;d")
    }

    func testPlistXMLContents() {
        let xml = LaunchAtLogin.plistXML(program: "/tmp/my bin/macvscr")
        XCTAssertTrue(xml.contains("<string>npm.macvscr</string>"))
        XCTAssertTrue(xml.contains("<string>/tmp/my bin/macvscr</string>"))
        XCTAssertTrue(xml.contains("<key>RunAtLoad</key>"))
        XCTAssertTrue(xml.contains("<true/>"))
        XCTAssertTrue(xml.contains("<key>SuccessfulExit</key>"))
        XCTAssertTrue(xml.contains("macvscr.out.log"))
    }

    func testPlistXMLDoesNotCarryResolutionFlags() {
        // config.json is the single source of truth; no --width/--headless here.
        let xml = LaunchAtLogin.plistXML(program: "/bin/x")
        XCTAssertFalse(xml.contains("--width"))
        XCTAssertFalse(xml.contains("--headless"))
        XCTAssertFalse(xml.contains("--hidpi"))
    }

    func testAppInfoXMLEscapesVersion() {
        let xml = LaunchAtLogin.appInfoXML(version: "1.0&2")
        XCTAssertTrue(xml.contains("<string>1.0&amp;2</string>"))
        XCTAssertTrue(xml.contains("<key>LSUIElement</key><true/>"))
    }

    /// Enable with a fake binary: must create the stable .app and the plist.
    func testEnableCreatesPlistAndStableApp() throws {
        let fakeBin = tmpHome.appendingPathComponent("source-bin")
        try Data("binary".utf8).write(to: fakeBin)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeBin.path)

        XCTAssertTrue(LaunchAtLogin.setEnabled(true, currentExecutable: fakeBin.path, home: tmpHome))
        XCTAssertTrue(LaunchAtLogin.isEnabled(home: tmpHome))
        XCTAssertTrue(FileManager.default.fileExists(atPath: LaunchAtLogin.stableBinaryURL(home: tmpHome).path))
        XCTAssertTrue(FileManager.default.fileExists(atPath:
            LaunchAtLogin.stableAppURL(home: tmpHome)
                .appendingPathComponent("Contents/Info.plist").path))

        let xml = try String(contentsOf: LaunchAtLogin.plistURL(home: tmpHome))
        XCTAssertTrue(xml.contains(LaunchAtLogin.stableBinaryURL(home: tmpHome).path))
    }

    func testDisableRemovesPlistButKeepsApp() throws {
        let fakeBin = tmpHome.appendingPathComponent("source-bin")
        try Data("binary".utf8).write(to: fakeBin)
        XCTAssertTrue(LaunchAtLogin.setEnabled(true, currentExecutable: fakeBin.path, home: tmpHome))
        XCTAssertTrue(LaunchAtLogin.setEnabled(false, home: tmpHome))
        XCTAssertFalse(LaunchAtLogin.isEnabled(home: tmpHome))
        // The stable app stays so re-enabling is cheap and no flags are lost.
        XCTAssertTrue(FileManager.default.fileExists(atPath: LaunchAtLogin.stableBinaryURL(home: tmpHome).path))
    }

    func testDisableWhenAlreadyDisabledSucceeds() {
        XCTAssertTrue(LaunchAtLogin.setEnabled(false, home: tmpHome))
    }
}
