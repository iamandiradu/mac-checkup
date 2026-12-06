import XCTest
@testable import CheckupCore

final class CoreLogicTests: XCTestCase {
    override class func setUp() { TestSupport.useTemporaryDataFolder() }

    func testRingBuffer() {
        var b = RingBuffer<Int>(capacity: 3)
        XCTAssertEqual(b.elements, [])
        [1, 2, 3, 4, 5].forEach { b.append($0) }
        XCTAssertEqual(b.elements, [3, 4, 5])
        XCTAssertEqual(b.suffix(2), [4, 5])
        XCTAssertEqual(b.last, 5)
        b.removeAll()
        XCTAssertEqual(b.count, 0)
    }

    func testChartScale() {
        XCTAssertEqual(ChartScale.niceMax(730), 1000)
        XCTAssertEqual(ChartScale.niceMax(3, floor: 500), 500)
        let r = ChartScale.temperatureRange(min: 41, max: 44)
        XCTAssertEqual(r.lowerBound.truncatingRemainder(dividingBy: 5), 0)
        XCTAssertGreaterThanOrEqual(r.upperBound - r.lowerBound, 10)
        XCTAssertLessThanOrEqual(r.lowerBound, 39)
        XCTAssertGreaterThanOrEqual(r.upperBound, 46)
        var steady = ChartScale.SteadyRange()
        let t0 = Date()
        let wide = steady.update(min: 40, max: 90, now: t0)
        XCTAssertEqual(steady.update(min: 40, max: 50, now: t0.addingTimeInterval(5)), wide, "does not shrink early")
        XCTAssertNotEqual(steady.update(min: 40, max: 50, now: t0.addingTimeInterval(30)), wide, "shrinks after the delay")
        XCTAssertEqual(ChartScale.bucketMax([1, 5, 2, nil, 9, 3], maxPoints: 3), [5, 2, 9])
    }

