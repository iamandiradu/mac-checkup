import XCTest
import CheckupCore
@testable import PowerFeature

/// Fake command runner: answers `pmset -g custom` from an in-memory table and records admin scripts.
/// No real command is ever executed.
final class FakePowerShell: PowerShell, @unchecked Sendable {
    private let lock = NSLock()
    private var displaySleepBattery: String
    private let valueAfterAdmin: String
    private let cancel: Bool
    private(set) var adminScripts: [String] = []

    init(before: String, after: String, cancel: Bool = false) {
        displaySleepBattery = before; valueAfterAdmin = after; self.cancel = cancel
    }

    func run(_ executable: String, _ arguments: [String], timeout: TimeInterval) async -> CommandResult {
        guard arguments == ["-g", "custom"] else { return CommandResult(exitCode: 1) }
        let v = lock.withLock { displaySleepBattery }
        return CommandResult(stdout: "Battery Power:\n displaysleep         \(v)\n sleep                1\nAC Power:\n displaysleep         10\n sleep                0\n")
    }

    func runAdmin(script: String, prompt: String?) async -> CommandResult {
        lock.withLock {
            adminScripts.append(script)
            if !cancel { displaySleepBattery = valueAfterAdmin }
        }
        return cancel ? CommandResult(exitCode: 1, cancelledByUser: true) : CommandResult()
    }
}

final class PowerLogicTests: XCTestCase {
    override class func setUp() { TestSupport.useTemporaryDataFolder() }

    // MARK: Battery verdicts

    func testHealthThresholds() {
        let good = BatteryVerdict.health(maxCapacityPercent: 92, cycles: 120, designCycles: 1000, condition: "Normal", temperatureC: 30)
        XCTAssertEqual(good.severity, .ok)
        XCTAssertTrue(good.reasons.isEmpty)

        let worn = BatteryVerdict.health(maxCapacityPercent: 79.5, cycles: 400, designCycles: 1000, condition: "Normal", temperatureC: nil)
        XCTAssertEqual(worn.severity, .warning)
        XCTAssertEqual(worn.reasons.map(\.id), ["power.health.capacityWorn"])

        let atLimit = BatteryVerdict.health(maxCapacityPercent: 80, cycles: nil, designCycles: nil, condition: nil, temperatureC: nil)
        XCTAssertEqual(atLimit.severity, .ok, "80 % is still good")

        let replace = BatteryVerdict.health(maxCapacityPercent: 55, cycles: nil, designCycles: nil, condition: nil, temperatureC: nil)
        XCTAssertEqual(replace.severity, .critical)

        let cycles = BatteryVerdict.health(maxCapacityPercent: 85, cycles: 1000, designCycles: 1000, condition: nil, temperatureC: nil)
        XCTAssertEqual(cycles.reasons.map(\.id), ["power.health.cycles"])
        let near = BatteryVerdict.health(maxCapacityPercent: 85, cycles: 910, designCycles: 1000, condition: nil, temperatureC: nil)
        XCTAssertEqual(near.reasons.map(\.id), ["power.health.cyclesNear"])
        XCTAssertEqual(near.severity, .info)

        let service = BatteryVerdict.health(maxCapacityPercent: 85, cycles: 300, designCycles: 1000, condition: "Service Recommended", temperatureC: nil)
        XCTAssertEqual(service.severity, .warning)
        XCTAssertTrue(service.reasons.contains { $0.id == "power.health.service" })

        let hot = BatteryVerdict.health(maxCapacityPercent: 95, cycles: nil, designCycles: nil, condition: nil, temperatureC: 46)
        XCTAssertEqual(hot.reasons.map(\.id), ["power.health.hot"])

        let unknown = BatteryVerdict.health(maxCapacityPercent: nil, cycles: nil, designCycles: nil, condition: nil, temperatureC: nil)
        XCTAssertEqual(unknown.severity, .notTested)
    }

