import XCTest
@testable import macvscrCore

final class DisplayAutomationTests: XCTestCase {
    private let dummy = DisplayFingerprint(vendor: 0x05E3, model: 0x8850, serial: 19201080)
    private let real = DisplayFingerprint(vendor: 0x06B4, model: 0x1234, serial: 42)

    private func display(_ id: UInt32, _ fp: DisplayFingerprint,
                         active: Bool = true, virtual: Bool = false,
                         builtin: Bool = false) -> DisplayPresenceInfo {
        DisplayPresenceInfo(id: id, fingerprint: fp, isActive: active,
                            isBuiltin: builtin, isVirtual: virtual)
    }

    func testOnlyActiveNonVirtualNonBuiltinRealRoleDisplaysCount() {
        let virtual = display(100, DisplayFingerprint(vendor: 0xEEEE, model: 1, serial: 1), virtual: true)
        let dummyD = display(200, dummy)
        let builtin = display(300, real, builtin: true)
        let asleep = display(400, DisplayFingerprint(vendor: 0x1111, model: 2, serial: 2), active: false)
        let monitor = display(500, real)

        XCTAssertEqual(DisplayPresence.realDisplayIDs(
            in: [virtual, dummyD, builtin, asleep, monitor], policy: DisplayPolicy()), [500])
    }

    func testUserOverrideCanMakeDummyCountAsReal() {
        var policy = DisplayPolicy()
        policy.setRole(.real, for: dummy)
        XCTAssertEqual(DisplayPresence.realDisplayIDs(
            in: [display(200, dummy)], policy: policy), [200])

        policy.setRole(.disabled, for: real)
        XCTAssertTrue(DisplayPresence.realDisplayIDs(
            in: [display(500, real)], policy: policy).isEmpty)
    }

    func testEmptySettingsWhenFileIsMissingOrMalformed() throws {
        let home = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("macvscr-auto-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)

        XCTAssertEqual(DisplayAutomationStore.load(home: home), DisplayAutomationSettings())

        let file = DisplayAutomationStore.fileURL(home: home)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try Data(#"{"quitWhenRealConnected":"yes"}"#.utf8).write(to: file)
        XCTAssertEqual(DisplayAutomationStore.load(home: home), DisplayAutomationSettings())

        let settings = DisplayAutomationSettings(quitWhenRealConnected: true,
                                                 startWhenNoRealDisplay: true)
        XCTAssertTrue(DisplayAutomationStore.save(settings, home: home))
        XCTAssertEqual(DisplayAutomationStore.load(home: home), settings)
    }

    func testWatchAgentPlistAndToggle() throws {
        let home = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("macvscr-watch-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }

        let xml = DisplayWatchAgent.plistXML(program: "/tmp/my bin/macvscr")
        XCTAssertTrue(xml.contains("npm.macvscr-display-watch"))
        XCTAssertTrue(xml.contains("<string>/tmp/my bin/macvscr</string>"))
        XCTAssertTrue(xml.contains("<string>watch</string>"))
        XCTAssertTrue(xml.contains("<key>StartInterval</key>"))
        XCTAssertEqual(DisplayWatchAgent.intervalSeconds, 30)
        XCTAssertTrue(xml.contains("<integer>\(DisplayWatchAgent.intervalSeconds)</integer>"))
        XCTAssertFalse(xml.contains("<key>KeepAlive</key><true/>"))

        var calls: [[String]] = []
        let fake: ([String]) -> Int32 = { args in
            calls.append(args)
            return 0
        }
        XCTAssertTrue(DisplayWatchAgent.setEnabled(true, program: "/bin/x",
                                                   home: home, launchctl: fake))
        XCTAssertTrue(DisplayWatchAgent.isEnabled(home: home))
        XCTAssertEqual(calls.count, 2)
        XCTAssertEqual(calls[0].first, "bootout")
        XCTAssertEqual(calls[1].first, "bootstrap")

        XCTAssertTrue(DisplayWatchAgent.setEnabled(false, program: "/bin/x",
                                                    home: home, launchctl: fake))
        XCTAssertFalse(DisplayWatchAgent.isEnabled(home: home))
        XCTAssertEqual(calls.last?.first, "bootout")
    }

    func testWatchAgentReportsBootstrapFailure() {
        let home = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("macvscr-watch-fail-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let fake: ([String]) -> Int32 = { $0.first == "bootstrap" ? 5 : 0 }
        XCTAssertFalse(DisplayWatchAgent.setEnabled(true, program: "/bin/x",
                                                    home: home, launchctl: fake))
    }
}