    func testDVFSParsing() {
        var data = Data()
        for (f, v) in [(600_000_000, 1), (0, 0), (3_204_000_000, 2)] as [(UInt32, UInt32)] {
            withUnsafeBytes(of: f.littleEndian) { data.append(contentsOf: $0) }
            withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) }
        }
        XCTAssertEqual(DVFSTables.parse(data), [600, 3204])
        XCTAssertEqual(DVFSTables.normalizeToMHz(4_512_000), 4512, "kHz tables (M4)")
        XCTAssertEqual(DVFSTables.normalizeToMHz(2400), 2400)
    }

    func testPrivilegedHelperDispatch() {
        XCTAssertNil(PrivilegedHelper.parse(["/x/MacCheckup"]))
        XCTAssertNil(PrivilegedHelper.parse(["/x/MacCheckup", "--other", "a"]))
        let call = PrivilegedHelper.parse(["/x/MacCheckup", "--helper", "m1", "fan", "set", "0"])!
        XCTAssertEqual(call.module, "m1"); XCTAssertEqual(call.arguments, ["fan", "set", "0"])
        var m = ModuleDescriptor(id: "m1")
        m.helperMain = { $0 == ["fan", "set", "0"] ? 0 : 2 }
        XCTAssertEqual(PrivilegedHelper.dispatch(call, modules: [m]), 0)
        XCTAssertEqual(PrivilegedHelper.dispatch((module: "nope", arguments: []), modules: [m]), 64)
        XCTAssertTrue(PrivilegedHelper.command(module: "m1", arguments: ["a b"]).contains("'a b'"))
    }

    func testIOReportEnergyFallbacks() {
        let dvfs = DVFSTables()
        func e(_ name: String, _ unit: String, _ v: Int64) -> IOReportChannel {
            IOReportChannel(group: "Energy Model", subgroup: "", name: name, unit: unit, value: v, states: [])
        }
        // Zero CPU total + cluster channels: cluster sum wins; "GPU" must not be added to "GPU Energy";
        // per-core detail channels (ECPUDTL..) are ignored.
        let a = IOReportSampler.interpret([
            e("CPU Energy", "mJ", 0), e("EACC_CPU", "mJ", 1000), e("PACC0_CPU", "mJ", 2000), e("PACC1_CPU", "mJ", 1000),
            e("ECPUDTL00", "mJ", 999), e("GPU Energy", "nJ", 1_000_000_000), e("GPU", "mJ", 1000), e("GPU SRAM", "mJ", 500),
            e("ANE", "mJ", 500), e("DRAM", "mJ", 250),
        ], interval: 1, dvfs: dvfs)
        XCTAssertEqual(a.cpuPower!, 4.0, accuracy: 1e-9)
        XCTAssertEqual(a.gpuPower!, 1.0, accuracy: 1e-9)
        XCTAssertEqual(a.anePower!, 0.5, accuracy: 1e-9)
        XCTAssertEqual(a.dramPower!, 0.25, accuracy: 1e-9)
        // Everything zero: CPU power is unknown, not 0 W. Coarse GPU used when the fine one is missing.
        let b = IOReportSampler.interpret([e("CPU Energy", "mJ", 0), e("EACC_CPU", "mJ", 0), e("GPU", "mJ", 3000)], interval: 2, dvfs: dvfs)
        XCTAssertNil(b.cpuPower)
        XCTAssertEqual(b.gpuPower!, 1.5, accuracy: 1e-9)
    }

    func testIOReportInterpretation() {
        var dvfs = DVFSTables()
        dvfs.efficiency = [600, 1200]; dvfs.performance = [1000, 2000, 3000]; dvfs.gpu = [400, 800]
        dvfs.all = [dvfs.efficiency, dvfs.performance]
        let channels = [
            IOReportChannel(group: "Energy Model", subgroup: "", name: "CPU Energy", unit: "mJ", value: 5000, states: []),
            IOReportChannel(group: "Energy Model", subgroup: "", name: "GPU Energy", unit: "nJ", value: 2_000_000_000, states: []),
            IOReportChannel(group: "CPU Stats", subgroup: "CPU Core Performance States", name: "ECPU0", unit: "", value: nil,
                            states: [("IDLE", 50), ("V0", 25), ("V1", 25)]),
            IOReportChannel(group: "CPU Stats", subgroup: "CPU Core Performance States", name: "PCPU0", unit: "", value: nil,
                            states: [("IDLE", 100), ("DOWN", 0), ("V0", 0), ("V1", 0), ("V2", 0)]),
            IOReportChannel(group: "CPU Stats", subgroup: "CPU Core Performance States", name: "PCPU1", unit: "", value: nil,
                            states: [("IDLE", 0), ("V0", 0), ("V1", 0), ("V2", 100)]),
            IOReportChannel(group: "GPU Stats", subgroup: "GPU Performance States", name: "GPUPH", unit: "", value: nil,
                            states: [("OFF", 75), ("P1", 0), ("P2", 25)]),
        ]
        let r = IOReportSampler.interpret(channels, interval: 2, dvfs: dvfs)
        XCTAssertEqual(r.cpuPower!, 2.5, accuracy: 1e-9)
        XCTAssertEqual(r.gpuPower!, 1.0, accuracy: 1e-9)
        let e = r.clusters.first { $0.kind == .efficiency }!
        XCTAssertEqual(e.mhz, 900, accuracy: 1e-9)
        XCTAssertEqual(e.activeRatio, 0.5, accuracy: 1e-9)
        let p = r.clusters.first { $0.kind == .performance }!
        XCTAssertEqual(p.mhz, 3000, accuracy: 1e-9, "idle core does not pull the average down")
        XCTAssertEqual(p.activeRatio, 0.5, accuracy: 1e-9)
        XCTAssertEqual(r.gpuMHz!, 800, accuracy: 1e-9)
        XCTAssertEqual(r.gpuActiveRatio!, 0.25, accuracy: 1e-9)
        XCTAssertEqual(IOReportSampler.coreKind(channel: "SCPU2"), .performance)
        XCTAssertNil(IOReportSampler.coreKind(channel: "GPU"))
    }

    func testSMCDecode() {
        XCTAssertEqual(SMC.fourCC("FNum"), 0x464E756D)
        XCTAssertEqual(SMC.string(fourCC: 0x464E756D), "FNum")
        var f: Float = 1234.5
        let bytes = withUnsafeBytes(of: &f) { Array($0) }
        XCTAssertEqual(SMC.decode(type: "flt ", bytes: bytes)!, 1234.5, accuracy: 1e-3)
        XCTAssertEqual(SMC.decode(type: "ui16", bytes: [0x01, 0x02]), 258)
        XCTAssertEqual(SMC.decode(type: "sp78", bytes: [0x2A, 0x80]), 42.5)
        XCTAssertNil(SMC.decode(type: "ch8*", bytes: [1, 2, 3]))
    }

    func testSensorNaming() {
        XCTAssertEqual(SensorNaming.group(for: "PMU tdie3"), .cpu)
        XCTAssertEqual(SensorNaming.group(for: "pACC MTR Temp Sensor2"), .cpuPerformance)
        XCTAssertEqual(SensorNaming.group(for: "eACC MTR Temp Sensor0"), .cpuEfficiency)
        XCTAssertEqual(SensorNaming.group(for: "GPU MTR Temp Sensor1"), .gpu)
        XCTAssertEqual(SensorNaming.group(for: "NAND CH0 temp"), .storage)
        XCTAssertEqual(SensorNaming.group(for: "gas gauge battery"), .battery)
        XCTAssertFalse(SensorNaming.isPlausible(0))
        XCTAssertFalse(SensorNaming.isPlausible(-20))
    }

    func testHostStatsMath() {
        XCTAssertEqual(HostStats.load(current: [150, 50, 300, 0], previous: [100, 0, 200, 0]), 50, accuracy: 1e-9)
        XCTAssertEqual(HostStats.load(current: [5, 0, 0, 0], previous: [UInt32.max - 4, 0, 0, 0]), 100, accuracy: 1e-9, "wrap-safe")
        let split = HostStats.clusterLoads(perCore: [10, 20, 80, 100], efficiencyCores: 2)
        XCTAssertEqual(split.e, 15); XCTAssertEqual(split.p, 90)
        XCTAssertTrue(HostStats.isVirtualInterface("utun3"))
        XCTAssertFalse(HostStats.isVirtualInterface("en0"))
    }

    func testBatteryParse() {
        let p: [String: Any] = ["CurrentCapacity": 80, "MaxCapacity": 100, "IsCharging": false, "ExternalConnected": false,
                                "FullyCharged": false, "Voltage": 12000, "Amperage": NSNumber(value: -1500 as Int64),
                                "CycleCount": 120, "AppleRawMaxCapacity": 4500, "DesignCapacity": 5000, "Temperature": 3050,
                                "AdapterDetails": ["Watts": 96, "Name": "96W USB-C Power Adapter"]]
        let b = BatteryReader.parse(p)!
        XCTAssertEqual(b.percent, 80)
        XCTAssertEqual(b.watts!, -18, accuracy: 1e-9)
        XCTAssertEqual(b.healthPercent!, 90, accuracy: 1e-9)
        XCTAssertEqual(b.temperatureCelsius!, 30.5, accuracy: 1e-9)
        XCTAssertEqual(b.adapterWatts, 96)
        XCTAssertNil(BatteryReader.parse([:]))
    }

    func testSettingsTolerantDecodeAndRoundTrip() throws {
        let json = #"{"appID":"com.maccheckup.settings","schemaVersion":1,"theme":"dark","translucency":7,"cpuTempLimit":300,"unknownKey":true,"temperatureUnit":"kelvin"}"#
        let s = try JSONDecoder().decode(AppSettings.self, from: Data(json.utf8))
        XCTAssertEqual(s.theme, .dark)
        XCTAssertEqual(s.translucency, AppSettings().translucency, "invalid value goes back to default")
        XCTAssertNil(s.cpuTempLimit)
        XCTAssertEqual(s.temperatureUnit, .celsius)

        let url = TestSupport.temporaryFile("settings.json")
        let store = SettingsStore(url: url)
        store.update { $0.workshopName = "Service X"; $0.accent = "#12AB9F" }
        store.setValue("storage.lastTab", "smart")
        store.flush()
        let again = SettingsStore(url: url)
        XCTAssertEqual(again.settings.workshopName, "Service X")
        XCTAssertEqual(again.settings.accent, "#12AB9F")
        XCTAssertEqual(again.value("storage.lastTab", default: "overview"), "smart")
        XCTAssertEqual(again.value("storage.missing", default: 5), 5)

        let foreign = TestSupport.temporaryFile("foreign.json")
        try Data(#"{"hello":1}"#.utf8).write(to: foreign)
        XCTAssertThrowsError(try again.importSettings(from: foreign))
    }

    func testThermalLimits() {
        let auto = ThermalLimits.resolve(manual: nil)
        XCTAssertEqual(auto.critical, 105); XCTAssertEqual(auto.warning, 95)
        XCTAssertEqual(auto.severity(for: 96), .warning)
        XCTAssertEqual(ThermalLimits.resolve(manual: 90).severity(for: 91), .critical)
    }

    func testLocalization() {
        XCTAssertEqual(L.format("{0} of {1}", [3, "x"]), "3 of x")
        XCTAssertEqual(L.placeholders(in: "a {0} b {2}"), ["{0}", "{2}"])
        XCTAssertEqual(L.s("no.such.key", "Fallback {0}", 7), "Fallback 7")
        let issues = LanguageAudit.audit(bundle: CoreResources.bundle)
        XCTAssertTrue(issues.isEmpty, issues.map(\.description).joined(separator: "\n"))
        XCTAssertEqual(LanguageStore.shared.rawText("core.cancel", language: "ro"), "Anulează")
    }

    func testVersionCompare() {
        XCTAssertLessThan(AppVersion.compare("0.4.5", "0.5.0"), 0)
        XCTAssertEqual(AppVersion.compare("v1.2.0-beta", "1.2"), 0)
        XCTAssertGreaterThan(AppVersion.compare("1.10", "1.9.9"), 0)
    }

    func testNotificationCooldown() {
        let now = Date()
        XCTAssertTrue(NotificationHub.shouldPost(kind: .cpuTemperature, last: nil, now: now, hideRepeated: false))
        XCTAssertFalse(NotificationHub.shouldPost(kind: .cpuTemperature, last: now.addingTimeInterval(-60), now: now, hideRepeated: false))
        XCTAssertTrue(NotificationHub.shouldPost(kind: .cpuTemperature, last: now.addingTimeInterval(-130), now: now, hideRepeated: false))
        XCTAssertFalse(NotificationHub.shouldPost(kind: .cpuTemperature, last: now.addingTimeInterval(-130), now: now, hideRepeated: true))
        XCTAssertFalse(NotificationHub.shouldPost(kind: .pingLost, last: now.addingTimeInterval(-200), now: now, hideRepeated: false))
    }

    func testChangeJournalKeepsFirstOriginal() async {
        let journal = ChangeJournal(url: TestSupport.temporaryFile("journal.json"))
        journal.record(ChangeRecord(key: "k", module: "m", kind: "m.test", title: "First", original: .number(10), applied: .number(20)))
        let second = journal.record(ChangeRecord(key: "k", module: "m", kind: "m.test", title: "Second", original: .number(20), applied: .number(30)))
        XCTAssertEqual(second.original, .number(10))
        XCTAssertEqual(second.applied, .number(30))
        let reverted = expectation(description: "reverter called")
        journal.registerReverter(kind: "m.test") { rec in
            XCTAssertEqual(rec.original, .number(10)); reverted.fulfill(); return true
        }
        let ok = await journal.revert(second.id)
        XCTAssertTrue(ok)
        await fulfillment(of: [reverted], timeout: 2)
    }

    func testReports() throws {
        XCTAssertEqual(HTMLReport.escape("<a & \"b\">"), "&lt;a &amp; &quot;b&quot;&gt;")
        let doc = ReportDocument(title: "Hardware report", subtitle: "Test Mac", overall: ("All tests passed", .ok), sections: [
            ReportSection(id: "a", title: "Chip <M>", severity: .ok, summary: "Fine", rows: [ReportRow("Cores", "10")],
                          table: ReportTable(headers: ["A", "B"], rows: [["1", "2"]]), notes: ["note"]),
            ReportSection(id: "b", title: "Storage", severity: .warning, rows: (0..<80).map { ReportRow("Row \($0)", "Value") }),
        ])
        let html = HTMLReport.render(doc)
        XCTAssertTrue(html.contains("Chip &lt;M&gt;"))
        XCTAssertTrue(html.hasPrefix("<!DOCTYPE html>"))
        XCTAssertTrue(doc.plainText.contains("Cores: 10"))
        let pdf = TestSupport.temporaryFile("report.pdf")
        try PDFReport.render(doc, to: pdf)
        let data = try Data(contentsOf: pdf)
        XCTAssertTrue(data.starts(with: Data("%PDF".utf8)))
        XCTAssertGreaterThan(CGPDFDocument(pdf as CFURL)?.numberOfPages ?? 0, 1, "long sections paginate")
        XCTAssertEqual(ReportExporter.csvLine(["a", "b,c", "d\"e"]), "a,\"b,c\",\"d\"\"e\"")
        var s = AppSettings(); s.workshopMode = true; s.workshopName = "Fix It"; s.workshopPhone = "0700"
        XCTAssertEqual(ReportBranding.headerLine(settings: s), "Fix It · 0700")
        s.workshopName = " "
        XCTAssertNil(ReportBranding.headerLine(settings: s))
    }

    func testCommandRunner() async {
        let echo = await CommandRunner.run("/bin/echo", ["hello world"])
        XCTAssertTrue(echo.ok)
        XCTAssertEqual(echo.stdout, "hello world\n")
        let slow = await CommandRunner.run("/bin/sleep", ["10"], timeout: 0.3)
        XCTAssertTrue(slow.timedOut)
        let missing = await CommandRunner.run("/nonexistent/tool")
        XCTAssertTrue(missing.launchFailed)
        XCTAssertEqual(CommandRunner.shellQuote("it's"), "'it'\\''s'")
        XCTAssertEqual(CommandRunner.appleScriptQuote("a\"b\\c"), "\"a\\\"b\\\\c\"")
        var lines: [String] = []
        for await l in CommandRunner.stream("/usr/bin/printf", ["a\\nb\\n"]) { lines.append(l) }
        XCTAssertEqual(lines, ["a", "b"])
    }

    func testProcessGrouping() {
        func p(_ pid: Int32, _ path: String, _ cpu: Double, _ mem: UInt64) -> ProcessSample {
            ProcessSample(pid: pid, parentPID: 1, uid: 501, name: (path as NSString).lastPathComponent, path: path, cpuPercent: cpu, footprintBytes: mem)
        }
        let groups = ProcessSampler.group([
            p(1, "/Applications/Safari.app/Contents/MacOS/Safari", 10, 100),
            p(2, "/Applications/Safari.app/Contents/XPCServices/Web.xpc/Contents/MacOS/Web", 5, 50),
            p(3, "/usr/sbin/cfprefsd", 1, 10),
        ])
        let safari = groups.first { $0.name == "Safari" }!
        XCTAssertEqual(safari.pids.count, 2); XCTAssertEqual(safari.cpuPercent, 15); XCTAssertEqual(safari.footprintBytes, 150)
        XCTAssertEqual(ProcessSampler.top(groups, by: \.cpuPercent, count: 1).first?.name, "Safari")
    }

    func testMiscPureHelpers() {
        XCTAssertEqual(MachineInfo.formFactor(model: "Mac16,1", product: "MacBook Pro (14-inch, Nov 2024)", hasBattery: true), .macBookPro)
        XCTAssertEqual(MachineInfo.formFactor(model: "Mac14,3", product: "Mac mini (2023)", hasBattery: false), .macMini)
        XCTAssertTrue(Theme.looksLikeStatusColor(hex: "#EF4444"))
        XCTAssertTrue(Theme.looksLikeStatusColor(hex: "#22C55E"))
        XCTAssertFalse(Theme.looksLikeStatusColor(hex: "#2F7BF6"))
        XCTAssertEqual(SensorHub.effectiveInterval(speed: .fast, reduceOnBattery: true, onBattery: true, windowVisible: true, background: .full, boosted: false), 3)
        XCTAssertEqual(SensorHub.effectiveInterval(speed: .normal, reduceOnBattery: false, onBattery: false, windowVisible: false, background: .reduced, boosted: false), 5)
        XCTAssertNil(SensorHub.effectiveInterval(speed: .normal, reduceOnBattery: false, onBattery: false, windowVisible: false, background: .off, boosted: false))
        XCTAssertEqual(SensorHub.effectiveInterval(speed: .saver, reduceOnBattery: false, onBattery: false, windowVisible: false, background: .off, boosted: true), 1)
        XCTAssertEqual(Severity.worst([.ok, .critical, .info]), .critical)
        XCTAssertEqual(SeriesStats([1, nil, 3])?.average, 2)
        XCTAssertEqual(Format.clock(3725), "1:02:05")
        XCTAssertEqual(JSONValue.from(["a": 1])?["a"]?.doubleValue, 1)
    }
}