    func testStateAssessment() {
        func a(_ p: Double, ac: Bool, charging: Bool = false, full: Bool = false, v: Double? = nil, n: Double? = nil, confirmed: Bool = true) -> BatteryAssessment {
            BatteryVerdict.assess(percent: p, onAC: ac, charging: charging, full: full, voltage: v, nominal: n, confirmed: confirmed)
        }
        XCTAssertEqual(a(50, ac: true, charging: true).verdict, .charging)
        XCTAssertEqual(a(100, ac: true, full: true).verdict, .full)
        XCTAssertEqual(a(80, ac: true).verdict, .pluggedIdle)
        XCTAssertEqual(a(60, ac: false).verdict, .onBattery)
        XCTAssertEqual(a(9, ac: false).verdict, .onBatteryLow)
        XCTAssertEqual(a(9, ac: false).severity, .warning)
        XCTAssertEqual(a(4, ac: false).severity, .critical)
        // Stuck low while plugged in: needs two readings unless the voltage already proves it.
        XCTAssertEqual(a(3, ac: true, confirmed: false).verdict, .pluggedIdle)
        XCTAssertEqual(a(3, ac: true, confirmed: true).verdict, .notCharging)
        XCTAssertFalse(a(3, ac: true, confirmed: true).healthTrusted)
        XCTAssertEqual(a(3, ac: true, v: 7.0, n: 11.55, confirmed: false).verdict, .notCharging)
        XCTAssertTrue(BatteryVerdict.isVoltageLow(voltage: 8.0, nominal: 11.55))
        XCTAssertFalse(BatteryVerdict.isVoltageLow(voltage: 11.0, nominal: 11.55))
        XCTAssertFalse(BatteryVerdict.isVoltageLow(voltage: 8.0, nominal: nil))
    }

    func testStateFromCoreBatteryState() throws {
        let json = #"{"percent":42,"isCharging":false,"externalConnected":false,"fullyCharged":false}"#
        let b = try JSONDecoder().decode(BatteryState.self, from: Data(json.utf8))
        XCTAssertEqual(BatteryVerdict.state(b).severity, .ok)
    }

    func testRuntimeEstimate() {
        // 70 Wh at 50 % and 7 W = 5 h.
        XCTAssertEqual(BatteryVerdict.runtimeEstimate(percent: 50, watts: 7, fullChargeWh: 70) ?? 0, 5 * 3600, accuracy: 0.1)
        XCTAssertEqual(BatteryVerdict.runtimeEstimate(percent: 100, watts: -10, fullChargeWh: 50) ?? 0, 5 * 3600, accuracy: 0.1, "sign ignored")
        XCTAssertNil(BatteryVerdict.runtimeEstimate(percent: 50, watts: 0.1, fullChargeWh: 70))
        XCTAssertNil(BatteryVerdict.runtimeEstimate(percent: 0, watts: 5, fullChargeWh: 70))
        XCTAssertNil(BatteryVerdict.runtimeEstimate(percent: 50, watts: 5, fullChargeWh: 0))
    }

    func testEnergyCost() {
        // 50 W × 8 h × 30 d = 12 kWh; at 0.25 per kWh = 3.
        XCTAssertEqual(EnergyCost.kWhPerMonth(watts: 50, hoursPerDay: 8), 12, accuracy: 1e-9)
        XCTAssertEqual(EnergyCost.monthly(watts: 50, hoursPerDay: 8, pricePerKWh: 0.25), 3, accuracy: 1e-9)
        XCTAssertEqual(EnergyCost.monthly(watts: -5, hoursPerDay: 8, pricePerKWh: 0.25), 0)
    }

    // MARK: Battery registry parsing

    func testBatteryParserAppleSilicon() {
        let props: [String: Any] = [
            "CurrentCapacity": 81, "MaxCapacity": 100, "AppleRawMaxCapacity": 4300, "AppleRawCurrentCapacity": 3480,
            "DesignCapacity": 4790, "NominalChargeCapacity": 4410, "CycleCount": 312, "DesignCycleCount9C": 1000,
            "Voltage": 12450, "InstantAmperage": NSNumber(value: Int64(-650)), "Temperature": 3010,
            "IsCharging": false, "ExternalConnected": false, "FullyCharged": false, "AvgTimeToEmpty": 420,
            "AdapterDetails": ["Watts": 0],
            "BatteryData": ["CellVoltage": [4150, 4151, 4149]],
            "ManufactureDate": (2023 - 1980) << 9 | 5 << 5 | 17,
            "PowerTelemetryData": ["SystemLoad": 8100],
        ]
        let b = BatteryParser.parse(props)
        XCTAssertNotNil(b)
        guard let b else { return }
        XCTAssertEqual(b.percent, 81)
        XCTAssertEqual(b.fullChargeCapacity, 4300)
        XCTAssertEqual(b.healthPercent ?? 0, 4300.0 / 4790 * 100, accuracy: 0.01)
        XCTAssertEqual(b.amperage ?? 0, -0.65, accuracy: 1e-9)
        XCTAssertEqual(b.watts ?? 0, 12.45 * -0.65, accuracy: 1e-6)
        XCTAssertEqual(b.temperatureC ?? 0, 30.1, accuracy: 1e-9)
        XCTAssertEqual(b.cellVoltages.count, 3)
        XCTAssertEqual(b.nominalVoltage ?? 0, 11.55, accuracy: 1e-9)
        XCTAssertEqual(b.minutesToEmpty, 420)
        XCTAssertEqual(b.designCycleCount, 1000)
        XCTAssertEqual(b.systemLoad ?? 0, 8.1, accuracy: 1e-9)
        XCTAssertNotNil(b.manufactureDate)
        XCTAssertNil(BatteryParser.parse([:]), "no battery = nil, not an empty card")
        XCTAssertNil(BatteryParser.parse(["CurrentCapacity": 50, "MaxCapacity": 100, "BatteryInstalled": false]))
    }

