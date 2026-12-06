import XCTest
import CryptoKit
import CheckupCore
@testable import ThermalFeature

final class IntegrityTests: XCTestCase {
    override class func setUp() { TestSupport.useTemporaryDataFolder() }

    func testPrimeCountReferenceValues() {
        XCTAssertEqual(Integrity.primeCount(upTo: 100), 25)
        XCTAssertEqual(Integrity.primeCount(upTo: 1000), 168)
        XCTAssertEqual(Integrity.primeCount(upTo: 20_000), Integrity.primesBelow20000)
        XCTAssertEqual(Integrity.primesBelow20000, 2262)
    }

    func testSHAChainSingleRoundMatchesKnownVector() {
        // SHA-256 of eight zero bytes.
        let hex = Integrity.sha256Chain(rounds: 1, seed: 0).map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(hex, "af5570f5a1810b7af78caf4bc70a660f0df51e42baf91d4de5b2328de0e83dfc")
        XCTAssertEqual(Integrity.sha256Chain(rounds: 200, seed: 42).count, 32)
        XCTAssertNotEqual(Integrity.sha256Chain(rounds: 2, seed: 0), Integrity.sha256Chain(rounds: 1, seed: 0))
    }

    func testMatrixChecksumIsDeterministicAndSeedSensitive() {
        let a = Integrity.matrixChecksum(size: 24, seed: 0x5EED)
        XCTAssertEqual(a, Integrity.matrixChecksum(size: 24, seed: 0x5EED))
        XCTAssertNotEqual(a, Integrity.matrixChecksum(size: 24, seed: 0x5EEE))
    }

    func testKnownAnswersMatchIntegerKernel() {
        let known = Integrity.KnownAnswers.compute()
        XCTAssertEqual(known.primes, 2262)
        XCTAssertEqual(CPUStressWorker.integerKernelErrors(known: known), 0)
        var wrong = known
        wrong.primes += 1
        XCTAssertEqual(CPUStressWorker.integerKernelErrors(known: wrong), 1)
    }

    func testGPUReferenceMatchesChecksumOfElements() {
        let w = 64, h = 32, iteration = 3
        let seed = Integrity.gpuSeed(iteration: iteration)
        var values = (0..<(w * h)).map { Integrity.gpuElement(index: UInt32($0), seed: seed) }
        values.withUnsafeBufferPointer { buf in
            XCTAssertEqual(Integrity.checksum(of: buf), Integrity.gpuReference(width: w, height: h, iteration: iteration))
            XCTAssertEqual(Integrity.mismatches(in: buf, iteration: iteration), 0)
        }
        values[17] ^= 1
        values[900] &+= 5
        values.withUnsafeBufferPointer { buf in
            XCTAssertNotEqual(Integrity.checksum(of: buf), Integrity.gpuReference(width: w, height: h, iteration: iteration))
            XCTAssertEqual(Integrity.mismatches(in: buf, iteration: iteration), 2)
        }
    }

    func testPatternDiffersPerPass() {
        XCTAssertEqual(Integrity.pattern(index: 5, pass: 1), Integrity.pattern(index: 5, pass: 1))
        XCTAssertNotEqual(Integrity.pattern(index: 5, pass: 1), Integrity.pattern(index: 5, pass: 2))
        XCTAssertNotEqual(Integrity.pattern(index: 5, pass: 1), Integrity.pattern(index: 6, pass: 1))
    }
}

final class CPUWorkerTests: XCTestCase {
    override class func setUp() { TestSupport.useTemporaryDataFolder() }

    func testHealthySelfCheckHasNoErrors() {
        let r = CPUStressWorker.selfCheck(seconds: 0.25, known: .compute())
        XCTAssertEqual(r.errors, 0)
        XCTAssertGreaterThan(r.blocks, 0)
    }

    func testCorruptedCopyIsDetectedThenResyncs() {
        var s = FMAState(seed: 2)
        XCTAssertEqual(s.block(iterations: 256), 0)
        s.corrupt()
        XCTAssertEqual(s.block(iterations: 256), 1)
        XCTAssertEqual(s.block(iterations: 256), 0, "copies resync after a mismatch")
    }

    func testMemoryVerifyFindsFlippedWord() {
        let n = 1024
        let p = UnsafeMutablePointer<UInt64>.allocate(capacity: n)
        defer { p.deallocate() }
        for i in 0..<n { p[i] = Integrity.pattern(index: i, pass: 7) }
        XCTAssertEqual(MemoryLoadWorker.verify(p, range: 0..<n, pass: 7), 0)
        p[100] ^= 0x10
        XCTAssertEqual(MemoryLoadWorker.verify(p, range: 0..<n, pass: 7), 1)
    }
}

final class StressRuleTests: XCTestCase {
    override class func setUp() { TestSupport.useTemporaryDataFolder() }

