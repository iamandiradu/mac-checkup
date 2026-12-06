import XCTest
import CheckupCore
@testable import StorageFeature

private func appleDisk(_ configure: (inout SmartData) -> Void = { _ in }) -> PhysicalDisk {
    var s = SmartData(source: .nvmeInterface)
    s.overallOK = true
    s.criticalWarning = 0
    s.temperatureC = 33
    s.availableSparePercent = 100
    s.spareThresholdPercent = 99
    s.percentageUsed = 1
    s.mediaErrors = 0
    s.dataWrittenBytes = 33e12
    configure(&s)
    return PhysicalDisk(id: "disk0", model: "APPLE SSD AP0512Z", sizeBytes: 500_277_792_768, isInternal: true, isSolidState: true,
                        busProtocol: "Apple Fabric", removable: false, smart: s)
}

private func ataDisk(_ attrs: [SmartAttribute]) -> PhysicalDisk {
    var s = SmartData(source: .smartctl, attributes: attrs)
    s.isNVMe = false
    s.overallOK = true
    return PhysicalDisk(id: "disk5", model: "WDC WD40EFZX", sizeBytes: 4_000_787_030_016, isInternal: false, isSolidState: false,
                        busProtocol: "USB", removable: false, smart: s)
}

final class DriveVerdictTests: XCTestCase {
    override class func setUp() { TestSupport.useTemporaryDataFolder() }

    func testHealthyAppleSSD() {
        let r = DriveVerdict.evaluate(disk: appleDisk(), history: [], freeFraction: 0.4)
        XCTAssertEqual(r.level, .good)
        XCTAssertEqual(r.severity, .ok)
        XCTAssertEqual(r.lifeLeft, 99)
        XCTAssertEqual(r.percent, 99)
        XCTAssertTrue(r.isLifeLeft, "wear decides the figure: labelled 'life left'")
        XCTAssertTrue(r.reasons.isEmpty)
        XCTAssertTrue(r.notes.isEmpty)
    }

    func testCriticalWarningBits() {
        let r = DriveVerdict.evaluate(disk: appleDisk { $0.criticalWarning = 0x04 }, history: [], freeFraction: nil)
        XCTAssertEqual(r.level, .failing)
        XCTAssertEqual(r.severity, .critical)
        XCTAssertLessThanOrEqual(r.percent ?? 100, 40, "figure capped at 40 % when failing")
        // Temperature-only warning bit is a note, not a failure (current heat is excluded from the verdict).
        let heat = DriveVerdict.evaluate(disk: appleDisk { $0.criticalWarning = 0x02 }, history: [], freeFraction: nil)
        XCTAssertEqual(heat.level, .good)
        XCTAssertFalse(heat.notes.isEmpty)
        XCTAssertEqual(DriveVerdict.criticalWarningBits(0x09).count, 2)
        XCTAssertEqual(DriveVerdict.criticalWarningBits(0x40), ["0x40"])
    }

    func testSpareBelowThreshold() {
        let r = DriveVerdict.evaluate(disk: appleDisk { $0.availableSparePercent = 5; $0.spareThresholdPercent = 10 }, history: [], freeFraction: nil)
        XCTAssertEqual(r.level, .failing)
        XCTAssertTrue(r.reasons.contains { $0.id.hasPrefix("storage.spare") && $0.severity == .critical })
        let low = DriveVerdict.evaluate(disk: appleDisk { $0.availableSparePercent = 40; $0.spareThresholdPercent = 10 }, history: [], freeFraction: nil)
        XCTAssertEqual(low.level, .watch)
        XCTAssertLessThanOrEqual(low.percent ?? 100, 80, "figure capped at 80 % with a warning")
        // Apple sets the threshold at 99 %: a full spare of 100 % is fine.
        XCTAssertEqual(DriveVerdict.evaluate(disk: appleDisk(), history: [], freeFraction: nil).level, .good)
    }

