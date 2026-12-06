import XCTest
import CheckupCore
@testable import DashboardFeature

private func result(_ id: String, _ severity: Severity, group: HealthGroup = .system) -> HealthCheckResult {
    HealthCheckResult(id: id, group: group, title: id, severity: severity, summary: "s")
}

private func definition(_ id: String, group: HealthGroup = .system, order: Int = 0, timeout: TimeInterval = 5,
                        delay: TimeInterval = 0, severity: Severity = .ok) -> HealthCheckDefinition {
    HealthCheckDefinition(id: id, group: group, order: order, title: { id }, timeout: timeout) {
        if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
        return HealthCheckResult(id: "wrong", group: .security, title: "", severity: severity, summary: "done")
    }
}

final class HealthScoreTests: XCTestCase {
    override class func setUp() { TestSupport.useTemporaryDataFolder() }

    func testScoreCountsOnlyJudgedChecks() {
        XCTAssertEqual(HealthScore.score([]), 0)
        XCTAssertEqual(HealthScore.score([result("a", .info), result("b", .notTested)]), 0)
        XCTAssertEqual(HealthScore.score([result("a", .ok), result("b", .ok)]), 100)
        // ok + half a warning over 3 judged; info and not tested left out.
        let mixed = [result("a", .ok), result("b", .warning), result("c", .critical), result("d", .info), result("e", .notTested)]
        XCTAssertEqual(HealthScore.score(mixed), 50)
        let c = HealthScore.counts(mixed)
        XCTAssertEqual(c.judged, 3)
        XCTAssertEqual(c.problems, 2)
    }

    func testVerdict() {
        XCTAssertEqual(HealthScore.verdict([]).severity, .notTested)
        XCTAssertEqual(HealthScore.verdict([result("a", .ok), result("b", .info)]).severity, .ok)
        let w = HealthScore.verdict([result("a", .ok), result("b", .warning), result("c", .warning)])
        XCTAssertEqual(w.severity, .warning)
        XCTAssertTrue(w.headline.contains("2"))
        let c = HealthScore.verdict([result("a", .critical), result("b", .warning)])
        XCTAssertEqual(c.severity, .critical)
        XCTAssertTrue(c.headline.contains("2"), "criticals and warnings both count as things to fix")
        XCTAssertTrue(HealthScore.verdictDetail([result("a", .ok), result("b", .notTested)]).contains("1"))
    }

    func testOrderingPutsProblemsFirst() {
        let list = [result("ok1", .ok, group: .security), result("nt", .notTested), result("w-sys", .warning, group: .system),
                    result("info", .info), result("crit", .critical, group: .hardware), result("w-sec", .warning, group: .security)]
        XCTAssertEqual(HealthScore.ordered(list).map(\.id), ["crit", "w-sec", "w-sys", "info", "nt", "ok1"])
        XCTAssertEqual(HealthScore.problems(list).map(\.id), ["crit", "w-sec", "w-sys"])
    }

    func testGroupStatusAndPlainText() {
        XCTAssertEqual(HealthScore.groupStatus([result("a", .ok)]).severity, .ok)
        XCTAssertEqual(HealthScore.groupStatus([result("a", .ok), result("b", .notTested)]).severity, .notTested)
        XCTAssertEqual(HealthScore.groupStatus([result("a", .warning), result("b", .critical)]).severity, .critical)
        let text = HealthScore.plainText([result("fw", .warning, group: .security)], date: nil)
        XCTAssertTrue(text.contains("[WARNING] fw: s"))
        XCTAssertTrue(text.contains("score 50/100"))
    }
}

final class HealthRunnerTests: XCTestCase {
    override class func setUp() { TestSupport.useTemporaryDataFolder() }

    func testTimeoutGivesNotTested() async {
        let slow = definition("slow", timeout: 0.3, delay: 5)
        let started = Date()
        let r = await HealthRunner.run(slow)
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
        XCTAssertEqual(r.severity, .notTested)
        XCTAssertEqual(r.id, "slow")
        XCTAssertTrue(r.summary.contains("0"))
    }

    func testRunKeepsDefinitionIdentity() async {
        let r = await HealthRunner.run(definition("x", group: .storage, severity: .warning))
        XCTAssertEqual(r.id, "x")
        XCTAssertEqual(r.group, .storage)
        XCTAssertEqual(r.title, "x")
        XCTAssertEqual(r.severity, .warning)
    }

