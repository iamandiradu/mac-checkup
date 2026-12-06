import XCTest
import CheckupCore
@testable import BenchmarkMemoryFeature

final class ScoringTests: XCTestCase {
    override class func setUp() { TestSupport.useTemporaryDataFolder() }

    func testReferenceGivesSix() {
        XCTAssertEqual(Scoring.mark(Scoring.cpuSingle.reference, Scoring.cpuSingle), 6)
        XCTAssertEqual(Scoring.mark(Scoring.memLatency.reference, Scoring.memLatency), 6)
    }

    func testMarksAreMonotonicAndBounded() {
        for (_, scale) in BenchTest.allCases.flatMap({ Scoring.fields($0) }) {
            var last: Double?
            for v in stride(from: 0.01, through: 100_000, by: 37.3) {
                guard let m = Scoring.mark(v, scale) else { XCTFail("nil mark"); return }
                XCTAssertGreaterThanOrEqual(m, 0); XCTAssertLessThanOrEqual(m, 10)
                if let l = last {
                    if scale.lowerIsBetter { XCTAssertLessThanOrEqual(m, l) } else { XCTAssertGreaterThanOrEqual(m, l) }
                }
                last = m
            }
        }
        XCTAssertNil(Scoring.mark(0, Scoring.cpuMulti))
        XCTAssertNil(Scoring.mark(.nan, Scoring.cpuMulti))
        XCTAssertNil(Scoring.mark(nil, Scoring.cpuMulti))
        XCTAssertEqual(Scoring.mark(1e12, Scoring.cpuMulti), 10)
        XCTAssertEqual(Scoring.mark(1e-9, Scoring.cpuMulti), 1)
    }

    func testComponentMarkIsMeanOfTests() {
        var raw = RawBenchValues()
        raw.cpuSingle = Scoring.cpuSingle.reference           // 6
        raw.cpuMulti = Scoring.cpuMulti.reference * 1.5       // 7
        XCTAssertEqual(Scoring.mark(.processor, raw: raw), 6.5)
        XCTAssertNil(Scoring.mark(.graphics, raw: raw))
    }

    func testGeneralReweightsMissing() {
        XCTAssertEqual(Scoring.general([.processor: 8, .memory: 6]), 7)
        XCTAssertEqual(Scoring.general([.processor: 8, .memory: 6, .storage: 4, .graphics: 2]), 5)
        XCTAssertEqual(Scoring.general([:]), 0)
    }

    func testClassBoundaries() {
        XCTAssertEqual(Scoring.performanceClass(0), .basic)
        XCTAssertEqual(Scoring.performanceClass(3.99), .basic)
        XCTAssertEqual(Scoring.performanceClass(4), .everyday)
        XCTAssertEqual(Scoring.performanceClass(5.5), .capable)
        XCTAssertEqual(Scoring.performanceClass(7), .fast)
        XCTAssertEqual(Scoring.performanceClass(8.5), .workstation)
        XCTAssertEqual(Scoring.performanceClass(10), .workstation)
        XCTAssertEqual(Scoring.classPosition(0), 0)
        XCTAssertEqual(Scoring.classPosition(10), 1, accuracy: 1e-9)
        XCTAssertEqual(Scoring.scaleColorHex(10), "#16A34A")
    }

    func testSuspects() {
        var raw = RawBenchValues()
        raw.cpuSingle = 3; raw.cpuMulti = 2            // all cores slower than one core
        raw.memReadGBps = 1; raw.memLatencyNs = 500
        raw.diskSeqReadMBps = 1
        raw.gpuRenderFPS = 10; raw.gpuComputeScore = 10_000; raw.gpuMemoryGBps = 1
        var ctx = PreCheckState(); ctx.logicalCores = 8
        let s = Set(Scoring.suspects(raw: raw, context: ctx).map(\.field))
        XCTAssertEqual(s, ["cpuMulti", "memReadGBps", "memLatencyNs", "diskSeqReadMBps", "gpuComputeScore", "gpuMemoryGBps"])
        // suspect values are left out of the marks
        let marks = Scoring.marks(raw: raw, suspects: Scoring.suspects(raw: raw, context: ctx), tests: BenchTest.allCases)
        XCTAssertNil(marks[.memory])
        XCTAssertEqual(marks[.processor], Scoring.mark(3, Scoring.cpuSingle))
        // plausible Apple silicon values are not suspect
        var ok = RawBenchValues()
        ok.cpuSingle = 3; ok.cpuMulti = 25; ok.memReadGBps = 100; ok.memLatencyNs = 110; ok.diskSeqReadMBps = 5000
        ok.gpuRenderFPS = 300; ok.gpuComputeScore = 9000; ok.gpuMemoryGBps = 200
        XCTAssertTrue(Scoring.suspects(raw: ok, context: ctx).isEmpty)
        ctx.logicalCores = 1
        XCTAssertFalse(Scoring.suspects(raw: raw, context: ctx).contains { $0.field == "cpuMulti" })
    }