    func testSystemProfilerParsing() {
        let json = """
        {"SPPowerDataType":[{"_name":"spbattery_information","sppower_battery_health_info":{"sppower_battery_cycle_count":312,"sppower_battery_health":"Service Recommended","sppower_battery_health_maximum_capacity":"78%"},"sppower_battery_model_info":{"sppower_battery_serial_number":"F8Y123"}},{"_name":"sppower_ac_charger_information","sppower_ac_charger_watts":"96"}]}
        """
        let p = SystemPowerProfile.parse(Data(json.utf8))
        XCTAssertEqual(p?.maximumCapacityPercent, 78)
        XCTAssertEqual(p?.cycleCount, 312)
        XCTAssertEqual(p?.chargerWatts, 96)
        XCTAssertEqual(p?.serial, "F8Y123")
        XCTAssertEqual(p?.serviceRecommended, true)
    }

    // MARK: Power check

    private func ctx(laptop: Bool = true, uptimeDays: Double = 1, schedule: [ScheduledEvent] = [], condition: String? = nil,
                     adapter: Int? = nil, now: Date = Date()) -> PowerCheckContext {
        PowerCheckContext(isLaptop: laptop, uptime: uptimeDays * 86400, schedule: schedule, condition: condition,
                          recommendedAdapterWatts: adapter, now: now, hidden: [])
    }

    func testPowerCheckAllFine() {
        let s: PowerSettings = [.battery: ["sleep": "1", "powermode": "0", "womp": "0"], .ac: ["sleep": "10"]]
        let f = PowerCheck.evaluate(settings: s, assertions: [], battery: nil, events: [], context: ctx())
        XCTAssertEqual(Set(f.map(\.id)), ["ok-sleep", "ok-mode"])
        XCTAssertEqual(PowerCheck.summary(f), PowerCheck.summary([]))
    }

    func testPowerCheckRules() {
        let s: PowerSettings = [.battery: ["sleep": "0", "powermode": "2", "womp": "1", "powernap": "1"], .ac: ["sleep": "0"]]
        let app = PowerAssertion(pid: 812, process: "zoom.us", type: "PreventUserIdleDisplaySleep", name: "Meeting", preventsDisplaySleep: true, ageSeconds: 7200)
        let shortHold = PowerAssertion(pid: 900, process: "Music", type: "PreventUserIdleSystemSleep", name: "Playing", preventsDisplaySleep: false, ageSeconds: 60)
        let sched = ScheduledEvent(index: 0, type: "wake", date: Date().addingTimeInterval(3600), owner: "com.example.backup", repeating: false, text: "wake")
        let apple = ScheduledEvent(index: 1, type: "wake", date: Date().addingTimeInterval(3600), owner: "com.apple.alarm", repeating: false, text: "wake")
        let f = PowerCheck.evaluate(settings: s, assertions: [app, shortHold], battery: nil, events: [],
                                    context: ctx(uptimeDays: 20, schedule: [sched, apple], condition: "Service Recommended"))
        let ids = Set(f.map(\.id))
        XCTAssertTrue(ids.contains("awake-\(app.id)"))
        XCTAssertFalse(ids.contains("awake-\(shortHold.id)"), "short holds are not findings")
        XCTAssertTrue(ids.contains("sched-\(sched.id)"))
        XCTAssertFalse(ids.contains("sched-\(apple.id)"), "Apple's own maintenance wakes are not offered for cancelling")
        for id in ["never-ac", "never-batt", "high-batt", "restart", "womp-batt", "service"] { XCTAssertTrue(ids.contains(id), id) }
        XCTAssertFalse(ids.contains("ok-sleep"))
        XCTAssertFalse(ids.contains("ok-mode"))
        // Sorted worst first.
        XCTAssertEqual(f.first?.severity, .warning)
        // Fixes are the exact pmset values from SMD Win (1 hour on adapter, 15 min on battery, Automatic).
        XCTAssertEqual(f.first { $0.id == "never-ac" }?.fix, .pmset([PmsetChange(source: .ac, key: "sleep", value: "60")]))
        XCTAssertEqual(f.first { $0.id == "never-batt" }?.fix, .pmset([PmsetChange(source: .battery, key: "sleep", value: "15")]))
        XCTAssertEqual(f.first { $0.id == "high-batt" }?.fix, .pmset([PmsetChange(source: .battery, key: "powermode", value: "0")]))
        XCTAssertEqual(f.first { $0.id == "awake-\(app.id)" }?.fix, .quitApp(pid: 812, name: "zoom.us"))
        XCTAssertTrue(f.first { $0.id == "never-ac" }?.fix?.isSafe ?? false)
        XCTAssertFalse(f.first { $0.id == "restart" }?.fix?.isSafe ?? true)
    }

