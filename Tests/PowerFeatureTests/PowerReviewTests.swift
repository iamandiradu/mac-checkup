import XCTest
import IOKit.ps
import CheckupCore
@testable import PowerFeature

/// Review fixes: revert safety, warnings in Power History, High Power detection, UPS thresholds,
/// and the power log filter against lines captured from a real Apple silicon notebook.
final class PowerReviewTests: XCTestCase {
    override class func setUp() { TestSupport.useTemporaryDataFolder() }

    private func record(_ key: String, original: JSONValue, kind: String = Pmset.journalKind) -> ChangeRecord {
        ChangeRecord(key: key, module: "power", kind: kind, title: key, detail: "", original: original, applied: .string("x"), needsAdmin: true)
    }

    // MARK: Revert

    func testRevertScriptKeepsGoingAfterARefusedKey() {
        let recs = [record("power.pmset.battery.displaysleep", original: .string("2")),
                    record("power.pmset.ac.sleep", original: .string("0")),
                    record("power.pmset.ac.womp", original: .null),               // unreadable original: never written
                    record("power.pmset.ac.powernap", original: .string("")),     // empty original: never written
                    record("power.nvram.AutoBoot", original: .string("%03"), kind: PowerJournal.nvramKind)]
        let script = Pmset.revertScript(for: recs)
        XCTAssertEqual(script, PmsetChange(source: .battery, key: "displaysleep", value: "2").command + "; "
                               + PmsetChange(source: .ac, key: "sleep", value: "0").command)
        XCTAssertNil(Pmset.revertScript(for: [recs[2], recs[4]]))
    }

    func testRestoredRecordsComparesWithLiveValues() {
        let recs = [record("power.pmset.battery.displaysleep", original: .string("2")),
                    record("power.pmset.ac.sleep", original: .string("0"))]
        let live: PowerSettings = [.battery: ["displaysleep": "2"], .ac: ["sleep": "60"]]
        XCTAssertEqual(Pmset.restoredRecords(recs, settings: live).map(\.key), ["power.pmset.battery.displaysleep"])
        XCTAssertTrue(Pmset.restoredRecords(recs, settings: [:]).isEmpty)
    }

    func testRestoreDefaultsJournalsOnlySettableKeys() {
        XCTAssertTrue(EnergyDefaults.journalled("displaysleep"))
        XCTAssertTrue(EnergyDefaults.journalled("powermode"))
        XCTAssertFalse(EnergyDefaults.journalled("Sleep On Power Button"))
        XCTAssertFalse(EnergyDefaults.journalled("hibernatefile"))
        XCTAssertFalse(EnergyDefaults.journalled("networkoversleep"))
    }

    @MainActor
    func testApplyRefusesWhenTheOriginalCannotBeRead() async {
        let fake = FakePowerShell(before: "2", after: "5")
        let journal = ChangeJournal(url: AppPaths.file("journal-test-\(UUID().uuidString).json"))
        let (oldShell, oldJournal, oldActivity) = (PowerEnvironment.shell, PowerEnvironment.journal, PowerEnvironment.activity)
        PowerEnvironment.shell = fake; PowerEnvironment.journal = journal; PowerEnvironment.activity = nil
        defer { PowerEnvironment.shell = oldShell; PowerEnvironment.journal = oldJournal; PowerEnvironment.activity = oldActivity }

        // The fake pmset reports no "womp" key: the original is unknown, so nothing may run.
        let r = await Pmset.apply([PmsetChange(source: .battery, key: "womp", value: "0")], title: "T")
        if case .failed = r {} else { XCTFail("expected .failed, got \(r)") }
        XCTAssertTrue(fake.adminScripts.isEmpty, "no admin prompt without a known original value")
        XCTAssertNil(journal.record(forKey: "power.pmset.battery.womp"))
    }

    // MARK: High Power Mode

    func testHighPowerNeedsItsOwnCapability() {
        // Current macOS: the setting is "powermode", but only Macs with High Power list "highpowermode".
        XCTAssertFalse(EnergyMode.highSupported(capabilities: ["powermode", "lowpowermode", "displaysleep"]))
        XCTAssertTrue(EnergyMode.highSupported(capabilities: ["lowpowermode", "highpowermode"]))
    }