    func testFallbacksOnlyWhenNoOtherModuleChecksTheArea() {
        let fallbacks = [(token: "stress", definition: definition(OwnChecks.prefix + "cpu-load")),
                         (token: "memory-test", definition: definition(OwnChecks.prefix + "memory-test"))]
        let none = HealthRunner.collectDefinitions(registered: [definition(OwnChecks.prefix + "sip")], fallbacks: fallbacks)
        XCTAssertEqual(Set(none.map(\.id)), [OwnChecks.prefix + "sip", OwnChecks.prefix + "cpu-load", OwnChecks.prefix + "memory-test"])
        let other = HealthRunner.collectDefinitions(registered: [definition("thermal.cpu-stress"), definition(OwnChecks.prefix + "sip")], fallbacks: fallbacks)
        XCTAssertEqual(Set(other.map(\.id)), ["thermal.cpu-stress", OwnChecks.prefix + "sip", OwnChecks.prefix + "memory-test"])
        // Sorted by group, then order.
        let sorted = HealthRunner.collectDefinitions(registered: [definition("b", group: .system, order: 1), definition("a", group: .security, order: 5),
                                                                  definition("c", group: .system, order: 0)], fallbacks: [])
        XCTAssertEqual(sorted.map(\.id), ["a", "c", "b"])
    }

    func testRunAllPersistsRecordInDefinitionOrder() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("health-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let defs = [definition("one", delay: 0.2), definition("two", severity: .warning), definition("late", timeout: 30, severity: .info)]
        let runner = HealthRunner(storeURL: url, definitions: { defs })
        await runner.runAll()
        let (ids, running) = await MainActor.run { (runner.results.map(\.id), runner.running) }
        XCTAssertEqual(ids, ["one", "two", "late"])
        XCTAssertFalse(running)
        let saved = try XCTUnwrap(AppPaths.readJSON(HealthRunRecord.self, from: url))
        XCTAssertEqual(saved.results.map(\.severity), [.ok, .warning, .info])
        // A new runner reads the saved record back.
        let again = HealthRunner(storeURL: url, definitions: { [] })
        XCTAssertEqual(again.lastRecord?.results.count, 3)
    }

    func testRecordRoundTrip() throws {
        let rec = HealthRunRecord(date: Date(timeIntervalSince1970: 1_800_000_000), duration: 12.5, results: [result("a", .critical)])
        let data = try JSONEncoder().encode(rec)
        XCTAssertEqual(try JSONDecoder().decode(HealthRunRecord.self, from: data), rec)
    }
}

final class HealthMonitorTests: XCTestCase {
    override class func setUp() { TestSupport.useTemporaryDataFolder() }

    func testNotifiesOnlyWhenWorse() {
        XCTAssertFalse(HealthMonitor.shouldNotify(previous: .ok, current: .ok))
        XCTAssertFalse(HealthMonitor.shouldNotify(previous: .ok, current: .info))
        XCTAssertTrue(HealthMonitor.shouldNotify(previous: .ok, current: .warning))
        XCTAssertFalse(HealthMonitor.shouldNotify(previous: .warning, current: .warning))
        XCTAssertTrue(HealthMonitor.shouldNotify(previous: .warning, current: .critical))
        XCTAssertFalse(HealthMonitor.shouldNotify(previous: .critical, current: .warning))
        XCTAssertTrue(HealthMonitor.shouldNotify(previous: .notTested, current: .critical))
    }

    func testCombinedState() {
        XCTAssertEqual(HealthMonitor.combinedState(results: [], live: []), .notTested)
        XCTAssertEqual(HealthMonitor.combinedState(results: [result("a", .ok)], live: []), .ok)
        XCTAssertEqual(HealthMonitor.combinedState(results: [result("a", .warning)], live: []), .warning)
        XCTAssertEqual(HealthMonitor.combinedState(results: [], live: [Problem(id: "p", severity: .critical, title: "t")]), .critical)
        XCTAssertEqual(HealthMonitor.combinedState(results: [result("a", .critical)], live: [Problem(id: "p", severity: .warning, title: "t")]), .critical)
    }

    func testMerge() {
        let merged = HealthMonitor.merge(base: [result("a", .ok), result("b", .ok)], fresh: [result("b", .critical), result("c", .info)])
        XCTAssertEqual(merged.map(\.id), ["a", "b", "c"])
        XCTAssertEqual(merged.map(\.severity), [.ok, .critical, .info])
    }

    func testLiveProblems() {
        let limits = ThermalLimits.resolve(manual: nil)
        XCTAssertTrue(HealthMonitor.liveProblems(snapshot: nil, bootVolume: nil, cpuLimits: limits, gpuLimits: limits).isEmpty)
        var s = SensorSnapshot()
        s.cpuTemp = 60
        XCTAssertTrue(HealthMonitor.liveProblems(snapshot: s, bootVolume: nil, cpuLimits: limits, gpuLimits: limits).isEmpty)
        s.cpuTemp = 110
        s.thermalPressure = .serious
        let ids = HealthMonitor.liveProblems(snapshot: s, bootVolume: nil, cpuLimits: limits, gpuLimits: limits).map(\.id)
        XCTAssertEqual(ids, ["live.thermal", "live.cputemp"])
        let full = VolumeUsage(name: "Macintosh HD", path: "/", totalBytes: 100, availableBytes: 3, isInternal: true, isBoot: true)
        let disk = HealthMonitor.liveProblems(snapshot: nil, bootVolume: full, cpuLimits: limits, gpuLimits: limits)
        XCTAssertEqual(disk.map(\.id), ["live.disk"])
        XCTAssertEqual(disk.first?.severity, .critical)
        let roomy = VolumeUsage(name: "Macintosh HD", path: "/", totalBytes: 100, availableBytes: 50, isInternal: true, isBoot: true)
        XCTAssertTrue(HealthMonitor.liveProblems(snapshot: nil, bootVolume: roomy, cpuLimits: limits, gpuLimits: limits).isEmpty)
    }
}