    func testSliceSplit() {
        let e = StressTiming.sliceSplit(intensity: .endurance)
        XCTAssertEqual(e.work, 0.08, accuracy: 1e-9)
        XCTAssertEqual(e.rest, 0.02, accuracy: 1e-9)
        let s = StressTiming.sliceSplit(intensity: .standard)
        XCTAssertEqual(s.work, 0.1, accuracy: 1e-9)
        XCTAssertEqual(s.rest, 0, accuracy: 1e-9)
    }

    func testDeadline() {
        XCTAssertFalse(StressTiming.deadlineReached(elapsed: 179, stop: .after(minutes: 3)))
        XCTAssertTrue(StressTiming.deadlineReached(elapsed: 180, stop: .after(minutes: 3)))
        XCTAssertFalse(StressTiming.deadlineReached(elapsed: 99_999, stop: .manual))
        // Shortened while running beyond the new deadline: stops at once.
        XCTAssertTrue(StressTiming.deadlineReached(elapsed: 700, stop: .after(minutes: 10)))
        XCTAssertEqual(StressTiming.remaining(elapsed: 60, stop: .after(minutes: 3)), 120)
        XCTAssertNil(StressTiming.remaining(elapsed: 60, stop: .manual))
        XCTAssertEqual(StressTiming.progress(elapsed: 90, stop: .after(minutes: 3))!, 0.5, accuracy: 1e-9)
        XCTAssertEqual(StressTiming.progress(elapsed: 999, stop: .after(minutes: 3)), 1)
    }

    func testThreadPlan() {
        XCTAssertEqual(StressPlan(kind: .cpu).cpuThreads(logicalCores: 10), 9)
        XCTAssertEqual(StressPlan(kind: .system).cpuThreads(logicalCores: 10), 8)
        XCTAssertEqual(StressPlan(kind: .gpu).cpuThreads(logicalCores: 10), 0)
        XCTAssertEqual(StressPlan(kind: .cpuGpu).cpuThreads(logicalCores: 1), 1)
    }

    func testThermalSafety() {
        let lim = ThermalLimits.resolve(manual: nil) // warning 95, critical 105
        XCTAssertFalse(ThermalSafety.shouldStop(cpu: 104, gpu: 80, limits: lim, pressure: .serious, secondsAbove: 10))
        XCTAssertFalse(ThermalSafety.shouldStop(cpu: 106, gpu: nil, limits: lim, pressure: .nominal, secondsAbove: 2))
        XCTAssertTrue(ThermalSafety.shouldStop(cpu: 106, gpu: nil, limits: lim, pressure: .nominal, secondsAbove: 3))
        XCTAssertTrue(ThermalSafety.shouldStop(cpu: nil, gpu: 105, limits: lim, pressure: .nominal, secondsAbove: 4))
        XCTAssertTrue(ThermalSafety.shouldStop(cpu: 50, gpu: 50, limits: lim, pressure: .critical, secondsAbove: 0))
        XCTAssertFalse(ThermalSafety.shouldStop(cpu: nil, gpu: nil, limits: lim, pressure: .fair, secondsAbove: 100))
        let manual = ThermalLimits.resolve(manual: 90)
        XCTAssertEqual(ThermalSafety.isAbove(cpu: 91, gpu: nil, cpuLimits: manual, gpuLimits: lim)?.component, "cpu")
        XCTAssertNil(ThermalSafety.isAbove(cpu: 80, gpu: 100, cpuLimits: manual, gpuLimits: lim))
    }

    func testGPUAdaptAndBuffer() {
        XCTAssertEqual(GPUStressWorker.adapt(threads: 8192, gpuSeconds: 0.005, maxThreads: 1 << 20), 16384)
        XCTAssertEqual(GPUStressWorker.adapt(threads: 8192, gpuSeconds: 0.035, maxThreads: 1 << 20), 8192)
        XCTAssertEqual(GPUStressWorker.adapt(threads: 8192, gpuSeconds: 0.2, maxThreads: 1 << 20), 4096)
        XCTAssertEqual(GPUStressWorker.adapt(threads: 4096, gpuSeconds: 0.2, maxThreads: 1 << 20), 4096)
        XCTAssertEqual(GPUStressWorker.adapt(threads: 1 << 20, gpuSeconds: 0.001, maxThreads: 1 << 20), 1 << 20)
        let gb: UInt64 = 1 << 30
        XCTAssertEqual(GPUStressWorker.bufferSize(recommendedWorkingSet: 12 * gb, availableMemory: nil), 512 << 20)
        XCTAssertEqual(GPUStressWorker.bufferSize(recommendedWorkingSet: 12 * gb, availableMemory: gb), 256 << 20)
        XCTAssertEqual(GPUStressWorker.bufferSize(recommendedWorkingSet: 64 << 20, availableMemory: nil), 32 << 20)
    }