    // MARK: Warnings in Power History

    func testWarningsFromAlerts() {
        var hot = AppNotification(kind: .cpuTemperature, severity: .warning, title: "CPU hot", body: "")
        hot.date = Date(timeIntervalSince1970: 1_000_000)
        let info = AppNotification(kind: .thermalThrottling, severity: .info, title: "minor", body: "")
        let net = AppNotification(kind: .internetLost, severity: .critical, title: "offline", body: "")
        let ev = PowerWarnings.events(from: [hot, info, net])
        XCTAssertEqual(ev.count, 1)
        XCTAssertEqual(ev.first?.kind, .warning)
        XCTAssertEqual(ev.first?.detail, "CPU hot")
        XCTAssertEqual(ev.first?.date, hot.date)
        XCTAssertTrue(PowerEventFilter.warnings.matches(ev[0]))
        XCTAssertFalse(PowerEventFilter.power.matches(ev[0]))
        XCTAssertNil(PowerTimeline.stateAfter(ev[0]), "a warning is a marker, it does not change the machine state")
        XCTAssertEqual(PowerEventText.detail(ev[0]), "CPU hot")
    }

    // MARK: UPS

    func testUPSThresholdsAndParsing() {
        XCTAssertEqual(UPSReader.threshold("20"), 20)
        XCTAssertNil(UPSReader.threshold("-1"))
        XCTAssertNil(UPSReader.threshold("0"))
        XCTAssertNil(UPSReader.threshold(nil))
        let ds: [[String: Any]] = [
            [kIOPSTypeKey: kIOPSInternalBatteryType, kIOPSNameKey: "InternalBattery-0", kIOPSCurrentCapacityKey: 80],
            [kIOPSTypeKey: kIOPSUPSType, kIOPSNameKey: "Back-UPS ES 700", kIOPSCurrentCapacityKey: 50, kIOPSMaxCapacityKey: 100,
             kIOPSPowerSourceStateKey: kIOPSBatteryPowerValue, kIOPSTimeToEmptyKey: 12, kIOPSIsChargingKey: false],
        ]
        let ups = UPSReader.parse(ds)
        XCTAssertEqual(ups.count, 1)
        XCTAssertEqual(ups.first?.name, "Back-UPS ES 700")
        XCTAssertEqual(ups.first?.percent, 50)
        XCTAssertEqual(ups.first?.onUPSBattery, true)
        XCTAssertEqual(ups.first?.minutesToEmpty, 12)
    }

    // MARK: Power log filter on captured lines (MacBook Pro, macOS 27)

    func testEventLineFilterOnCapturedLog() {
        let lines = [
            "2026-12-06 02:54:11 +0100 DarkWake            \tDarkWake from Deep Idle [CDNPB] : due to NUB.SPMI0Sw3IRQ nub-spmi-a1.0x0B nub-spmi0.0x02 rtc/Maintenance Using AC (Charge:100%) 5252 secs",
            "2026-12-06 02:54:11 +0100 WakeDetails         \tDriverReason:NUB.SPMI0Sw3IRQ - DriverDetails:",
            "2026-12-06 02:54:11 +0100 WakeTime            \tWakeTime: 0.168 sec",
            "2026-12-06 04:21:43 +0100 Sleep               \tEntering Sleep state due to 'Maintenance Sleep':TCPKeepAlive=active Using AC (Charge:100%) 392 secs",
            "2026-12-06 04:21:45 +0100 Wake Requests       \t[process=dasd request=SleepService deltaSecs=993 wakeAt=2026-12-06 05:38:18]",
        ]
        let kept = lines.filter(Pmset.isEventLine)
        let events = Pmset.parseLog(kept.joined(separator: "\n"))
        XCTAssertEqual(events.map(\.kind), [.darkWake, .sleep], "WakeDetails, WakeTime and Wake Requests are not events")
        XCTAssertEqual(events.first?.charge, 100)
        XCTAssertEqual(events.first?.onBattery, false)
        XCTAssertEqual(WakeCause.classify(events.first?.detail ?? ""), .scheduled)
        XCTAssertEqual(PowerEventText.sleepReason(events[1].detail), PowerEventText.sleepReason("Maintenance Sleep"))
    }
}