final class DashboardScoreAndExportTests: XCTestCase {
    override class func setUp() { TestSupport.useTemporaryDataFolder() }

    private let gb: UInt64 = 1_073_741_824

    func testHealthyMacScoresExcellent() {
        let i = DashboardHealthScore.Inputs(cpuMaxTemp: 60, memoryBytes: 32 * gb, smartFailing: false, bootFreePercent: 50,
                                            hasBattery: true, batteryHealthPercent: 98, panics30d: 0, crashes30d: 0)
        let r = DashboardHealthScore.compute(i, limits: ThermalLimits.resolve(manual: nil))
        XCTAssertEqual(r.score, 100)
        XCTAssertEqual(r.severity, .ok)
        XCTAssertEqual(r.parts.map(\.id), ["cpu", "ram", "disk", "battery", "stability"])
    }

    func testWeightedSubScores() {
        // cpu at critical = 0 (×0.20), 8 GB = 60 (×0.20), SMART failing + <5 % free = 20 (×0.25),
        // wear 50 % = 50 (×0.15), 2 panics + 5 crashes = 70 (×0.20) → 0 + 12 + 5 + 7.5 + 14 = 38.
        let i = DashboardHealthScore.Inputs(cpuMaxTemp: 106, memoryBytes: 8 * gb, smartFailing: true, bootFreePercent: 3,
                                            hasBattery: true, batteryHealthPercent: 50, panics30d: 2, crashes30d: 5)
        let r = DashboardHealthScore.compute(i, limits: ThermalLimits.resolve(manual: nil))
        XCTAssertEqual(r.parts.map(\.score), [0, 60, 20, 50, 70])
        XCTAssertEqual(r.score, 38)
        XCTAssertEqual(r.severity, .critical)
    }

    func testDesktopHasNoBatteryPenalty() {
        let i = DashboardHealthScore.Inputs(cpuMaxTemp: nil, memoryBytes: 16 * gb, smartFailing: nil, bootFreePercent: nil,
                                            hasBattery: false, batteryHealthPercent: nil, panics30d: 0, crashes30d: 0)
        let r = DashboardHealthScore.compute(i, limits: ThermalLimits.resolve(manual: nil))
        XCTAssertEqual(r.parts.first { $0.id == "battery" }?.score, 100)
        XCTAssertEqual(r.parts.first { $0.id == "cpu" }?.score, 90)
    }

    func testLabels() {
        XCTAssertEqual(DashboardHealthScore.label(95), "Excellent")
        XCTAssertEqual(DashboardHealthScore.label(80), "Good")
        XCTAssertEqual(DashboardHealthScore.label(60), "Fair")
        XCTAssertEqual(DashboardHealthScore.label(40), "Poor")
        XCTAssertEqual(DashboardHealthScore.label(10), "Critical")
    }

    func testExportShape() throws {
        var s = SensorSnapshot()
        s.cpuLoad = 12
        s.netDownBps = 2048
        let rec = HealthRunRecord(date: Date(timeIntervalSince1970: 1_800_000_000), duration: 3, results: [result("a", .ok), result("b", .warning)])
        let vol = VolumeUsage(name: "Macintosh HD", path: "/", totalBytes: 100, availableBytes: 40, isInternal: true, isBoot: true)
        let model = DashboardExport.model(snapshot: s, machine: MachineInfo.current, volumes: [vol], link: nil, gpu: nil,
                                          topCPU: [], topMemory: [], processCount: 321, health: rec, date: Date(timeIntervalSince1970: 1_800_000_000))
        let data = try DashboardExport.encode(model)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        for key in ["app", "version", "generated", "machine", "cpu", "gpu", "memory", "storage", "network", "temperatures", "topCPU", "topMemory", "processCount", "health"] {
            XCTAssertNotNil(json[key], "missing \(key)")
        }
        XCTAssertEqual(json["processCount"] as? Int, 321)
        XCTAssertEqual(json["generated"] as? String, "2027-01-15T08:00:00Z")
        let health = try XCTUnwrap(json["health"] as? [String: Any])
        XCTAssertEqual(health["score"] as? Int, 75)
        XCTAssertEqual(health["severity"] as? String, "warning")
        XCTAssertEqual(try JSONDecoder.iso8601().decode(DashboardExport.Model.self, from: data), model)
        let name = DashboardExport.fileURL(date: Date()).lastPathComponent
        XCTAssertTrue(name.hasPrefix("MacCheckup_Snapshot_"))
        XCTAssertTrue(name.hasSuffix(".json"))
    }
}

private extension JSONDecoder {
    static func iso8601() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}