    func testWear() {
        let worn = DriveVerdict.evaluate(disk: appleDisk { $0.percentageUsed = 95 }, history: [], freeFraction: nil)
        XCTAssertEqual(worn.level, .failing, "life ≤ 10 % is failing")
        XCTAssertEqual(worn.lifeLeft, 5)
        let tired = DriveVerdict.evaluate(disk: appleDisk { $0.percentageUsed = 75 }, history: [], freeFraction: nil)
        XCTAssertEqual(tired.level, .watch, "life ≤ 30 % needs attention")
        XCTAssertEqual(tired.percent, 25)
        XCTAssertTrue(tired.isLifeLeft)
        let used = DriveVerdict.evaluate(disk: appleDisk { $0.percentageUsed = 50 }, history: [], freeFraction: nil)
        XCTAssertEqual(used.level, .good, "wear alone is not a problem")
        let over = DriveVerdict.evaluate(disk: appleDisk { $0.percentageUsed = 130 }, history: [], freeFraction: nil)
        XCTAssertEqual(over.lifeLeft, 0)
    }

    func testMediaErrorsAndPredictFailure() {
        XCTAssertEqual(DriveVerdict.evaluate(disk: appleDisk { $0.mediaErrors = 3 }, history: [], freeFraction: nil).level, .failing)
        XCTAssertEqual(DriveVerdict.evaluate(disk: appleDisk { $0.overallOK = false }, history: [], freeFraction: nil).level, .failing)
    }

    func testTemperatureIsOnlyANote() {
        let r = DriveVerdict.evaluate(disk: appleDisk { $0.temperatureC = 78; $0.warningTempMinutes = 12 }, history: [], freeFraction: nil)
        XCTAssertEqual(r.level, .good)
        XCTAssertEqual(r.notes.count, 2)
    }

    func testNearlyFull() {
        let full = DriveVerdict.evaluate(disk: appleDisk(), history: [], freeFraction: 0.03)
        XCTAssertEqual(full.level, .watch)
        XCTAssertTrue(full.reasons.contains { $0.id == "storage.nearly-full" })
        XCTAssertEqual(full.reasons.first?.action, .page(PageID.storage.rawValue, target: "space"))
        let low = DriveVerdict.evaluate(disk: appleDisk(), history: [], freeFraction: 0.08)
        XCTAssertEqual(low.level, .good, "under 10 % is a note, under 5 % a warning")
        XCTAssertEqual(low.notes.count, 1)
    }

    func testNoSmart() {
        let stick = PhysicalDisk(id: "disk4", model: "SanDisk Ultra", sizeBytes: 31_000_000_000, isInternal: false, isSolidState: false,
                                 busProtocol: "USB", removable: true)
        let r = DriveVerdict.evaluate(disk: stick, history: [], freeFraction: 0.5)
        XCTAssertEqual(r.level, .unknown)
        XCTAssertEqual(r.severity, .notTested)
        XCTAssertNil(r.percent, "never an invented 100 %")
        XCTAssertEqual(DriveVerdict.evaluate(disk: stick, history: [], freeFraction: 0.01).severity, .warning)
        // Basic status only (Verified): a verdict, but no figure.
        var basic = stick
        var s = SmartData(source: .systemProfiler); s.overallOK = true
        basic.smart = s
        let b = DriveVerdict.evaluate(disk: basic, history: [], freeFraction: nil)
        XCTAssertEqual(b.level, .good)
        XCTAssertNil(b.percent)
    }

    func testATAAttributes() {
        let ok = DriveVerdict.evaluate(disk: ataDisk([SmartAttribute(id: 5, name: "Reallocated_Sector_Ct", value: 200, threshold: 140, raw: 0)]),
                                       history: [], freeFraction: nil)
        XCTAssertEqual(ok.level, .good)
        XCTAssertNil(ok.lifeLeft, "hard disks have no life-left figure")
        let pending = DriveVerdict.evaluate(disk: ataDisk([SmartAttribute(id: 0xC5, name: "Current_Pending_Sector", value: 200, threshold: 0, raw: 3)]),
                                            history: [], freeFraction: nil)
        XCTAssertEqual(pending.level, .watch)
        let unreadable = DriveVerdict.evaluate(disk: ataDisk([SmartAttribute(id: 0xC6, name: "Offline_Uncorrectable", value: 100, threshold: 0, raw: 2)]),
                                               history: [], freeFraction: nil)
        XCTAssertEqual(unreadable.level, .failing)
        let atLimit = DriveVerdict.evaluate(disk: ataDisk([SmartAttribute(id: 1, name: "Raw_Read_Error_Rate", value: 50, threshold: 51, raw: 0)]),
                                            history: [], freeFraction: nil)
        XCTAssertEqual(atLimit.level, .failing, "a value at or below its threshold fails")
        // Temperature attributes never decide.
        let hot = DriveVerdict.evaluate(disk: ataDisk([SmartAttribute(id: 0xC2, name: "Temperature_Celsius", value: 10, threshold: 20, raw: 60)]),
                                        history: [], freeFraction: nil)
        XCTAssertEqual(hot.level, .good)
    }

