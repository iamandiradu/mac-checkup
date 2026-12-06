import Foundation
import Darwin
import CheckupCore

enum MemoryTestLevel: String, Codable, Sendable { case basic, advanced }

enum MemTestStep: String, Codable, CaseIterable, Sendable {
    case bandwidth, latency, integrity, walking, fullScan

    static func steps(for level: MemoryTestLevel) -> [MemTestStep] {
        level == .basic ? [.bandwidth, .latency, .integrity, .walking] : allCases
    }

    var title: String {
        switch self {
        case .bandwidth: return L.s("bench.mem.step.bandwidth", "Bandwidth")
        case .latency: return L.s("bench.mem.step.latency", "Latency")
        case .integrity: return L.s("bench.mem.step.integrity", "Integrity")
        case .walking: return L.s("bench.mem.step.walking", "Walking bit")
        case .fullScan: return L.s("bench.mem.step.fullScan", "Full memory scan")
        }
    }
}

struct MemoryStepResult: Codable, Equatable, Sendable {
    enum Status: String, Codable, Sendable { case passed, failed, skipped, stopped, measured }
    var step: MemTestStep
    var status: Status
    var testedBytes: UInt64 = 0
    var errors: Int = 0
    var gbps: Double?
    var writeGBps: Double?
    var latencyNs: Double?
    var sectors: Int?
    var noteKey: String?
}

struct MemoryTestResult: Codable, Equatable, Sendable {
    var level: MemoryTestLevel
    var testedBytes: UInt64
    var passes: Int
    var errors: [MemoryError]
    var duration: Double
    var stopped: Bool
    var date: Date = Date()
    var errorCount: Int = 0
    var steps: [MemoryStepResult] = []
    /// Why the test stopped early (memory pressure, not enough memory), localization key.
    var abortKey: String?

    var passed: Bool { errorCount == 0 && !stopped }
    var passedSteps: Int { steps.filter { $0.status == .passed || $0.status == .measured }.count }
}

/// One anonymous private mapping, touched and (when the limit allows) wired so the test hits real memory, not swap.
final class MappedBlock: @unchecked Sendable {
    let base: UnsafeMutableRawPointer
    let bytes: Int
    let locked: Bool

    init?(bytes: Int) {
        guard bytes > 0, let p = mmap(nil, bytes, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0), p != MAP_FAILED else { return nil }
        base = p
        self.bytes = bytes
        memset(p, 0, bytes)                      // touch every page
        locked = mlock(p, bytes) == 0            // optional; fails soft above the wired limit
    }

    var words: UnsafeMutableBufferPointer<UInt64> {
        UnsafeMutableBufferPointer(start: base.bindMemory(to: UInt64.self, capacity: bytes / 8), count: bytes / 8)
    }

    deinit {
        if locked { munlock(base, bytes) }
        munmap(base, bytes)                      // memory handed back to the OS at once
    }
}

/// Basic / Advanced user-space memory test sequence (SMD Win RamTests): bandwidth, latency, integrity (6 classic
/// patterns), walking bit, and (Advanced) a full scan of most of the currently available memory. Stops at once when
/// memory pressure turns warning or critical. A user-space test covers only memory that is free now.
@MainActor
final class MemoryTestRunner: ObservableObject {
    static let shared = MemoryTestRunner()
    nonisolated static let resultFile = "memory-test-last.json"

    @Published private(set) var running = false
    @Published private(set) var progress: Double = 0
    @Published private(set) var result: MemoryTestResult?
    @Published private(set) var level: MemoryTestLevel = .basic
    @Published private(set) var currentStep: MemTestStep?
    @Published private(set) var detail: String?
    @Published private(set) var liveSteps: [MemoryStepResult] = []

    private var stopFlag: StopFlag?
    private var pressureSource: DispatchSourceMemoryPressure?
    private let abort = AbortReason()
    private let keepAwake = KeepAwake(reason: "Mac Checkup memory test")

    static var resultURL: URL { AppPaths.benchmark.appendingPathComponent(resultFile) }

    private init() {
        result = AppPaths.readJSON(MemoryTestResult.self, from: Self.resultURL)
    }

    nonisolated static let reserve: UInt64 = 1_610_612_736          // 1.5 GB left for the system and apps
    nonisolated static let chunk: UInt64 = 128 * 1024 * 1024

    /// Bytes a test may claim: 75 % of the available memory minus a 1.5 GB reserve, at most half of the total,
    /// rounded down to 16 MB; 0 under memory pressure. Pure.
    nonisolated static func testableBytes(free: UInt64, total: UInt64, pressure: MemoryPressure) -> UInt64 {
        guard pressure == .normal else { return 0 }
        let budget = Double(free) * 0.75 - Double(reserve)
        guard budget > 0 else { return 0 }
        let capped = min(UInt64(budget), total / 2)
        return capped / (16 * 1024 * 1024) * (16 * 1024 * 1024)
    }