    func testPowerCheckDesktopIgnoresBatteryRules() {
        let s: PowerSettings = [.ac: ["sleep": "0", "womp": "1"]]
        let f = PowerCheck.evaluate(settings: s, assertions: [], battery: nil, events: [], context: ctx(laptop: false))
        let ids = Set(f.map(\.id))
        XCTAssertTrue(ids.contains("never-ac"))
        XCTAssertFalse(ids.contains("never-batt"))
        XCTAssertFalse(ids.contains("womp-batt"))
    }

    func testSystemProcessIsNotOfferedForQuit() {
        let a = PowerAssertion(pid: 1, process: "backupd", type: "PreventUserIdleSystemSleep", name: "Backup", preventsDisplaySleep: false, ageSeconds: 9000)
        let f = PowerCheck.evaluate(settings: [:], assertions: [a], battery: nil, events: [], context: ctx())
        let finding = f.first { $0.id.hasPrefix("awake-") }
        XCTAssertEqual(finding?.severity, .info)
        XCTAssertNil(finding?.fix)
    }

    func testNightDarkWakes() {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 5, hour: 9))!
        let night = cal.date(from: DateComponents(year: 2026, month: 12, day: 5, hour: 1))!
        var ev: [PowerEvent] = (0..<32).map { PowerEvent(date: night.addingTimeInterval(Double($0) * 300), kind: .darkWake, detail: "rtc/Maintenance") }
        ev.append(PowerEvent(date: night, kind: .darkWake, detail: "lid"))
        let r = PowerCheck.nightDarkWakes(ev, now: now, calendar: cal)
        XCTAssertEqual(r?.0, 33)
        XCTAssertEqual(r?.1, WakeCause.scheduled.rawValue)
        XCTAssertNil(PowerCheck.nightDarkWakes([], now: now, calendar: cal))
    }

    func testWakeCauseClassification() {
        XCTAssertEqual(WakeCause.classify("EC.LidOpen"), .lid)
        XCTAssertEqual(WakeCause.classify("smc.sysState.Wake pwrbtn"), .powerButton)
        XCTAssertEqual(WakeCause.classify("UserActivity Assertion"), .userInput)
        XCTAssertEqual(WakeCause.classify("RTC/Maintenance"), .scheduled)
        XCTAssertEqual(WakeCause.classify("wifibt"), .bluetooth)
        XCTAssertEqual(WakeCause.classify("XHC1"), .usb)
        XCTAssertEqual(WakeCause.classify("something new"), .other)
    }

    // MARK: History

    func testBatteryHistoryTrimming() {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        func s(_ agoHours: Double) -> BatteryHistorySample {
            BatteryHistorySample(date: now.addingTimeInterval(-agoHours * 3600), percent: 50, onAC: false)
        }
        // 100 days old: dropped. 10 days old: 12 samples 5 min apart inside one hour → 1 kept.
        // Recent: every sample kept.
        let tenDays = 240.0 + 0.0
        var list = [s(100 * 24)]
        let hourStart = floor((now.timeIntervalSince1970 - tenDays * 3600) / 3600) * 3600
        for i in 0..<12 { list.append(BatteryHistorySample(date: Date(timeIntervalSince1970: hourStart + Double(i) * 300), percent: 50, onAC: false)) }
        list += [s(2), s(1.9), s(1.8)]
        let out = BatteryHistoryStore.compact(list.shuffled(), now: now)
        XCTAssertEqual(out.count, 1 + 3)
        XCTAssertEqual(out.map(\.date), out.map(\.date).sorted())
        XCTAssertFalse(out.contains { $0.date < now.addingTimeInterval(-90 * 86400) })
    }

    func testBatteryHistoryStorePersists() {
        let url = AppPaths.file("battery-history-test.json")
        let store = BatteryHistoryStore(url: url)
        store.append(BatteryHistorySample(date: Date(), percent: 40, onAC: true))
        XCTAssertEqual(BatteryHistoryStore(url: url).all.count, 1)
    }

    func testDischargeStretches() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let samples = [
            ChargeSample(date: t0, percent: 100, onAC: false),
            ChargeSample(date: t0.addingTimeInterval(3600), percent: 90, onAC: false),
            ChargeSample(date: t0.addingTimeInterval(7200), percent: 80, onAC: false),
            ChargeSample(date: t0.addingTimeInterval(7300), percent: 80, onAC: true),
            ChargeSample(date: t0.addingTimeInterval(9000), percent: 95, onAC: false),
            ChargeSample(date: t0.addingTimeInterval(9600), percent: 94, onAC: false),   // too short and too small
        ]
        let s = BatteryUsage.dischargeStretches(samples)
        XCTAssertEqual(s.count, 1)
        XCTAssertEqual(s[0].fromPercent, 100)
        XCTAssertEqual(s[0].toPercent, 80)
        XCTAssertEqual(s[0].percentPerHour, 10, accuracy: 1e-9)
        XCTAssertEqual(BatteryUsage.averageRate(s) ?? 0, 10, accuracy: 1e-9)
        XCTAssertNil(BatteryUsage.averageRate([]))
    }

    func testTimelineAndMerge() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let events = [
            PowerEvent(date: t0, kind: .start, detail: ""),
            PowerEvent(date: t0.addingTimeInterval(60), kind: .start, detail: "Start from cold boot"),   // same start, other source
            PowerEvent(date: t0.addingTimeInterval(3600), kind: .sleep, detail: "Idle Sleep"),
            PowerEvent(date: t0.addingTimeInterval(7200), kind: .wake, detail: "lid"),
            PowerEvent(date: t0.addingTimeInterval(9000), kind: .unexpectedShutdown, detail: "cause:0", unexpected: true),
        ]
        let merged = PowerTimeline.merge([events, [events[2]]], now: t0.addingTimeInterval(10000))
        XCTAssertEqual(merged.count, 4, "duplicate id and the second start collapse")
        XCTAssertEqual(merged[0].detail, "Start from cold boot", "the one with more detail wins")
        let running = PowerTimeline.runningSeconds(events: merged, from: t0, to: t0.addingTimeInterval(9000), now: t0.addingTimeInterval(20000))
        XCTAssertEqual(running, 3540 + 1800, accuracy: 1, "running from the kept start (t0+60) to sleep, then wake to the crash")
        XCTAssertEqual(PowerTimeline.unexpectedCount(merged, since: t0), 1)
        XCTAssertEqual(PowerTimeline.stateAfter(PowerEvent(date: t0, kind: .darkWake, detail: "")), nil)
    }

    func testCSVExport() {
        let csv = PowerHistoryLoader.csv([PowerEvent(date: Date(timeIntervalSince1970: 0), kind: .shutdown, detail: "cause:5")])
        let lines = csv.split(separator: "\n")
        XCTAssertEqual(lines.count, 2)
        XCTAssertTrue(lines[0].hasPrefix("date,event"))
    }

    // MARK: Apps using the battery

    func testEnergyImpactRanking() {
        let prev: [Int32: UInt64] = [1: 1_000_000_000, 2: 0, 3: 5_000_000_000, 4: 100]
        let cur: [EnergyImpact.EnergySample] = [
            .init(pid: 1, name: "Safari", path: "/Applications/Safari.app/Contents/MacOS/Safari", energyNJ: 21_000_000_000),
            .init(pid: 2, name: "Safari Web Content", path: "/Applications/Safari.app/Contents/XPCServices/x.xpc/Contents/MacOS/x", energyNJ: 10_000_000_000),
            .init(pid: 3, name: "zoom", path: "/usr/local/bin/zoom", energyNJ: 15_000_000_000),
            .init(pid: 4, name: "idle", path: "/usr/bin/idle", energyNJ: 101),
            .init(pid: 5, name: "new", path: "/usr/bin/new", energyNJ: 99_000_000_000),   // no earlier sample: skipped
        ]
        let r = EnergyImpact.rank(previous: prev, current: cur, interval: 10)
        XCTAssertEqual(r.first?.name, "Safari")
        XCTAssertEqual(r.first?.watts ?? 0, 3.0, accuracy: 1e-9)   // (20 + 10) J / 10 s
        XCTAssertEqual(r.first?.pids.sorted(), [1, 2])
        XCTAssertEqual(r.map(\.name), ["Safari", "zoom"])
        XCTAssertTrue(EnergyImpact.rank(previous: prev, current: cur, interval: 0).isEmpty)
    }

    // MARK: Layout

    func testLayoutDesktopVsLaptop() {
        let desk = PowerLayout.sections(isLaptop: false, tab: .battery)
        XCTAssertFalse(desk.contains(.battery))
        XCTAssertFalse(desk.contains(.health))
        XCTAssertFalse(desk.contains(.lowPower))
        XCTAssertEqual(Array(desk.prefix(3)), [.noBattery, .powerNow, .energyMode], "desktop leads with power now and energy mode")
        XCTAssertEqual(PowerLayout.sections(isLaptop: true, tab: .battery).first, .battery)
        XCTAssertTrue(PowerLayout.sections(isLaptop: true, tab: .powerSleep).contains(.energyMode))
        XCTAssertEqual(PowerLayout.target("battery", isLaptop: true)?.section, .battery)
        XCTAssertEqual(PowerLayout.target("battery", isLaptop: false)?.section, .noBattery)
        XCTAssertEqual(PowerLayout.target("history", isLaptop: true)?.section, .recent)
        XCTAssertNil(PowerLayout.target("nonsense", isLaptop: true))
        XCTAssertNil(PowerLayout.batteryBadge(percent: nil, health: 90))
    }

    // MARK: Journal record of a pmset change (fake runner, nothing executed)

    @MainActor
    func testPmsetApplyJournalsOriginalAndValue() async {
        let fake = FakePowerShell(before: "2", after: "5")
        let journal = ChangeJournal(url: AppPaths.file("journal-test-\(UUID().uuidString).json"))
        let (oldShell, oldJournal, oldActivity) = (PowerEnvironment.shell, PowerEnvironment.journal, PowerEnvironment.activity)
        PowerEnvironment.shell = fake; PowerEnvironment.journal = journal; PowerEnvironment.activity = nil
        defer { PowerEnvironment.shell = oldShell; PowerEnvironment.journal = oldJournal; PowerEnvironment.activity = oldActivity }

        let change = PmsetChange(source: .battery, key: "displaysleep", value: "5")
        let r = await Pmset.apply([change], title: "Turn display off after", temporary: true)
        XCTAssertEqual(r, .applied)
        XCTAssertEqual(fake.adminScripts, [change.command])
        let rec = journal.record(forKey: "power.pmset.battery.displaysleep")
        XCTAssertEqual(rec?.module, "power")
        XCTAssertEqual(rec?.kind, Pmset.journalKind)
        XCTAssertEqual(rec?.original, .string("2"))
        XCTAssertEqual(rec?.applied, .string("5"))
        XCTAssertEqual(rec?.temporary, true)
        XCTAssertEqual(rec?.needsAdmin, true)
        XCTAssertEqual(rec?.detail, change.command)
        // Revert puts back the exact original value.
        if let rec { XCTAssertEqual(Pmset.revertScript(for: [rec]), PmsetChange(source: .battery, key: "displaysleep", value: "2").command) }
    }

    @MainActor
    func testPmsetApplyCancelledLeavesNoRecord() async {
        let fake = FakePowerShell(before: "2", after: "5", cancel: true)
        let journal = ChangeJournal(url: AppPaths.file("journal-test-\(UUID().uuidString).json"))
        let (oldShell, oldJournal, oldActivity) = (PowerEnvironment.shell, PowerEnvironment.journal, PowerEnvironment.activity)
        PowerEnvironment.shell = fake; PowerEnvironment.journal = journal; PowerEnvironment.activity = nil
        defer { PowerEnvironment.shell = oldShell; PowerEnvironment.journal = oldJournal; PowerEnvironment.activity = oldActivity }

        let r = await Pmset.apply([PmsetChange(source: .battery, key: "displaysleep", value: "5")], title: "T")
        XCTAssertEqual(r, .cancelled)
        XCTAssertNil(journal.record(forKey: "power.pmset.battery.displaysleep"), "cancelled prompt: control returns to the real value, nothing to undo")
    }
}