    func testATAScore() {
        XCTAssertNil(DriveVerdict.ataScore([]))
        XCTAssertEqual(DriveVerdict.ataScore([SmartAttribute(id: 5, name: "", value: 200, threshold: 140, raw: 0)]), 100)
        XCTAssertLessThanOrEqual(DriveVerdict.ataScore([SmartAttribute(id: 0xBB, name: "", value: 100, threshold: 0, raw: 1)])!, 79)
    }

    func testHistoryFeedsVerdict() {
        let now = Date()
        let h = [SmartSample(date: now.addingTimeInterval(-5 * 86400), mediaErrors: 0),
                 SmartSample(date: now, mediaErrors: 0)]
        XCTAssertEqual(DriveVerdict.evaluate(disk: appleDisk(), history: h, freeFraction: nil).level, .good)
        let grown = [SmartSample(date: now.addingTimeInterval(-5 * 86400), availableSpare: 100),
                     SmartSample(date: now, availableSpare: 97)]
        XCTAssertEqual(DriveVerdict.evaluate(disk: appleDisk(), history: grown, freeFraction: nil).level, .watch)
    }

    func testSameVerdictEverywhere() {
        // One function: evaluating the same input twice gives the same result (no hidden state).
        let d = appleDisk { $0.percentageUsed = 72 }
        XCTAssertEqual(DriveVerdict.evaluate(disk: d, history: [], freeFraction: 0.2), DriveVerdict.evaluate(disk: d, history: [], freeFraction: 0.2))
    }
}

final class SmartExplainTests: XCTestCase {
    override class func setUp() { TestSupport.useTemporaryDataFolder() }

    func testEveryNVMeFieldIsExplained() {
        var names = Set<String>()
        for f in NVMeField.allCases {
            let e = SmartExplain.nvme(f)
            XCTAssertFalse(e.name.isEmpty, f.rawValue)
            XCTAssertGreaterThan(e.meaning.count, 20, f.rawValue)
            names.insert(e.name)
        }
        XCTAssertGreaterThanOrEqual(names.count, NVMeField.allCases.count - 1)
    }

    func testEveryNVMeFieldHasALanguageKey() throws {
        let b = StorageModule.resourceBundle
        let url = try XCTUnwrap(b.url(forResource: "en", withExtension: "json", subdirectory: "Resources/Languages")
                                ?? b.url(forResource: "en", withExtension: "json", subdirectory: "Languages")
                                ?? b.url(forResource: "en", withExtension: "json"))
        let en = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any] ?? [:]
        for key in ["cw", "temp", "spare", "spare-thr", "used", "read", "written", "host-reads", "host-writes", "busy", "cycles",
                    "hours", "unsafe", "media", "errlog", "warn-time", "crit-time", "throttle"] {
            XCTAssertNotNil(en["storage.nvme.\(key)"], key)
            XCTAssertNotNil(en["storage.nvme.\(key).m"], key)
        }
        for id in ["01", "05", "09", "0a", "0c", "b8", "bb", "bc", "c2", "c4", "c5", "c6", "c7", "f1", "f2"] {
            XCTAssertNotNil(en["storage.ata.\(id)"], id)
        }
    }

    func testRowsAndSummary() {
        let s = appleDisk().smart!
        let rows = SmartExplain.rows(for: s)
        XCTAssertEqual(Set(rows.map(\.id)), ["criticalWarning", "temperature", "availableSpare", "spareThreshold", "percentageUsed",
                                              "dataWritten", "mediaErrors"], "unread values are hidden, not shown as dashes")
        XCTAssertTrue(rows.allSatisfy { $0.status == .ok })
        XCTAssertTrue(SmartExplain.summary(rows).contains("7"))
        var bad = s; bad.mediaErrors = 2
        let badRows = SmartExplain.rows(for: bad)
        XCTAssertEqual(badRows.first { $0.id == "mediaErrors" }?.status, .critical)
        XCTAssertTrue(SmartExplain.summary(badRows).hasPrefix("1"))
    }

    func testATAFallbackExplanation() {
        let e = SmartExplain.ata(0x99, fallbackName: "Vendor_Specific")
        XCTAssertFalse(e.meaning.isEmpty)
    }
}