    func testAdviceKeys() {
        var ctx = PreCheckState(); ctx.lowPowerMode = true
        XCTAssertEqual(Scoring.advice(marks: [.processor: 5], context: ctx), ["bench.advice.cpu.lowPower"])
        ctx.energyModeRaised = true
        XCTAssertEqual(Scoring.advice(marks: [.processor: 5], context: ctx), [])
        XCTAssertEqual(Scoring.advice(marks: [.processor: 2], context: PreCheckState()), ["bench.advice.cpu.limit"])
        var small = PreCheckState(); small.memoryBytes = 8 * 1_073_741_824
        XCTAssertEqual(Scoring.advice(marks: [.memory: 7], context: small), ["bench.advice.mem.small"])
        var ext = PreCheckState(); ext.storageExternal = true
        XCTAssertEqual(Scoring.advice(marks: [.storage: 3], context: ext), ["bench.advice.disk.externalSlow"])
        XCTAssertEqual(Scoring.advice(marks: [.storage: 3], context: PreCheckState()), ["bench.advice.disk.internalSlow"])
        XCTAssertEqual(Scoring.advice(marks: [.graphics: 3], context: PreCheckState()), ["bench.advice.gpu.weak"])
        var raw = RawBenchValues(); raw.cpuSustainedRatio = 0.7
        XCTAssertEqual(Scoring.adviceByTest(marks: [.processor: 7], raw: raw, context: PreCheckState())[.processor], "bench.advice.cpu.slowsUnderLoad")
        var w = RawBenchValues(); w.diskWriteHoldRatio = 0.3
        XCTAssertEqual(Scoring.adviceByTest(marks: [.storage: 8], raw: w, context: PreCheckState())[.storage], "bench.advice.disk.writeSlows")
    }

    func testThermalSlowdownRule() {
        let cool = (0..<10).map { _ in Scoring.CPUSample(mhz: 4400, maxMHz: 4500, celsius: 80) }
        XCTAssertFalse(Scoring.thermalSlowdown(cool))
        var hot = cool; hot[5] = Scoring.CPUSample(mhz: 3000, maxMHz: 4500, celsius: 99)
        XCTAssertTrue(Scoring.thermalSlowdown(hot))
        let sustainedLow = (0..<10).map { _ in Scoring.CPUSample(mhz: 3600, maxMHz: 4500, celsius: 92) }
        XCTAssertTrue(Scoring.thermalSlowdown(sustainedLow))
        XCTAssertTrue(Scoring.thermalSlowdown([Scoring.CPUSample(mhz: nil, maxMHz: nil, celsius: nil, thermalPressure: 2)]))
        XCTAssertFalse(Scoring.thermalSlowdown([]))
    }

    func testPreCheckEvaluation() {
        var s = PreCheckState()
        s.hasBattery = true; s.onBattery = true; s.lowPowerMode = true; s.thermalState = 1
        s.freeSpaceBytes = 100; s.neededSpaceBytes = 1000; s.cpuLoadPercent = 40; s.memoryPressure = .warning
        let tiles = PreChecks.evaluate(s)
        XCTAssertEqual(tiles.map(\.id), [.power, .lowPower, .thermal, .freeSpace, .cpuLoad, .memoryPressure])
        XCTAssertTrue(tiles.allSatisfy { !$0.ok })
        var good = PreCheckState(); good.cpuLoadPercent = 3
        XCTAssertTrue(PreChecks.evaluate(good).allSatisfy(\.ok))
        XCTAssertFalse(PreChecks.evaluate(good).contains { $0.id == .power })   // desktop: no power tile
        s.energyModeRaised = true
        XCTAssertTrue(PreChecks.evaluate(s).first { $0.id == .lowPower }!.ok)
        XCTAssertEqual(PreChecks.recentLoad(history: [50, 20, 30, nil, 25, 40], ownPercent: 5), 15)
        XCTAssertNil(PreChecks.recentLoad(history: [nil], ownPercent: 0))
        XCTAssertEqual(BenchmarkRunner.noteKeys(s).count, 5)
    }