    /// Sizes the user can choose for the integrity and walking-bit steps (SMD Win: 64 / 256 / 512 MB, up to 1 GB).
    nonisolated static let integrityChoicesMB: [Int] = [64, 256, 512, 1024]
    nonisolated static let defaultIntegrityMB = 256

    /// Integrity block: the chosen size (256 MB by default), smaller when less is available (the caller skips under 64 MB). Pure.
    nonisolated static func integrityBytes(testable: UInt64, requestedMB: Int = defaultIntegrityMB) -> UInt64 {
        let mb = integrityChoicesMB.contains(requestedMB) ? requestedMB : defaultIntegrityMB
        return min(UInt64(mb) * 1024 * 1024, testable)
    }

    /// Number of blocks for `bytes`: at most 128 MB each (so Stop answers quickly), at least 4. Pure.
    nonisolated static func integrityChunks(bytes: UInt64) -> Int {
        max(4, Int((bytes + chunk - 1) / chunk))
    }

    /// Integrity size chosen on the RAM page (persisted).
    @Published var integrityMB: Int = SettingsStore.shared.value("benchmark-memory.integrityMB", default: MemoryTestRunner.defaultIntegrityMB) {
        didSet { SettingsStore.shared.setValue("benchmark-memory.integrityMB", integrityMB) }
    }

    static func currentPressure() -> MemoryPressure {
        Sysctl.int("kern.memorystatus_vm_pressure_level").flatMap(MemoryPressure.init(rawValue:)) ?? .normal
    }

    static func availableBytes() -> UInt64 {
        CompressionStats.read()?.availableBytes ?? (SensorHub.shared.latest.map { $0.memory.freeBytes + $0.memory.cachedBytes } ?? 0)
    }

    /// nil when a test can run now, else the localization key of the reason.
    static func blocker() -> String? {
        let pressure = currentPressure()
        if pressure != .normal { return "bench.mem.test.blocked.pressure" }
        let t = testableBytes(free: availableBytes(), total: MachineInfo.current.physicalMemoryBytes, pressure: pressure)
        if t < 64 * 1024 * 1024 { return "bench.mem.test.blocked.space" }
        return nil
    }

    func start(_ level: MemoryTestLevel) {
        guard !running else { return }
        Task { await run(level) }
    }

    func stop() { stopFlag?.set() }

    // MARK: Sequence