    func testMemoryPlanAndDiskRoom() {
        let mb: UInt64 = 1 << 20
        XCTAssertEqual(MemoryLoadWorker.plannedBytes(freeBytes: 4096 * mb, cachedBytes: 0, pressure: .normal), 512 << 20)
        XCTAssertEqual(MemoryLoadWorker.plannedBytes(freeBytes: 400 * mb, cachedBytes: 0, pressure: .normal), 100 << 20)
        XCTAssertNil(MemoryLoadWorker.plannedBytes(freeBytes: 200 * mb, cachedBytes: 0, pressure: .normal))
        XCTAssertNil(MemoryLoadWorker.plannedBytes(freeBytes: 8192 * mb, cachedBytes: 0, pressure: .warning))
        XCTAssertFalse(DiskLoadWorker.hasRoom(availableBytes: nil))
        XCTAssertFalse(DiskLoadWorker.hasRoom(availableBytes: 2 << 30))
        XCTAssertTrue(DiskLoadWorker.hasRoom(availableBytes: 10 << 30))
        XCTAssertNotEqual(DiskLoadWorker.header(block: 1, generation: 1), DiskLoadWorker.header(block: 1, generation: 2))
    }
}

final class StressResultTests: XCTestCase {
    override class func setUp() { TestSupport.useTemporaryDataFolder() }

    private func result(_ kind: StressKind, end: StressEnd = .completed, duration: TimeInterval = 600) -> StressResult {
        var r = StressResult(plan: StressPlan(kind: kind), started: Date(timeIntervalSince1970: 1_800_000_000), duration: duration, end: end)
        r.maxCPU = 90; r.avgCPU = 80; r.maxGPU = 70; r.avgGPU = 60; r.throttledPercent = 5; r.cpuThreads = 9
        return r
    }

    func testRecordMapping() {
        XCTAssertEqual(result(.cpu).testRecords(machineID: "m").map(\.kind), ["cpu-stress"])
        XCTAssertEqual(result(.gpu).testRecords(machineID: "m").map(\.kind), ["gpu-stress"])
        XCTAssertEqual(result(.cpuGpu).testRecords(machineID: "m").map(\.kind), ["cpu-stress", "gpu-stress"])
        let sys = result(.system).testRecords(machineID: "m")
        XCTAssertEqual(sys.map(\.kind), ["system-stress"])
        XCTAssertEqual(sys.first?.maxTemperature, 90)
        XCTAssertEqual(sys.first?.machineID, "m")
        XCTAssertTrue(result(.cpu, duration: 19).testRecords(machineID: "m").isEmpty)
    }

    func testNotesAndPassed() {
        let safety = result(.cpu, end: .thermalSafety)
        XCTAssertTrue(safety.passed)
        XCTAssertEqual(safety.severity, .warning)
        XCTAssertEqual(safety.testRecords(machineID: "m").first?.note, "stopped-for-safety")
        XCTAssertEqual(result(.cpu, end: .sleep).testRecords(machineID: "m").first?.note, "stopped-by-sleep")
        let lost = result(.gpu, end: .deviceLost)
        XCTAssertFalse(lost.passed)
        XCTAssertEqual(lost.severity, .critical)
        XCTAssertEqual(lost.testRecords(machineID: "m").first?.note, "gpu-device-lost")
        var errs = result(.cpu)
        errs.cpuErrors = 2
        XCTAssertFalse(errs.passed)
        XCTAssertEqual(errs.testRecords(machineID: "m").first?.integrityErrors, 2)
        XCTAssertTrue(errs.verdict.contains("2"))
    }

    func testCodableRoundTrip() throws {
        let r = result(.system, end: .stoppedByUser)
        let data = try JSONEncoder().encode(r)
        XCTAssertEqual(try JSONDecoder().decode(StressResult.self, from: data), r)
    }

    func testReportDocument() {
        let r = result(.cpuGpu)
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let session = (0..<10).map { SessionPoint(time: t0.addingTimeInterval(Double($0) * 5), cpuTemp: 60 + Double($0), gpuTemp: 50, cpuLoad: 100, gpuLoad: 90) }
        let doc = StressReport.document(result: r, session: session, periods: [DateInterval(start: t0, duration: 30)])
        let ids = doc.sections.map(\.id)
        XCTAssertEqual(ids, ["stress.key", "stress.test", "stress.cpu", "stress.gpu", "stress.temps", "stress.load"])
        XCTAssertEqual(doc.overall?.severity, .ok)
        XCTAssertNotNil(doc.sections.first { $0.id == "stress.temps" }?.figure)

        let empty = StressReport.document(result: nil, session: [], periods: [])
        XCTAssertTrue(empty.sections.isEmpty)
        XCTAssertEqual(empty.overall?.severity, .notTested)

        let sys = StressReport.document(result: result(.system), session: [], periods: [])
        XCTAssertTrue(sys.sections.contains { $0.id == "stress.system" })
    }
}
