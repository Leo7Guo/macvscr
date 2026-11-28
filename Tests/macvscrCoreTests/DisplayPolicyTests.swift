import XCTest
@testable import macvscrCore

final class DisplayPolicyTests: XCTestCase {
    private let dummy = DisplayFingerprint(vendor: 0x05E3, model: 0x8850, serial: 19201080)
    private let real = DisplayFingerprint(vendor: 0x06B4, model: 0x1234, serial: 42)

    func testFingerprintKeyRoundTrip() {
        let key = dummy.key
        XCTAssertEqual(key, "000005E3:00008850:0124FC38")
        XCTAssertEqual(DisplayFingerprint(key: key), dummy)
        XCTAssertNil(DisplayFingerprint(key: "garbage"))
    }

    func testAutoRoleClassifiesDummyAsMirrorAndRealAsReal() {
        XCTAssertEqual(DisplayClassifier.autoRole(for: dummy), .mirror)
        XCTAssertEqual(DisplayClassifier.autoRole(for: real), .real)
    }

    func testUnknownFingerprintDefaultsToWhitelist() {
        let unknown = DisplayFingerprint(vendor: 0x0000, model: 0x0000, serial: 0x0000)
        XCTAssertEqual(DisplayClassifier.autoRole(for: unknown), .real,
                       "unrecognised displays must be treated as real screens")
    }

    func testOverrideBeatsAutoClassification() {
        var p = DisplayPolicy()
        XCTAssertEqual(p.role(for: dummy), .mirror)
        p.setRole(.real, for: dummy)
        XCTAssertEqual(p.role(for: dummy), .real)
        p.clearOverride(for: dummy)
        XCTAssertEqual(p.role(for: dummy), .mirror)
    }

    func testPersistenceRoundTrip() throws {
        var p = DisplayPolicy()
        p.setRole(.disabled, for: real)
        let data = try JSONEncoder().encode(p)
        let decoded = try JSONDecoder().decode(DisplayPolicy.self, from: data)
        XCTAssertEqual(decoded.role(for: real), .disabled)
        XCTAssertEqual(decoded.role(for: dummy), .mirror)
    }

    func testMalformedPolicyDecodesEmpty() throws {
        let data = Data(#"{"overrides":"not-a-dict"}"#.utf8)
        let decoded = try JSONDecoder().decode(DisplayPolicy.self, from: data)
        XCTAssertEqual(decoded.overrides, [:])
    }

    private func display(_ id: UInt32, _ fp: DisplayFingerprint,
                         virtual: Bool = false, builtin: Bool = false,
                         isMain: Bool = false) -> DisplayPlan.Display {
        DisplayPlan.Display(id: id, fingerprint: fp, isVirtual: virtual,
                            isBuiltin: builtin, isMain: isMain)
    }

    func testPlanHeadlessMirrorDummyKeepRealAndDisableBlacklist() {
        let virtual = display(100, DisplayFingerprint(vendor: 0xEEEE, model: 1, serial: 1), virtual: true)
        let dummyD = display(200, dummy)
        let realD = display(300, real)
        let banned = display(400, DisplayFingerprint(vendor: 0x1111, model: 2, serial: 2))
        var policy = DisplayPolicy()
        policy.setRole(.disabled, for: DisplayFingerprint(vendor: 0x1111, model: 2, serial: 2))

        let r = DisplayPlan.make(displays: [virtual, dummyD, realD, banned],
                                 virtualID: 100, policy: policy, headless: true)
        XCTAssertEqual(r.mirrorIDs, [200])
        XCTAssertEqual(r.realIDs, [300])
        XCTAssertEqual(r.disableIDs, [400])
        XCTAssertEqual(r.mainID, 300, "a real display should take the menu bar")
    }

    func testPlanKeepsCurrentRealMainInsteadOfFirst() {
        let virtual = display(100, DisplayFingerprint(vendor: 0xEEEE, model: 1, serial: 1), virtual: true)
        let firstReal = display(300, real)
        let currentMain = display(400, DisplayFingerprint(vendor: 0x2222, model: 3, serial: 3), isMain: true)
        let r = DisplayPlan.make(displays: [virtual, firstReal, currentMain],
                                 virtualID: 100, policy: DisplayPolicy(), headless: true)
        XCTAssertEqual(r.mainID, 400, "the screen that already owns the menu bar should keep it")
    }

    func testPlanWithNoRealKeepsVirtualMain() {
        let virtual = display(100, DisplayFingerprint(vendor: 0xEEEE, model: 1, serial: 1), virtual: true)
        let dummyD = display(200, dummy)
        let r = DisplayPlan.make(displays: [virtual, dummyD], virtualID: 100,
                                 policy: DisplayPolicy(), headless: true)
        XCTAssertEqual(r.mirrorIDs, [200])
        XCTAssertTrue(r.realIDs.isEmpty)
        XCTAssertEqual(r.mainID, 100)
    }

    func testPlanNonHeadlessDisablesNothingAndKeepsVirtualMain() {
        let virtual = display(100, DisplayFingerprint(vendor: 0xEEEE, model: 1, serial: 1), virtual: true)
        let dummyD = display(200, dummy)
        let realD = display(300, real)
        let r = DisplayPlan.make(displays: [virtual, dummyD, realD], virtualID: 100,
                                 policy: DisplayPolicy(), headless: false)
        XCTAssertTrue(r.mirrorIDs.isEmpty)
        XCTAssertTrue(r.realIDs.isEmpty)
        XCTAssertTrue(r.disableIDs.isEmpty)
        XCTAssertEqual(r.mainID, 100)
    }

    func testPlanNeverTreatsVirtualAsTargetEvenWithOverride() {
        let virtual = display(100, dummy, virtual: true)
        var policy = DisplayPolicy()
        policy.setRole(.disabled, for: dummy)
        let r = DisplayPlan.make(displays: [virtual], virtualID: 100,
                                 policy: policy, headless: true)
        XCTAssertTrue(r.mirrorIDs.isEmpty)
        XCTAssertTrue(r.realIDs.isEmpty)
        XCTAssertTrue(r.disableIDs.isEmpty)
        XCTAssertEqual(r.mainID, 100)
    }

    func testOrphanVirtualIDsExcludesOwnDisplayAndPhysicalDisplays() {
        let virtualFP = DisplayFingerprint(vendor: 0xEEEE, model: 1, serial: 1)
        let ours = display(100, virtualFP, virtual: true)
        let orphan1 = display(101, DisplayFingerprint(vendor: 0xEEEE, model: 2, serial: 2), virtual: true)
        let orphan2 = display(102, DisplayFingerprint(vendor: 0xEEEE, model: 3, serial: 3), virtual: true)
        let nullID = display(0, DisplayFingerprint(vendor: 0xEEEE, model: 4, serial: 4), virtual: true)
        let dummyD = display(200, dummy)
        let realD = display(300, real)

        let found = DisplayPlan.orphanVirtualIDs(
            in: [ours, orphan1, dummyD, realD, orphan2, nullID], keeping: 100)
        XCTAssertEqual(found, [101, 102], "only OTHER virtual displays are orphans")
    }

    func testOrphanVirtualIDsEmptyWhenOnlyOursOnline() {
        let ours = display(100, DisplayFingerprint(vendor: 0xEEEE, model: 1, serial: 1), virtual: true)
        let dummyD = display(200, dummy)
        XCTAssertTrue(DisplayPlan.orphanVirtualIDs(in: [ours, dummyD], keeping: 100).isEmpty)
    }
}
