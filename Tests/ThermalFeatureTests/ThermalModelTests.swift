import XCTest
import CheckupCore
@testable import ThermalFeature

private func decode<T: Decodable>(_ json: String) -> T { try! JSONDecoder().decode(T.self, from: Data(json.utf8)) }
private func cluster(_ kind: CoreKind, mhz: Double, active: Double) -> ClusterFrequency {
    decode(#"{"kind":"\#(kind.rawValue)","mhz":\#(mhz),"activeRatio":\#(active),"maxMHz":4056,"fastestCoreMHz":\#(mhz)}"#)
}
private func core(_ channel: String, mhz: Double, active: Double) -> CoreFrequency {
    decode(#"{"channel":"\#(channel)","kind":"performance","mhz":\#(mhz),"activeRatio":\#(active)}"#)
}
private func fan(_ index: Int, rpm: Double, min: Double?, max: Double?) -> FanReading {
    let lo = min.map { "\($0)" } ?? "null", hi = max.map { "\($0)" } ?? "null"
    return decode(#"{"index":\#(index),"rpm":\#(rpm),"minRPM":\#(lo),"maxRPM":\#(hi)}"#)
}

private func snap(load: Double, pMHz: Double, temp: Double = 70, pressure: ThermalPressure = .nominal,
                  lowPower: Bool = false, battery: Bool = false) -> SensorSnapshot {
    var s = SensorSnapshot()
    s.cpuLoad = load
    s.pClusterLoad = load
    s.cpuTemp = temp
    s.thermalPressure = pressure
    s.lowPowerMode = lowPower
    s.onBattery = battery
    s.clusters = [cluster(.performance, mhz: pMHz, active: load / 100)]
    return s
}

final class ThrottleDetectorTests: XCTestCase {
    override class func setUp() { TestSupport.useTemporaryDataFolder() }
    let limits = ThermalLimits.resolve(manual: nil)

    func testNoThrottleAtSteadyFrequency() {
        let samples = (0..<10).map { _ in snap(load: 100, pMHz: 3500) }
        XCTAssertNil(ThrottleDetector.evaluate(samples: samples, underLoad: true, speedLimit: nil, hasFans: true, limits: limits))
        XCTAssertEqual(ThrottleDetector.throttledPercent(samples: samples), 0)
        XCTAssertNil(ThrottleDetector.evaluate(samples: [], underLoad: false))
    }

    func testHotFrequencyDropIsThermal() {
        let samples = (0..<5).map { _ in snap(load: 100, pMHz: 3500) } + (0..<5).map { _ in snap(load: 100, pMHz: 2500, temp: 99) }
        let f = ThrottleDetector.evaluate(samples: samples, underLoad: true, speedLimit: nil, hasFans: true, limits: limits)
        XCTAssertEqual(f?.kind, .thermal)
        XCTAssertEqual(f?.severity, .warning)
        XCTAssertEqual(f?.fromMHz, 3500)
        XCTAssertEqual(f?.toMHz ?? 0, 2500, accuracy: 0.1)
        XCTAssertEqual(ThrottleDetector.throttledPercent(samples: samples), 50, accuracy: 0.01)
        XCTAssertEqual(ThrottleDetector.mainReason(samples: samples, limits: limits), .thermal)
    }

    func testFanlessDrop() {
        let samples = (0..<5).map { _ in snap(load: 100, pMHz: 3500) } + (0..<5).map { _ in snap(load: 100, pMHz: 2500, temp: 99) }
        XCTAssertEqual(ThrottleDetector.evaluate(samples: samples, underLoad: true, speedLimit: nil, hasFans: false, limits: limits)?.kind, .fanless)
    }

    func testCoolDropIsPowerLimit() {
        let samples = (0..<5).map { _ in snap(load: 100, pMHz: 3500) } + (0..<5).map { _ in snap(load: 100, pMHz: 2800) }
        let f = ThrottleDetector.evaluate(samples: samples, underLoad: true, speedLimit: nil, hasFans: true, limits: limits)
        XCTAssertEqual(f?.kind, .powerLimit)
        XCTAssertEqual(f?.severity, .info)
        XCTAssertEqual(ThrottleDetector.mainReason(samples: samples, limits: limits), .powerLimit)
    }

    func testBatteryAndLowPower() {
        let bat = (0..<5).map { _ in snap(load: 100, pMHz: 3500) } + (0..<5).map { _ in snap(load: 100, pMHz: 2000, battery: true) }
        XCTAssertEqual(ThrottleDetector.evaluate(samples: bat, underLoad: true, speedLimit: nil, hasFans: true, limits: limits)?.kind, .battery)
        let low = [snap(load: 100, pMHz: 2000, lowPower: true)]
        XCTAssertEqual(ThrottleDetector.evaluate(samples: low, underLoad: true, speedLimit: nil, hasFans: true, limits: limits)?.kind, .lowPower)
        XCTAssertNil(ThrottleDetector.evaluate(samples: low, underLoad: false, speedLimit: nil, hasFans: true, limits: limits))
    }

    func testPressureAndSpeedLimit() {
        let p = [snap(load: 20, pMHz: 1000, pressure: .critical)]
        let f = ThrottleDetector.evaluate(samples: p, underLoad: false, speedLimit: nil, hasFans: true, limits: limits)
        XCTAssertEqual(f?.kind, .thermal)
        XCTAssertEqual(f?.severity, .critical)
        let lim = ThrottleDetector.evaluate(samples: [snap(load: 20, pMHz: 1000)], underLoad: false, speedLimit: 70, hasFans: true, limits: limits)
        XCTAssertEqual(lim?.kind, .thermal)
        XCTAssertTrue(lim?.explanation.contains("70") ?? false)
    }

    func testIdleSamplesDoNotCountAsDrop() {
        let samples = (0..<5).map { _ in snap(load: 100, pMHz: 3500) } + (0..<5).map { _ in snap(load: 10, pMHz: 1000) }
        XCTAssertNil(ThrottleDetector.frequencyDrop(samples: samples))
    }

    func testPmsetThermParse() {
        let none = PmsetTherm.parse("Note: No thermal warning level has been recorded\nNote: No performance warning level has been recorded\nNote: No CPU power status has been recorded\n")
        XCTAssertEqual(none, PmsetTherm())
        let text = """
        Thermal warning level set to 2.
        Performance warning level set to 1.
        CPU Power notify
        \tCPU_Scheduler_Limit \t= 100
        \tCPU_Available_CPUs \t= 10
        \tCPU_Speed_Limit \t= 72
        """
        let t = PmsetTherm.parse(text)
        XCTAssertEqual(t.speedLimit, 72)
        XCTAssertEqual(t.schedulerLimit, 100)
        XCTAssertEqual(t.availableCPUs, 10)
        XCTAssertEqual(t.thermalWarningLevel, 2)
        XCTAssertEqual(t.performanceWarningLevel, 1)
    }
}

final class EnergyModeTests: XCTestCase {
    override class func setUp() { TestSupport.useTemporaryDataFolder() }

    let laptop = """
    Battery Power:
     Sleep On Power Button 1
     lowpowermode         0
     standby              1
     powermode            0
     ttyskeepawake        1
     hibernatemode        3
    AC Power:
     Sleep On Power Button 1
     lowpowermode         0
     standby              1
     powermode            2
     ttyskeepawake        1
     hibernatemode        3
    """

    let desktopOld = """
    AC Power:
     sleep                1
     lowpowermode         1
     disksleep            10
    """

    func testParseLaptop() {
        let m = EnergyMode.parse(pmsetCustom: laptop)
        XCTAssertEqual(m["AC Power"], .highPower)
        XCTAssertEqual(m["Battery Power"], .automatic)
        XCTAssertTrue(EnergyMode.usesPowerModeKey(custom: laptop))
    }

    func testParseLowPowerKeyOnly() {
        let m = EnergyMode.parse(pmsetCustom: desktopOld)
        XCTAssertEqual(m["AC Power"], .lowPower)
        XCTAssertNil(m["Battery Power"])
        XCTAssertFalse(EnergyMode.usesPowerModeKey(custom: desktopOld))
    }

    func testSupportsHighPower() {
        XCTAssertTrue(EnergyMode.parseSupportsHighPower(cap: "Capabilities for AC Power:\n displaysleep\n lowpowermode\n highpowermode\n"))
        XCTAssertFalse(EnergyMode.parseSupportsHighPower(cap: "Capabilities for AC Power:\n displaysleep\n lowpowermode\n"))
    }

    func testCommand() {
        let a = EnergyMode.command(.lowPower, source: "Battery Power", usesPowerMode: true)
        XCTAssertTrue(a.contains("-b") && a.contains("'powermode'") && a.hasSuffix("1'"), a)
        let b = EnergyMode.command(.automatic, source: "AC Power", usesPowerMode: false)
        XCTAssertTrue(b.contains("-c") && b.contains("lowpowermode") && b.hasSuffix("0'"), b)
    }

    func testTemporaryRestoreScript() {
        let energy = ChangeRecord(key: "thermal-stress.energy-mode.ac", module: ThermalModule.id, kind: EnergyMode.journalKind, title: "t",
                                  original: .object(["source": .string("AC Power"), "mode": .number(0)]),
                                  applied: .object(["source": .string("AC Power"), "mode": .number(2)]), temporary: true)
        let fan = ChangeRecord(key: "thermal-stress.fan.mode", module: ThermalModule.id, kind: "thermal-stress.fan", title: "f",
                               original: .null, applied: .null, temporary: true)
        let permanent = ChangeRecord(key: "thermal-stress.energy-mode.battery", module: ThermalModule.id, kind: EnergyMode.journalKind, title: "p",
                                     original: .object(["source": .string("Battery Power"), "mode": .number(1)]),
                                     applied: .object(["source": .string("Battery Power"), "mode": .number(0)]), temporary: false)
        let script = TemporaryRestore.script(for: [energy, fan, permanent], customText: laptop)
        XCTAssertNotNil(script)
        XCTAssertTrue(script!.contains("auto"), script!)
        XCTAssertTrue(script!.contains("-c"), script!)
        XCTAssertFalse(script!.contains("-b"), "permanent record must not be restored")
        // Already back at the original mode: nothing to do for energy.
        let back = laptop.replacingOccurrences(of: "powermode            2", with: "powermode            0")
        XCTAssertNil(TemporaryRestore.script(for: [energy], customText: back))
        XCTAssertNil(TemporaryRestore.script(for: [], customText: laptop))
    }
}

final class FanTests: XCTestCase {
    override class func setUp() { TestSupport.useTemporaryDataFolder() }

    func testRPM() {
        XCTAssertEqual(FanController.rpm(for: 0, min: 1200, max: 6000), 1200)
        XCTAssertEqual(FanController.rpm(for: 1, min: 1200, max: 6000), 6000)
        XCTAssertEqual(FanController.rpm(for: 0.5, min: 1200, max: 6000), 3600)
        XCTAssertEqual(FanController.rpm(for: 2, min: 1200, max: 6000), 6000)
        XCTAssertEqual(FanController.rpm(for: -1, min: 1200, max: 6000), 1200)
        XCTAssertEqual(FanController.rpm(for: .nan, min: 1200, max: 6000), 1200)
    }

    func testHelperCalls() {
        let fans = [fan(0, rpm: 0, min: 1000, max: 5000), fan(1, rpm: 0, min: nil, max: nil)]
        XCTAssertEqual(FanController.helperCalls(for: .automatic, fans: fans), [["fan", "auto"]])
        XCTAssertEqual(FanController.helperCalls(for: .maximum, fans: fans), [["fan", "set", "0", "5000"]])
        XCTAssertEqual(FanController.helperCalls(for: .custom([0: 0.25]), fans: fans), [["fan", "set", "0", "2000"]])
    }

    func testHelperParse() {
        XCTAssertEqual(FanHelper.parse(["fan", "auto"]), .auto)
        XCTAssertEqual(FanHelper.parse(["fan", "set", "1", "3200"]), .set(index: 1, rpm: 3200))
        XCTAssertNil(FanHelper.parse(["fan", "set", "-1", "3200"]))
        XCTAssertNil(FanHelper.parse(["fan", "set", "0", "abc"]))
        XCTAssertNil(FanHelper.parse(["fan", "set", "0", "50000"]))
        XCTAssertNil(FanHelper.parse(["fan", "auto", "x"]))
        XCTAssertNil(FanHelper.parse(["rm", "-rf"]))
        XCTAssertNil(FanHelper.parse([]))
    }

    func testEncode() {
        let f = FanHelper.encode(2500, type: "flt ")!
        XCTAssertEqual(f.count, 4)
        let bits = UInt32(f[0]) | UInt32(f[1]) << 8 | UInt32(f[2]) << 16 | UInt32(f[3]) << 24
        XCTAssertEqual(Float(bitPattern: bits), 2500)
        XCTAssertEqual(FanHelper.encode(1, type: "ui8 "), [1])
        XCTAssertEqual(FanHelper.encode(1, type: "flag"), [1])
        XCTAssertEqual(FanHelper.encode(0x1234, type: "ui16"), [0x12, 0x34])
        XCTAssertEqual(FanHelper.encode(1000, type: "fpe2"), [0x0F, 0xA0])
        XCTAssertNil(FanHelper.encode(1, type: "sp78"))
    }
}

final class SensorTableTests: XCTestCase {
    override class func setUp() { TestSupport.useTemporaryDataFolder() }

    private func snapshot() -> SensorSnapshot {
        var s = SensorSnapshot()
        s.cpuLoad = 40
        s.cpuTemp = 60
        s.temperatures = [TemperatureReading(name: "PMU tdie10", celsius: 61, group: .cpuPerformance),
                          TemperatureReading(name: "PMU tdie2", celsius: 59, group: .cpuPerformance),
                          TemperatureReading(name: "bogus", celsius: -40, group: .other)]
        s.cores = [core("PCPU0", mhz: 3200, active: 0.5),
                   core("PCPU1", mhz: 0, active: 0)]
        s.fans = [fan(0, rpm: 2000, min: 1200, max: 6000)]
        return s
    }

    func testRowsAndGrouping() {
        var extras = SensorExtras()
        extras.processCount = 500
        extras.electrical = [(key: "VD0R", value: 20.1), (key: "ID0R", value: 0), (key: "XXXX", value: 5)]
        let rows = SensorTableModel.rows(from: snapshot(), extras: extras)
        let ids = Set(rows.map(\.id))
        XCTAssertTrue(ids.contains("core:PCPU0"))
        XCTAssertFalse(ids.contains("core:PCPU1"), "idle core not shown as 0 GHz")
        XCTAssertFalse(ids.contains("temp:bogus"))
        XCTAssertTrue(ids.contains("smc:VD0R"))
        XCTAssertFalse(ids.contains("smc:ID0R"), "implausible electrical value hidden")
        XCTAssertFalse(ids.contains("smc:XXXX"))
        XCTAssertTrue(ids.contains("proc:count"))
        XCTAssertFalse(ids.contains("gpu:temp"))

        let grouped = SensorTableModel.grouped(rows)
        XCTAssertEqual(grouped.first?.group, .cpuPerformance)
        let pNames = grouped.first { $0.group == .cpuPerformance }!.rows.filter { $0.nameKey == nil }.map(\.nameFallback)
        XCTAssertEqual(pNames, ["PMU tdie2", "PMU tdie10"])
        let order = grouped.map(\.group)
        XCTAssertEqual(order, order.sorted { SensorGroup.allCases.firstIndex(of: $0)! < SensorGroup.allCases.firstIndex(of: $1)! })
    }

    func testTrackerMinMaxAvgAndReset() {
        var t = SensorStatsTracker()
        func row(_ v: Double) -> SensorRow { SensorRow(id: "x", group: .cpuOther, nameKey: nil, nameFallback: "x", value: v, unit: .celsius) }
        t.record([row(50)]); t.record([row(70)]); t.record([row(60)])
        let s = t.stats("x")!
        XCTAssertEqual(s.min, 50); XCTAssertEqual(s.max, 70); XCTAssertEqual(s.average, 60, accuracy: 1e-9); XCTAssertEqual(s.last, 60)
        t.record([])
        XCTAssertEqual(t.history("x", last: 10).count, 4)
        XCTAssertNil(t.history("x", last: 10).last!)
        let d = Date()
        t.reset(at: d)
        XCTAssertNil(t.stats("x"))
        XCTAssertEqual(t.resetDate, d)
        t.record([row(80)])
        XCTAssertEqual(t.stats("x")?.min, 80)
    }

    func testMyChartsToggle() {
        var r = MyChartsModel.toggle("a", list: [], showing: false)
        XCTAssertEqual(r.list, ["a"]); XCTAssertTrue(r.showing)
        r = MyChartsModel.toggle("a", list: ["a", "b"], showing: false)
        XCTAssertEqual(r.list, ["a", "b"], "first click from cards only shows the charts")
        r = MyChartsModel.toggle("a", list: ["a", "b"], showing: true)
        XCTAssertEqual(r.list, ["b"])
        r = MyChartsModel.toggle("e", list: ["a", "b", "c", "d"], showing: true)
        XCTAssertEqual(r.list, ["b", "c", "d", "e"], "oldest leaves when all 4 slots are used")
    }

    func testFrequencyFraction() {
        XCTAssertEqual(FrequencyBars.fraction(core: core("P0", mhz: 2000, active: 1), clusterMax: 4000) ?? -1, 0.5, accuracy: 1e-9)
    }

    func testTopProcessesParse() {
        let text = """
          PID  %CPU COMM
            1   0.3 launchd
          812  98,5 stress
        bogus line
        """
        let m = TopProcesses.parsePS(text)
        XCTAssertEqual(m[1], 0.3)
        XCTAssertEqual(m[812], 98.5)
        XCTAssertEqual(m.count, 2)
    }

    func testAccessStatus() {
        typealias C = SensorAccessCard
        XCTAssertEqual(C.status(safeMode: false, hidSensors: 0, ioReport: false, smc: false, sampled: false), .active)
        XCTAssertEqual(C.status(safeMode: false, hidSensors: 0, ioReport: false, smc: false, sampled: true), .unavailable)
        XCTAssertEqual(C.status(safeMode: false, hidSensors: 20, ioReport: true, smc: true, sampled: true), .active)
        XCTAssertEqual(C.status(safeMode: false, hidSensors: 20, ioReport: true, smc: false, sampled: true), .partial)
        XCTAssertEqual(C.status(safeMode: true, hidSensors: 20, ioReport: true, smc: true, sampled: true), .safeMode)
    }
}

final class ThermalHealthTests: XCTestCase {
    override class func setUp() { TestSupport.useTemporaryDataFolder() }
    let lim = ThermalLimits.resolve(manual: nil)

    func testTemperatureCheck() {
        XCTAssertEqual(ThermalHealth.temperatureCheck(nil, cpu: lim, gpu: lim).severity, .notTested)
        var s = SensorSnapshot()
        s.cpuTemp = 55
        XCTAssertEqual(ThermalHealth.temperatureCheck(s, cpu: lim, gpu: lim).severity, .ok)
        s.cpuTemp = 97
        XCTAssertEqual(ThermalHealth.temperatureCheck(s, cpu: lim, gpu: lim).severity, .warning)
        s.cpuTemp = 55; s.thermalPressure = .critical
        XCTAssertEqual(ThermalHealth.temperatureCheck(s, cpu: lim, gpu: lim).severity, .critical)
    }

    func testStressCheck() {
        let now = Date()
        XCTAssertEqual(ThermalHealth.stressCheck(nil, now: now).severity, .notTested)
        let old = TestRecord(kind: "cpu-stress", date: now.addingTimeInterval(-100 * 86_400), durationSeconds: 600, passed: true)
        XCTAssertEqual(ThermalHealth.stressCheck(old, now: now).severity, .notTested)
        let ok = TestRecord(kind: "cpu-stress", date: now.addingTimeInterval(-86_400), durationSeconds: 600, passed: true)
        let r = ThermalHealth.stressCheck(ok, now: now)
        XCTAssertEqual(r.severity, .ok); XCTAssertNil(r.tag)
        let aging = TestRecord(kind: "cpu-stress", date: now.addingTimeInterval(-40 * 86_400), durationSeconds: 600, passed: true)
        XCTAssertNotNil(ThermalHealth.stressCheck(aging, now: now).tag)
        let bad = TestRecord(kind: "cpu-stress", date: now, durationSeconds: 600, passed: false, integrityErrors: 3)
        XCTAssertEqual(ThermalHealth.stressCheck(bad, now: now).severity, .critical)
        var safety = ok; safety.note = "stopped-for-safety"
        XCTAssertEqual(ThermalHealth.stressCheck(safety, now: now).severity, .warning)
        var throttled = ok; throttled.throttledPercent = 40
        XCTAssertEqual(ThermalHealth.stressCheck(throttled, now: now).severity, .warning)
    }

    func testFanCheck() {
        XCTAssertEqual(ThermalHealth.fanCheck(nil, hasFans: true, limits: lim).severity, .notTested)
        var s = SensorSnapshot()
        XCTAssertEqual(ThermalHealth.fanCheck(s, hasFans: false, limits: lim).severity, .ok)
        XCTAssertEqual(ThermalHealth.fanCheck(s, hasFans: true, limits: lim).severity, .notTested)
        s.fans = [fan(0, rpm: 0, min: 1200, max: 6000)]
        s.cpuTemp = 50
        XCTAssertEqual(ThermalHealth.fanCheck(s, hasFans: true, limits: lim).severity, .ok, "stopped fan on a cool Mac is normal")
        s.cpuTemp = 99
        XCTAssertEqual(ThermalHealth.fanCheck(s, hasFans: true, limits: lim).severity, .warning)
    }
}