/// Smoke test against the real hardware of the build machine. It only checks that the bridges do not
/// crash and prints what was found; values are never asserted (CI machines differ).
final class SensorSmokeTests: XCTestCase {
    override class func setUp() { TestSupport.useTemporaryDataFolder() }

    func testBridgesDoNotCrash() throws {
        let temps = HIDTemperature.read()
        print("HID temperature sensors: \(temps.count)", temps.prefix(5).map { "\($0.name)=\(Int($0.celsius))" })
        let smc = SMC.shared
        print("SMC available: \(smc.isAvailable), keys: \(smc.keyCount), fans: \(smc.fans().count), PSTR: \(String(describing: smc.systemPower()))")
        let dvfs = DVFSTables.current
        print("DVFS E: \(dvfs.efficiency.count) states max \(dvfs.efficiency.max() ?? 0) MHz, P: \(dvfs.performance.count) states max \(dvfs.performance.max() ?? 0) MHz, GPU: \(dvfs.gpu.count)")
        if let io = IOReportSampler() {
            Thread.sleep(forTimeInterval: 0.3)
            let r = io.read()
            print("IOReport: cpu \(String(describing: r?.cpuPower)) W, gpu \(String(describing: r?.gpuPower)) W, clusters \(r?.clusters.map { "\($0.kind.rawValue) \(Int($0.mhz)) MHz" } ?? [])")
        } else { print("IOReport unavailable") }
        let host = HostStats()
        _ = host.cpuLoadPerCore(); Thread.sleep(forTimeInterval: 0.2)
        print("CPU cores: \(host.cpuLoadPerCore().count), memory used: \(Format.bytes(host.memory().usedBytes)), gpu: \(host.gpuStats())")
        print("Battery: \(String(describing: BatteryReader.read()?.percent)), machine: \(MachineInfo.current.chipName) \(MachineInfo.current.modelIdentifier) P\(MachineInfo.current.performanceCores)/E\(MachineInfo.current.efficiencyCores)")
        let ps = ProcessSampler()
        XCTAssertFalse(ps.sample().isEmpty)
    }
}