final class SmartHistoryTests: XCTestCase {
    override class func setUp() { TestSupport.useTemporaryDataFolder() }
    let day: TimeInterval = 86400

    func testDegradationAlerts() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let old = SmartSample(date: t0, percentageUsed: 2, availableSpare: 100, mediaErrors: 0, criticalWarning: 0, reallocated: 0, pending: 0)
        let new = SmartSample(date: t0.addingTimeInterval(3 * day), percentageUsed: 14, availableSpare: 88, mediaErrors: 6,
                              criticalWarning: 0x04, reallocated: 2, pending: 1)
        let p = SmartHistory.alerts([new, old])   // order does not matter
        let ids = Set(p.map(\.id))
        XCTAssertEqual(ids, ["storage.history.media", "storage.history.realloc", "storage.history.pending",
                             "storage.history.spare", "storage.history.cw", "storage.history.wear"])
        XCTAssertEqual(p.first { $0.id == "storage.history.media" }?.severity, .critical, "≥ 5 new errors is critical")
        XCTAssertEqual(p.first { $0.id == "storage.history.realloc" }?.severity, .warning)
        XCTAssertEqual(p.first { $0.id == "storage.history.spare" }?.severity, .critical)
        XCTAssertEqual(p.first { $0.id == "storage.history.wear" }?.severity, .warning)
    }

    func testNoAlertsWhenStable() {
        let t0 = Date()
        let a = SmartSample(date: t0.addingTimeInterval(-2 * day), percentageUsed: 2, availableSpare: 100, mediaErrors: 0, criticalWarning: 0)
        let b = SmartSample(date: t0, percentageUsed: 3, availableSpare: 100, mediaErrors: 0, criticalWarning: 0)
        XCTAssertTrue(SmartHistory.alerts([a, b]).isEmpty)
        XCTAssertTrue(SmartHistory.alerts([b]).isEmpty, "one reading compares with nothing")
        // A critical warning that was already there is not new.
        let c = SmartSample(date: t0.addingTimeInterval(-day), criticalWarning: 1)
        let d = SmartSample(date: t0, criticalWarning: 1)
        XCTAssertTrue(SmartHistory.alerts([c, d]).isEmpty)
    }

    func testReferenceIsWithinThirtyDays() {
        let t0 = Date()
        let veryOld = SmartSample(date: t0.addingTimeInterval(-90 * day), mediaErrors: 0)
        let recent = SmartSample(date: t0.addingTimeInterval(-10 * day), mediaErrors: 2)
        let now = SmartSample(date: t0, mediaErrors: 2)
        XCTAssertTrue(SmartHistory.alerts([veryOld, recent, now]).isEmpty, "compares with the first reading of the last 30 days")
    }

    func testSurfaceScanGrowth() {
        let t0 = Date()
        let s1 = SmartSample(date: t0.addingTimeInterval(-day), surfaceScanBadBlocks: 2)
        let s2 = SmartSample(date: t0, surfaceScanBadBlocks: 9)
        let p = SmartHistory.alerts([s1, s2])
        XCTAssertEqual(p.map(\.id), ["storage.history.scan"])
        XCTAssertEqual(p.first?.severity, .critical)
        XCTAssertTrue(SmartHistory.alerts([s2, SmartSample(date: t0.addingTimeInterval(day), surfaceScanBadBlocks: 9)]).isEmpty)
    }

    func testForecast() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let a = SmartSample(date: t0, percentageUsed: 2, dataWrittenBytes: 100e9)
        let b = SmartSample(date: t0.addingTimeInterval(10 * day), percentageUsed: 2, dataWrittenBytes: 350e9)
        let f = SmartHistory.forecast([b, a])!
        XCTAssertEqual(f.bytesPerDay, 25e9, accuracy: 1)
        // 350 GB per 2 % → 175 GB per %, 98 % left at 25 GB/day.
        XCTAssertEqual(f.yearsLeft, 175e9 * 98 / 25e9 / 365.25, accuracy: 0.001)
        XCTAssertFalse(SmartHistory.forecastText(f).isEmpty)
    }

    func testForecastNeedsRealData() {
        let t0 = Date()
        let a = SmartSample(date: t0, percentageUsed: 2, dataWrittenBytes: 100e9)
        XCTAssertNil(SmartHistory.forecast([a, SmartSample(date: t0.addingTimeInterval(2 * day), percentageUsed: 2, dataWrittenBytes: 150e9)]),
                     "needs readings ≥ 3 days apart")
        XCTAssertNil(SmartHistory.forecast([SmartSample(date: t0, percentageUsed: 0, dataWrittenBytes: 100e9),
                                            SmartSample(date: t0.addingTimeInterval(5 * day), percentageUsed: 0, dataWrittenBytes: 200e9)]),
                     "needs at least 1 % wear")
        XCTAssertNil(SmartHistory.forecast([SmartSample(date: t0, dataWrittenBytes: 100e9),
                                            SmartSample(date: t0.addingTimeInterval(5 * day), dataWrittenBytes: 200e9)]),
                     "needs a reported life value")
        XCTAssertNil(SmartHistory.forecast([a, SmartSample(date: t0.addingTimeInterval(5 * day), percentageUsed: 2, dataWrittenBytes: 100e9)]),
                     "nothing written: no forecast")
        let capped = SmartHistory.forecast([SmartSample(date: t0, percentageUsed: 1, dataWrittenBytes: 1e9),
                                            SmartSample(date: t0.addingTimeInterval(400 * day), percentageUsed: 1, dataWrittenBytes: 1e9 + 1)])
        XCTAssertEqual(capped?.yearsLeft, 99)
    }

    func testAppendHourlyCapAndScansKept() {
        let url = TestSupport.temporaryFile("hist.json")
        defer { try? FileManager.default.removeItem(at: url) }
        let t0 = Date()
        SmartHistory.append(SmartSample(date: t0, percentageUsed: 1), to: url)
        SmartHistory.append(SmartSample(date: t0.addingTimeInterval(600), percentageUsed: 1), to: url)
        XCTAssertEqual(SmartHistory.load(from: url).count, 1, "at most one reading per hour, also across restarts")
        SmartHistory.append(SmartSample(date: t0.addingTimeInterval(700), surfaceScanBadBlocks: 0), to: url)
        XCTAssertEqual(SmartHistory.load(from: url).count, 2, "surface-scan results are always kept")
        SmartHistory.append(SmartSample(date: t0.addingTimeInterval(3700), percentageUsed: 1), to: url)
        XCTAssertEqual(SmartHistory.load(from: url).count, 3)
    }

    func testTrimmed() {
        let t0 = Date()
        var many = (0..<400).map { SmartSample(date: t0.addingTimeInterval(Double($0) * 3600)) }
        many.insert(SmartSample(date: t0.addingTimeInterval(-10), surfaceScanBadBlocks: 0), at: 0)
        let t = SmartHistory.trimmed(many)
        XCTAssertEqual(t.count, SmartHistory.maxSamples)
        XCTAssertTrue(t.contains { $0.surfaceScanBadBlocks != nil }, "scan results survive trimming")
        XCTAssertEqual(t.last?.date, many.last?.date)
    }

    func testHistoryKey() {
        var d = appleDisk()
        d.serial = "0ba0 1234/56"
        XCTAssertEqual(d.historyKey, "0ba0123456")
        d.busProtocol = "USB"
        XCTAssertEqual(d.historyKey, "APPLESSDAP0512Z-0ba0123456", "USB adapters share serials: model is added")
        d.serial = nil
        XCTAssertEqual(d.historyKey, "APPLESSDAP0512Z-500277792768")
    }
}