    private func run(_ level: MemoryTestLevel) async {
        if let b = Self.blocker() {
            result = MemoryTestResult(level: level, testedBytes: 0, passes: 0, errors: [], duration: 0, stopped: true, abortKey: b)
            return
        }
        let flag = StopFlag()
        stopFlag = flag
        abort.clear()
        self.level = level
        running = true
        progress = 0
        liveSteps = []
        AppRouter.shared.setTestRunning(true, on: .memory)
        keepAwake.begin()
        startPressureWatch(flag)
        let t0 = Date()
        let steps = MemTestStep.steps(for: level)
        let errorLog = MemoryErrorLog()
        var tested: UInt64 = 0
        var passes = 0
        let cores = max(1, MachineInfo.current.performanceCores > 0 ? MachineInfo.current.performanceCores : MachineInfo.current.logicalCores)

        for (i, step) in steps.enumerated() {
            currentStep = step
            detail = nil
            progress = Double(i) / Double(steps.count)
            if flag.isSet {
                liveSteps.append(MemoryStepResult(step: step, status: .stopped)); continue
            }
            var r = MemoryStepResult(step: step, status: .passed)
            switch step {
            case .bandwidth:
                let bytes = MemoryBench.bufferBytes(physicalMemory: MachineInfo.current.physicalMemoryBytes)
                if let bw = await MemoryBench.bandwidth(bytes: bytes, threads: MachineInfo.current.logicalCores, secondsPerTest: 1.5, stop: flag) {
                    r.status = .measured; r.gbps = bw.readGBps; r.writeGBps = bw.writeGBps
                } else { r.status = flag.isSet ? .stopped : .skipped }
            case .latency:
                if let ns = await MemoryBench.latency(stop: flag) { r.status = .measured; r.latencyNs = ns }
                else { r.status = flag.isSet ? .stopped : .skipped }
            case .integrity, .walking:
                let testable = Self.testableBytes(free: Self.availableBytes(), total: MachineInfo.current.physicalMemoryBytes, pressure: Self.currentPressure())
                let bytes = Self.integrityBytes(testable: testable, requestedMB: integrityMB)
                guard bytes >= 64 * 1024 * 1024 else { r.status = .skipped; r.noteKey = "bench.mem.test.blocked.space"; break }
                let kinds: [MemoryPatterns.Kind] = step == .integrity ? MemoryPatterns.Kind.integrity : [.walking]
                let out = await Self.runPatterns(totalBytes: bytes, chunks: Self.integrityChunks(bytes: bytes), kinds: kinds, threads: cores, stop: flag, log: errorLog) { done, total in
                    Task { @MainActor in
                        let me = MemoryTestRunner.shared
                        me.progress = (Double(i) + Double(done) / Double(max(1, total))) / Double(steps.count)
                        me.detail = L.s("bench.mem.test.chunk", "Block {0} of {1}", done, total)
                    }
                }
                r.testedBytes = out.bytes; r.errors = out.errors
                tested = max(tested, out.bytes)
                passes += kinds.count
                r.status = flag.isSet ? .stopped : (out.errors > 0 ? .failed : .passed)
            case .fullScan:
                let out = await fullScan(stop: flag, log: errorLog, cores: cores, stepIndex: i, stepCount: steps.count)
                r.testedBytes = out.bytes; r.errors = out.errors; r.sectors = out.sectors; r.noteKey = out.noteKey
                tested = max(tested, out.bytes)
                passes += 6
                r.status = out.bytes == 0 ? (flag.isSet ? .stopped : .skipped) : (out.errors > 0 ? .failed : (flag.isSet ? .stopped : .passed))
            }
            liveSteps.append(r)
        }

        stopPressureWatch()
        keepAwake.end()
        AppRouter.shared.setTestRunning(false, on: .memory)
        var res = MemoryTestResult(level: level, testedBytes: tested, passes: passes, errors: errorLog.errors,
                                   duration: Date().timeIntervalSince(t0), stopped: flag.isSet)
        res.errorCount = errorLog.count
        res.steps = liveSteps
        res.abortKey = abort.key
        result = res
        try? AppPaths.writeJSON(res, to: Self.resultURL)
        TestResultStore.shared.save(TestRecord(kind: "memory-test", durationSeconds: res.duration, passed: res.passed,
                                               integrityErrors: res.errorCount,
                                               note: "\(level.rawValue) · \(Format.bytes(tested))\(res.stopped ? " · stopped" : "")"))
        if !res.stopped {
            _ = NotificationHub.shared.post(AppNotification(kind: .testFinished, severity: res.passed ? .ok : .critical,
                                                            title: L.s("bench.mem.notify.title", "Memory test finished"),
                                                            body: res.passed ? L.s("bench.mem.result.passed", "No errors found in {0} of memory.", Format.bytes(tested))
                                                                             : L.s("bench.mem.result.failed", "{0} memory errors found.", res.errorCount),
                                                            page: .memory))
        }
        AppLog.section("Memory test", [("level", level.rawValue), ("tested", Format.bytes(tested)), ("errors", "\(res.errorCount)"), ("stopped", "\(res.stopped)")])
        currentStep = nil
        detail = nil
        progress = 1
        running = false
        stopFlag = nil
    }

    // MARK: Pattern runs

    /// Runs `kinds` over `chunks` blocks of `totalBytes / chunks`, blocks in parallel. Returns tested bytes and errors.
    nonisolated static func runPatterns(totalBytes: UInt64, chunks: Int, kinds: [MemoryPatterns.Kind], threads: Int, stop: StopFlag,
                                        log: MemoryErrorLog, progress: @escaping @Sendable (Int, Int) -> Void) async -> (bytes: UInt64, errors: Int) {
        let per = Int(totalBytes) / max(1, chunks) / 16384 * 16384
        guard per > 0 else { return (0, 0) }
        let done = PerSecondCounter(seconds: 0)
        let errs = PerSecondCounter(seconds: 0)
        let bytes = PerSecondCounter(seconds: 0)
        let workers = max(1, min(threads, chunks))
        await runParallel(threads: workers) { worker in
            var c = worker
            while c < chunks && !stop.isSet {
                guard let block = MappedBlock(bytes: per) else { c += workers; continue }
                let w = block.words
                for k in kinds where !stop.isSet {
                    let n = k.run(w, seed: UInt64(c) &+ 0x5EED, report: { idx, e, a in
                        log.add(MemoryError(pattern: k.rawValue, offset: UInt64(c * per + idx * 8), expected: e, actual: a))
                    })
                    errs.addTotal(n)
                }
                if !stop.isSet { bytes.addTotal(per) }
                done.addTotal(1)
                progress(done.total, chunks)
                c += workers
            }
        }
        return (UInt64(bytes.total), errs.total)
    }

    private struct ScanOutcome { var bytes: UInt64; var errors: Int; var sectors: Int; var noteKey: String? }