    func testRawRemovingAndMerge() {
        var r = RawBenchValues(); r.cpuSingle = 1; r.gpuRenderFPS = 2
        XCTAssertNil(r.removing(["cpuSingle"]).cpuSingle)
        XCTAssertEqual(r.removing(["cpuSingle"]).gpuRenderFPS, 2)
        var o = RawBenchValues(); o.memReadGBps = 50
        r.merge(o)
        XCTAssertEqual(r.memReadGBps, 50); XCTAssertEqual(r.cpuSingle, 1)
        r.disk4KReadIOPS = 10_000
        XCTAssertEqual(r.disk4KReadMBps!, 40.96, accuracy: 0.001)
    }

    func testRunCodableRoundTrip() throws {
        var run = BenchRun(machine: "Apple M4", raw: RawBenchValues(), marks: [.processor: 7.5, .graphics: 6], general: 6.8, notes: ["bench.pre.busy|30"])
        run.testErrors = [.storage: "bench.error.noVolume"]
        let data = try JSONEncoder().encode(run)
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains("\"processor\":7.5"))
        XCTAssertEqual(try JSONDecoder().decode(BenchRun.self, from: data), run)
    }

    /// The conditions of a run are saved with it so the advice lines survive a restart; older records without them still load.
    func testRunConditionsPersistAndOldRecordsLoad() throws {
        var run = BenchRun(machine: "Apple M2", raw: RawBenchValues(), marks: [.processor: 5], general: 5, notes: [])
        var c = PreCheckState()
        c.lowPowerMode = true
        run.conditions = c
        let data = try JSONEncoder().encode(run)
        let back = try JSONDecoder().decode(BenchRun.self, from: data)
        XCTAssertEqual(back.conditions?.lowPowerMode, true)
        XCTAssertEqual(Scoring.adviceByTest(marks: back.marks, raw: back.raw, context: try XCTUnwrap(back.conditions))[.processor], "bench.advice.cpu.lowPower")

        var obj = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        obj.removeValue(forKey: "conditions")
        let old = try JSONDecoder().decode(BenchRun.self, from: JSONSerialization.data(withJSONObject: obj))
        XCTAssertNil(old.conditions)
        XCTAssertEqual(old.marks, run.marks)
    }
}

final class HistoryTests: XCTestCase {
    override class func setUp() { TestSupport.useTemporaryDataFolder() }

    private func run(_ daysAgo: Double, general: Double, cancelled: Bool = false) -> BenchRun {
        var r = BenchRun(date: Date().addingTimeInterval(-daysAgo * 86400), machine: "m", raw: RawBenchValues(),
                         marks: [.processor: general], general: general, notes: [])
        r.cancelled = cancelled
        return r
    }

    func testTrimToTenNewestFirst() {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("bench-hist-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let h = BenchmarkHistory(folder: folder)
        for i in 0..<14 { h.add(run(Double(i), general: Double(i % 10))) }
        XCTAssertEqual(h.runs.count, 10)
        XCTAssertEqual(h.runs.first?.general, 0)   // newest (0 days ago)
        let reloaded = BenchmarkHistory(folder: folder)
        XCTAssertEqual(reloaded.runs.count, 10)
    }

    func testComparisonWithPrevious() {
        let newest = run(0, general: 7)
        let list = [newest, run(1, general: 9, cancelled: true), run(2, general: 6)]
        let prev = BenchmarkHistory.previous(of: newest, in: list)
        XCTAssertEqual(prev?.general, 6)
        XCTAssertEqual(BenchmarkHistory.comparison(newest, previous: prev!)[.processor], 1)
    }

    func testRecordFilesPruned() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("bench-rec-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let h = BenchmarkHistory(folder: folder)
        for i in 0..<12 { h.writeRecord("x", date: Date(timeIntervalSince1970: 1_700_000_000 + Double(i))) }
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".txt") }
        XCTAssertEqual(files.count, 10)
        XCTAssertFalse(files.contains("benchmark-" + BenchmarkHistory.stamp(Date(timeIntervalSince1970: 1_700_000_000)) + ".txt"))
    }

    func testRecordTextHasScaleAndTimeline() {
        var raw = RawBenchValues(); raw.cpuSingle = 2.5; raw.diskSeqReadMBps = 3000
        let r = BenchRun(machine: "Apple M1", raw: raw, marks: [.processor: 7], general: 7, notes: [])
        let text = BenchmarkHistory.recordText(run: r, model: "Mac14,2", details: ["d1"], stepTimes: [("processor", 20)],
                                               timeline: [.init(t: 1, step: "processor", cpuC: 70, cpuMHz: 3200)])
        XCTAssertTrue(text.contains("processor;cpuSingle;2.50;points;"))
        XCTAssertTrue(text.contains("t_s,step,cpu_c"))
        XCTAssertTrue(text.contains("1,processor,70.0,3200"))
        XCTAssertTrue(text.contains("d1"))
    }
}
