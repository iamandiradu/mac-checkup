import XCTest
import CheckupCore
@testable import DiagnosticsFeature

final class ContributionsTests: XCTestCase {
    override class func setUp() { TestSupport.useTemporaryDataFolder() }

    private func change(_ title: String, at date: Date, temporary: Bool = false) -> ChangeRecord {
        var r = ChangeRecord(key: "k.\(title)", module: "diagnostics-tools", kind: "test", title: title,
                             original: .null, applied: .null, temporary: temporary)
        r.date = date
        return r
    }

    func testHistoryMergeIsNewestFirstAndKeepsUndoOnChangesOnly() {
        let now = Date()
        let changes = [change("old change", at: now.addingTimeInterval(-300)), change("new change", at: now.addingTimeInterval(-10))]
        // Entry has no public memberwise init: build it the way it is stored on disk.
        let json = #"{"id":"\#(UUID().uuidString)","tool":"Repair","note":"DNS","kind":"ok","date":\#(now.addingTimeInterval(-100).timeIntervalSinceReferenceDate)}"#
        let activity = [try! JSONDecoder().decode(ActivityLog.Entry.self, from: Data(json.utf8))]
        let rows = History.merge(changes: changes, activity: activity)
        XCTAssertEqual(rows.map(\.title), ["new change", "Repair", "old change"])
        if case .change = rows[0].source {} else { XCTFail("change rows carry Undo") }
        XCTAssertEqual(rows[1].source, .activity(.ok))
        XCTAssertEqual(Set(rows.map(\.id)).count, 3)
    }

    func testUsbFlakyNeedsRepeatedRecentDisconnects() {
        let now = Date()
        func ev(_ name: String, _ ago: TimeInterval, _ kind: UsbEvent.Kind = .disconnected) -> UsbEvent {
            UsbEvent(date: now.addingTimeInterval(-ago), kind: kind, name: name, vendorProduct: nil)
        }
        let events = [ev("Hub", 10), ev("Hub", 100), ev("Hub", 500), ev("Hub", 50, .connected),
                      ev("Drive", 10), ev("Drive", 20), ev("Drive", 4000),
                      ev("Mouse", 5)]
        let flaky = UsbMonitorLogic.flaky(events, now: now)
        XCTAssertEqual(flaky["Hub"], 3)
        XCTAssertNil(flaky["Drive"], "the third drop is outside the 10-minute window")
        XCTAssertNil(flaky["Mouse"])
    }

    func testHealthResultsArePure() {
        XCTAssertEqual(DiagnosticsHealth.kextsResult([]).severity, .ok)
        let k = DiagnosticsHealth.kextsResult([LoadedKext(index: 1, bundleID: "com.vendor.driver", version: "1.0", uuid: nil)])
        XCTAssertNotEqual(k.severity, .ok)
        XCTAssertTrue(k.summary.contains("com.vendor.driver"))

        XCTAssertEqual(DiagnosticsHealth.temporaryResult([]).severity, .ok)
        let t = DiagnosticsHealth.temporaryResult([change("Keep awake", at: Date(), temporary: true)])
        XCTAssertNotEqual(t.severity, .ok)
        XCTAssertTrue(t.summary.contains("Keep awake"))

        XCTAssertEqual(DiagnosticsHealth.panicsResult([], unreadable: false, now: Date()).severity, .ok)
    }

    func testShellPreferenceDetectionAndRevert() async {
        let hidden = ShellAction(id: "x", title: "t", explanation: "", executable: "/usr/bin/defaults",
                                 arguments: ["write", "test.mac-checkup.domain", "SomeKey", "-bool", "true"], needsAdmin: false, changesSystem: true)
        let pref = ShellActions.preference(of: hidden)
        XCTAssertEqual(pref?.domain, "test.mac-checkup.domain")
        XCTAssertEqual(pref?.key, "SomeKey")

        let backend = InMemoryPreferences()
        backend.store["test.mac-checkup.domain|SomeKey"] = .bool(true)
        let withOriginal = ChangeRecord(key: "k", module: "diagnostics-tools", kind: ShellActions.journalKind, title: "t",
                                        original: .object(["domain": .string("test.mac-checkup.domain"), "key": .string("SomeKey"), "value": PrefValue.bool(false).json]),
                                        applied: .null)
        let ok1 = await ShellActions.revert(withOriginal, backend: backend)
        XCTAssertTrue(ok1)
        XCTAssertEqual(backend.read("test.mac-checkup.domain", "SomeKey"), .bool(false))

        let wasUnset = ChangeRecord(key: "k", module: "diagnostics-tools", kind: ShellActions.journalKind, title: "t",
                                    original: .object(["domain": .string("test.mac-checkup.domain"), "key": .string("SomeKey"), "value": .null]),
                                    applied: .null)
        let ok2 = await ShellActions.revert(wasUnset, backend: backend)
        XCTAssertTrue(ok2)
        XCTAssertNil(backend.read("test.mac-checkup.domain", "SomeKey"))
    }
}
