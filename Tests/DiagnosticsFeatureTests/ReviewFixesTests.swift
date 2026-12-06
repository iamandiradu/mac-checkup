import XCTest
import CheckupCore
@testable import DiagnosticsFeature

/// Tests for the review round: journal originals that must survive failed re-applies, verified reverts,
/// archive time spans, Wi-Fi device detection and the High Power capability parser.
final class ReviewFixesTests: XCTestCase {
    override class func setUp() { TestSupport.useTemporaryDataFolder() }

    @MainActor
    func testFailedReapplyKeepsTheFirstOriginal() async {
        let prefs = InMemoryPreferences()
        let tweaks = OptimizeTweaks.make(backend: prefs, includeSystem: false)
        let t = tweaks.first { $0.id == "reduce-motion" }!
        let key = OptimizeTweaks.journalKey(t.id)
        ChangeJournal.shared.forget(key: key)

        // First apply: the key did not exist, so the original says "did not exist".
        let first = await Optimizer.apply([t])
        XCTAssertEqual(first.applied, [t.id])
        let rec = ChangeJournal.shared.record(forKey: key)
        XCTAssertNotNil(rec)
        XCTAssertEqual(rec?.original.arrayValue?.first?["existed"]?.boolValue, false)

        // The user switches it off in System Settings, then a second apply fails (protected domain).
        prefs.store["com.apple.universalaccess|reduceMotion"] = .bool(false)
        prefs.refuseWrites = ["com.apple.universalaccess"]
        let second = await Optimizer.apply([t])
        XCTAssertEqual(second.failed, [t.id])
        let kept = ChangeJournal.shared.record(forKey: key)
        XCTAssertNotNil(kept, "a failed re-apply must not drop the record holding the first original")
        XCTAssertEqual(kept?.original, rec?.original)

        // Undo all restores "did not exist" and is verified by reading back.
        prefs.refuseWrites = []
        let n = await Optimizer.revertAll([t])
        XCTAssertEqual(n, 0, "non-admin tweaks revert through the journal's registered reverter")
        let restored = await t.revert(kept!.original)
        XCTAssertTrue(restored)
        XCTAssertNil(prefs.store["com.apple.universalaccess|reduceMotion"])
        let isBack = await Optimizer.isRestored(t, original: kept!.original)
        XCTAssertTrue(isBack)
        ChangeJournal.shared.forget(key: key)
    }

    @MainActor
    func testFailedFirstApplyLeavesNoRecord() async {
        let prefs = InMemoryPreferences()
        prefs.refuseWrites = ["com.apple.dock"]
        let t = OptimizeTweaks.make(backend: prefs, includeSystem: false).first { $0.id == "dock-autohide-delay" }!
        let key = OptimizeTweaks.journalKey(t.id)
        ChangeJournal.shared.forget(key: key)
        let out = await Optimizer.apply([t])
        XCTAssertEqual(out.failed, [t.id])
        XCTAssertNil(ChangeJournal.shared.record(forKey: key), "nothing changed, so nothing to undo")
    }

    func testIsRestoredComparesTheExactOriginal() async {
        let prefs = InMemoryPreferences()
        prefs.store["com.apple.dock|expose-animation-duration"] = .double(0.25)
        let t = OptimizeTweaks.make(backend: prefs, includeSystem: false).first { $0.id == "faster-mission-control" }!
        let original = await t.read()
        _ = await t.apply()
        let afterApply = await Optimizer.isRestored(t, original: original)
        XCTAssertFalse(afterApply)
        _ = await t.revert(original)
        let afterRevert = await Optimizer.isRestored(t, original: original)
        XCTAssertTrue(afterRevert)
        // A different type (int instead of double) is not "restored".
        prefs.store["com.apple.dock|expose-animation-duration"] = .int(0)
        let wrongType = await Optimizer.isRestored(t, original: original)
        XCTAssertFalse(wrongType)
    }

    func testLogArchiveTimeSpan() {
        // Values captured from a real `log collect` Info.plist (macOS 27.2).
        let info: [String: Any] = [
            "OSArchiveVersion": 6,
            "EndTimeRef": ["ContinuousTime": 34943720211341, "UUID": "3C22DA19-61C9-40B7-BE74-934710195E02", "WallTime": NSNumber(value: 1796529312000000000 as UInt64)],
            "PersistMetadata": ["OldestTimeRef": ["ContinuousTime": 34942232211341, "WallTime": NSNumber(value: 1796529250000000000 as UInt64)]],
            "SpecialMetadata": ["OldestTimeRef": ["ContinuousTime": 1, "WallTime": NSNumber(value: 1796500000000000000 as UInt64)]],
        ]
        XCTAssertEqual(LogArchiveInfo.endDate(fromInfo: info)?.timeIntervalSince1970 ?? 0, 1796529312, accuracy: 0.001)
        XCTAssertEqual(LogArchiveInfo.startDate(fromInfo: info)?.timeIntervalSince1970 ?? 0, 1796500000, accuracy: 0.001)
        XCTAssertNil(LogArchiveInfo.endDate(fromInfo: ["OSArchiveVersion": 6]))
        XCTAssertNil(LogArchiveInfo.startDate(fromInfo: [:]))
        // A relative range counts back from the archive's end, not from now.
        let end = LogArchiveInfo.endDate(fromInfo: info)!
        let iv = LogRange.hours24.interval(now: end)
        XCTAssertEqual(iv.end, end)
        XCTAssertEqual(iv.duration, 86400, accuracy: 0.001)
    }

    func testLogArchiveReadsInfoPlistFromDisk() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mc-\(UUID().uuidString).logarchive")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let plist: NSDictionary = ["EndTimeRef": ["WallTime": NSNumber(value: 1796529312000000000 as UInt64)]]
        XCTAssertTrue(plist.write(to: dir.appendingPathComponent("Info.plist"), atomically: true))
        XCTAssertEqual(LogArchiveInfo.endDate(of: dir)?.timeIntervalSince1970 ?? 0, 1796529312, accuracy: 0.001)
        XCTAssertEqual(AnalysisSource.archive(dir).logArchive, dir)
    }

    func testWifiDeviceFromHardwarePorts() {
        let desktop = """

        Hardware Port: Ethernet
        Device: en0
        Ethernet Address: 00:00:00:00:00:01

        Hardware Port: Wi-Fi
        Device: en1
        Ethernet Address: 00:00:00:00:00:02

        Hardware Port: Thunderbolt Bridge
        Device: bridge0
        """
        XCTAssertEqual(Inventory.wifiDevice(desktop), "en1")
        XCTAssertEqual(Inventory.wifiDevice("Hardware Port: Wi-Fi\nDevice: en0\n"), "en0")
        XCTAssertNil(Inventory.wifiDevice("Hardware Port: Ethernet Adapter (en4)\nDevice: en4\n"))
    }

    func testHighPowerCapabilityParser() {
        let capable = "Capabilities for AC Power:\n displaysleep\n lowpowermode\n highpowermode\n"
        XCTAssertTrue(OptimizeTweaks.parseHighPowerCapable(capable))
        XCTAssertFalse(OptimizeTweaks.parseHighPowerCapable("Capabilities for AC Power:\n displaysleep\n lowpowermode\n powermode\n"))
        XCTAssertFalse(OptimizeTweaks.parseHighPowerCapable(""))
    }
}