    /// Advanced step 5: sectors of 128 MB up to the testable budget, kept referenced so different pages are tested.
    /// Phase 1 per sector: all-0, all-1, checkerboard + complement. Phase 2 on all threads at once: own address,
    /// random data, moving inversions.
    private func fullScan(stop: StopFlag, log: MemoryErrorLog, cores: Int, stepIndex: Int, stepCount: Int) async -> ScanOutcome {
        let budget = Self.testableBytes(free: Self.availableBytes(), total: MachineInfo.current.physicalMemoryBytes, pressure: Self.currentPressure())
        let sectorCount = Int(budget / Self.chunk)
        guard sectorCount > 0 else { return ScanOutcome(bytes: 0, errors: 0, sectors: 0, noteKey: "bench.mem.test.blocked.space") }
        var sectors: [MappedBlock] = []
        var note: String?
        var errors = 0
        // allocate + phase 1, sector by sector, watching pressure
        for s in 0..<sectorCount {
            if stop.isSet { break }
            if Self.currentPressure() != .normal { note = "bench.mem.test.abort.pressure"; abort.set(note!); stop.set(); break }
            detail = L.s("bench.mem.test.sector", "Sector {0} of {1}", s + 1, sectorCount)
            progress = (Double(stepIndex) + 0.5 * Double(s + 1) / Double(sectorCount)) / Double(stepCount)
            let base = UInt64(s) * Self.chunk
            // allocation (touch every page + mlock) and phase 1 run off the main thread
            let out: (block: MappedBlock?, errors: Int) = await Task.detached(priority: .userInitiated) {
                guard let block = MappedBlock(bytes: Int(MemoryTestRunner.chunk)) else { return (nil, 0) }
                let w = block.words
                var n = 0
                for k in [MemoryPatterns.Kind.zeros, .ones, .checkerboard] where !stop.isSet {
                    n += k.run(w, seed: 1, report: { idx, e, a in log.add(MemoryError(pattern: k.rawValue, offset: base + UInt64(idx * 8), expected: e, actual: a)) })
                }
                return (block, n)
            }.value
            guard let block = out.block else { note = "bench.mem.test.abort.alloc"; break }
            sectors.append(block)
            errors += out.errors
        }
        // phase 2: all threads at once over every sector
        if !stop.isSet && !sectors.isEmpty {
            detail = L.s("bench.mem.test.allThreads", "All threads at once")
            let list = sectors
            let errs = PerSecondCounter(seconds: 0)
            let n = list.count
            await runParallel(threads: min(cores, n)) { worker in
                var s = worker
                while s < n && !stop.isSet {
                    let w = list[s].words
                    let base = UInt64(s) * MemoryTestRunner.chunk
                    for k in [MemoryPatterns.Kind.address, .random, .inversions] where !stop.isSet {
                        errs.addTotal(k.run(w, seed: UInt64(s) &* 7919, report: { idx, e, a in
                            log.add(MemoryError(pattern: k.rawValue, offset: base + UInt64(idx * 8), expected: e, actual: a))
                        }))
                    }
                    s += min(cores, n)
                }
            }
            errors += errs.total
        }
        let bytes = UInt64(sectors.count) * Self.chunk
        sectors.removeAll()   // hand memory back
        return ScanOutcome(bytes: bytes, errors: errors, sectors: sectorCount, noteKey: note)
    }

    // MARK: Pressure watch

    private func startPressureWatch(_ flag: StopFlag) {
        let src = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .global(qos: .userInitiated))
        let abort = self.abort
        src.setEventHandler {
            abort.set("bench.mem.test.abort.pressure")
            flag.set()
        }
        src.resume()
        pressureSource = src
    }

    private func stopPressureWatch() {
        pressureSource?.cancel()
        pressureSource = nil
    }

    // MARK: Texts

    nonisolated static func noteText(_ key: String) -> String {
        switch key {
        case "bench.mem.test.blocked.pressure": return L.s("bench.mem.test.blocked.pressure", "Not possible now: memory is under pressure. Close some apps and try again.")
        case "bench.mem.test.blocked.space": return L.s("bench.mem.test.blocked.space", "Not enough free memory for a safe test. Close some apps and run it again.")
        case "bench.mem.test.abort.pressure": return L.s("bench.mem.test.abort.pressure", "Stopped early: memory pressure rose, so the test gave the memory back. The sectors checked so far are reported.")
        case "bench.mem.test.abort.alloc": return L.s("bench.mem.test.abort.alloc", "macOS gave no more memory; the sectors checked so far are reported.")
        default: return key
        }
    }
}

/// Thread-safe holder of the abort reason.
final class AbortReason: @unchecked Sendable {
    private let lock = NSLock()
    private var _key: String?
    func set(_ k: String) { lock.lock(); if _key == nil { _key = k }; lock.unlock() }
    func clear() { lock.lock(); _key = nil; lock.unlock() }
    var key: String? { lock.lock(); defer { lock.unlock() }; return _key }
}
