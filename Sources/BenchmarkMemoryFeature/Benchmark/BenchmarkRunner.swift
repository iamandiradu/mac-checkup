import Foundation
import AppKit
import CheckupCore

/// Benchmark state machine. Lives for the whole app session so a run survives navigation.
/// Order: processor, memory, (10 s cooling pause), graphics, storage. Esc / Cmd-. stops within a second.
@MainActor
final class BenchmarkRunner: ObservableObject {
    static let shared = BenchmarkRunner()

    enum Outcome: Equatable { case pending, running, done, failed(String), skipped(String), stopped }

    @Published private(set) var step: BenchStep?
    @Published private(set) var progress: Double = 0
    @Published private(set) var lastRun: BenchRun?
    @Published private(set) var running = false
    @Published private(set) var startedAt: Date?
    @Published private(set) var outcomes: [BenchTest: Outcome] = [:]
    @Published private(set) var liveRaw = RawBenchValues()
    @Published private(set) var plannedTests: [BenchTest] = []
    @Published private(set) var history: [BenchRun] = []
    /// Conditions at the start of the last run (amber pre-check tiles).
    @Published private(set) var lastConditions: PreCheckState?

    private var stop: StopFlag?
    private var task: Task<Void, Never>?
    private let keepAwake = KeepAwake(reason: "Mac Checkup benchmark")

    private init() {
        history = BenchmarkHistory.shared.runs
        lastRun = history.first
    }

    var timeLeft: Double? {
        guard running, let s = startedAt else { return nil }
        let total = plannedTests.reduce(0) { $0 + $1.expectedSeconds } + (plannedTests.contains(.graphics) && plannedTests.count > 1 ? 10 : 0)
        return max(0, total - Date().timeIntervalSince(s))
    }

    func start(tests: Set<BenchTest>, volume: URL?, highPowerForTest: Bool) {
        guard !running, !tests.isEmpty else { return }
        task = Task { await run(tests: tests, volume: volume, highPowerForTest: highPowerForTest) }
    }

    func cancel() {
        guard running else { return }
        stop?.set()
    }

    // MARK: Run

    func run(tests: Set<BenchTest>, volume: URL?, highPowerForTest: Bool) async {
        guard !running else { return }
        let order = BenchTest.runOrder.filter { tests.contains($0) }
        guard !order.isEmpty else { return }
        let flag = StopFlag()
        stop = flag
        running = true
        startedAt = Date()
        plannedTests = order
        outcomes = Dictionary(uniqueKeysWithValues: order.map { ($0, Outcome.pending) })
        liveRaw = RawBenchValues()
        progress = 0
        step = BenchStep(test: nil, phase: .preparing, subKey: "bench.sub.preparing", subIndex: 0, subCount: 0)
        AppRouter.shared.setTestRunning(true, on: .benchmark)
        SensorHub.shared.beginBoost()
        keepAwake.begin()
        defer {
            keepAwake.end()
            SensorHub.shared.endBoost()
            AppRouter.shared.setTestRunning(false, on: .benchmark)
        }

        // energy mode for the test
        var raised = false
        if highPowerForTest, let plan = await EnergyMode.readPlan() {
            raised = await EnergyMode.raise(plan)
        }
        PreCheckMonitor.shared.refresh(energyModeRaised: raised)
        var context = PreCheckMonitor.shared.state
        context.energyModeRaised = raised
        lastConditions = context

        // sensor timeline (1 s)
        let t0 = Date()
        let timeline = TimelineCollector()
        let sensorTask = Task.detached { [timeline] in
            for await snap in SensorHub.shared.subscribe() {
                if Task.isCancelled { break }
                timeline.add(snap, start: t0)
            }
        }
        defer { sensorTask.cancel() }

        let cores = max(1, MachineInfo.current.logicalCores)
        var raw = RawBenchValues()
        var errors: [BenchTest: String] = [:]
        var details: [String] = []
        var stepTimes: [(String, Double)] = []
        var chosenVolume: BenchVolume?
        var gpuName: String?
        var memPressureDuringTest = false
        let totalExpected = order.reduce(0) { $0 + $1.expectedSeconds }
        var doneExpected = 0.0

        for (i, test) in order.enumerated() {
            if flag.isSet { break }
            // cooling pause: before graphics (CPU and GPU share one chip), or when macOS already reports heat
            if i > 0 && (test == .graphics || ProcessInfo.processInfo.thermalState.rawValue >= 1) {
                timeline.step = "cooling"
                details.append("Cooling pause before \(test.rawValue): 10 s")
                for s in 0..<10 where !flag.isSet {
                    step = BenchStep(test: test, phase: .cooling, subKey: "bench.sub.cooling", subIndex: 0, subCount: 0,
                                     live: L.s("bench.run.coolingLeft", "{0} s", 10 - s))
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                }
                if flag.isSet { break }
            }
            timeline.step = test.rawValue
            outcomes[test] = .running
            let ts = Date()
            let base = doneExpected / totalExpected
            let share = test.expectedSeconds / totalExpected
            let report: @Sendable (String, Int, Int, Double?) -> Void = { key, idx, count, value in
                Task { @MainActor in
                    let r = BenchmarkRunner.shared
                    guard r.running else { return }
                    r.step = BenchStep(test: test, phase: .measuring, subKey: key, subIndex: idx, subCount: count, live: value.map { Format.number($0, decimals: $0 < 10 ? 2 : 0) })
                    r.progress = min(1, base + share * Double(max(0, idx - 1)) / Double(max(1, count)))
                }
            }
            switch test {
            case .processor:
                let r = await runProcessor(cores: cores, stop: flag, report: report)
                raw.merge(r.raw); details += r.details
            case .memory:
                let before = SensorHub.shared.latest?.memory.pressure ?? .normal
                let r = await runMemory(cores: cores, stop: flag, report: report)
                raw.merge(r)
                let after = SensorHub.shared.latest?.memory.pressure ?? .normal
                memPressureDuringTest = before != .normal || after != .normal
                if r.memReadGBps == nil && !flag.isSet { errors[.memory] = "bench.error.memory" }
            case .graphics:
                gpuName = await Task.detached(priority: .userInitiated) { GraphicsBenchInfoCache.info?.name }.value
                let r = await GraphicsBench.run(secondsPerTest: 4, stop: flag) { key, idx, v in report(key, idx, 3, v) }
                switch r {
                case .success(let g):
                    raw.gpuRenderFPS = g.renderFPS?.median; raw.gpuComputeScore = g.computeGFLOPS?.median; raw.gpuMemoryGBps = g.memoryGBps?.median
                    for (name, s) in [("render fps", g.renderFPS), ("compute GFLOPS", g.computeGFLOPS), ("memory GB/s", g.memoryGBps)] {
                        if let s { details.append(String(format: "GPU %@: median %.1f · min %.1f · max %.1f · %d batches", locale: Locale(identifier: "en_US_POSIX"), name, s.median, s.min, s.max, s.batches)) }
                    }
                    if g.renderFPS == nil && g.computeGFLOPS == nil && g.memoryGBps == nil { errors[.graphics] = "bench.error.graphics" }
                case .failure(.stopped): break
                case .failure(let e):
                    errors[.graphics] = "bench.error.graphics"; details.append("Graphics failed: \(e)")
                }
            case .storage:
                let vols = await Task.detached(priority: .userInitiated) { VolumeInfo.benchVolumes() }.value
                let vol = vols.first { $0.url.path == volume?.path } ?? vols.first
                chosenVolume = vol
                if let vol {
                    let r = await StorageBench.run(volume: vol, stop: flag) { key, idx, v in report(key, idx, 3, v) }
                    switch r {
                    case .success(let s):
                        raw.diskSeqReadMBps = s.seqReadMBps; raw.diskSeqWriteMBps = s.seqWriteMBps
                        raw.disk4KReadIOPS = s.randReadIOPS; raw.disk4KWriteIOPS = s.randWriteIOPS; raw.diskWriteHoldRatio = s.writeHoldRatio
                        details.append("Storage volume: \(vol.name) (\(vol.isInternal ? "internal" : "external")\(vol.protocolName.map { ", " + $0 } ?? ""))")
                    case .failure(.notEnoughSpace(let free, let needed)):
                        errors[.storage] = "bench.error.space|\(Format.bytes(free))|\(Format.bytes(needed))"
                    case .failure(.stopped): break
                    case .failure(let e):
                        errors[.storage] = "bench.error.storage"; details.append("Storage failed: \(e)")
                    }
                } else {
                    errors[.storage] = "bench.error.noVolume"
                }
            }
            stepTimes.append((test.rawValue, Date().timeIntervalSince(ts)))
            doneExpected += test.expectedSeconds
            progress = min(1, doneExpected / totalExpected)
            if flag.isSet { outcomes[test] = .stopped }
            else if let e = errors[test] { outcomes[test] = test == .storage && e.hasPrefix("bench.error.space") ? .skipped(e) : .failed(e) }
            else { outcomes[test] = .done }
            liveRaw = raw
        }

        // finish
        step = BenchStep(test: nil, phase: .cleaning, subKey: "bench.sub.finishing", subIndex: 0, subCount: 0)
        let rows = timeline.rows
        let cpuRows = rows.filter { $0.step == BenchTest.processor.rawValue }
        let cpuSamples = timeline.cpuSamples(step: BenchTest.processor.rawValue)
        context.thermalSlowdown = Scoring.thermalSlowdown(cpuSamples)
        context.memoryPressureDuringTest = memPressureDuringTest
        if let v = chosenVolume {
            context.storageExternal = !v.isInternal
            context.storageVolumeFull = v.totalBytes > 0 && Double(v.freeBytes) / Double(v.totalBytes) < 0.1
        }
        let suspects = Scoring.suspects(raw: raw, context: context)
        let tested = order.filter { outcomes[$0] == .done }
        let marks = Scoring.marks(raw: raw, suspects: suspects, tests: tested)
        let m = MachineInfo.current
        var run = BenchRun(machine: "\(m.chipName) · \(Format.bytes(m.physicalMemoryBytes))", raw: raw, marks: marks,
                           general: Scoring.general(marks), notes: Self.noteKeys(context))
        run.duration = Date().timeIntervalSince(t0)
        run.cancelled = flag.isSet
        run.suspects = suspects
        run.testErrors = errors
        run.tested = order
        run.maxCPUTemp = rows.compactMap(\.cpuC).max()
        run.maxGPUTemp = rows.filter { $0.step == BenchTest.graphics.rawValue }.compactMap(\.gpuC).max()
        run.thermalSlowdown = cpuRows.isEmpty ? nil : context.thermalSlowdown
        run.cpuPeakMHz = cpuSamples.compactMap(\.mhz).max()
        run.cpuMaxMHz = cpuSamples.compactMap(\.maxMHz).max()
        run.volumeName = chosenVolume?.name
        run.gpuName = gpuName
        run.conditions = context
        lastConditions = context

        let model = m.marketingName ?? m.modelIdentifier
        let text = BenchmarkHistory.recordText(run: run, model: model, details: details, stepTimes: stepTimes, timeline: rows)
        if let file = BenchmarkHistory.shared.writeRecord(text, date: run.date) { run.recordFile = file.path }
        AppLog.section("Benchmark", [("general", Format.number(run.general, decimals: 1)), ("cancelled", "\(run.cancelled)"),
                                     ("marks", marks.map { "\($0.key.rawValue)=\($0.value)" }.sorted().joined(separator: " "))])
        if !run.cancelled || !marks.isEmpty {
            BenchmarkHistory.shared.add(run)
            history = BenchmarkHistory.shared.runs
        }
        if !run.cancelled {
            TestResultStore.shared.save(TestRecord(kind: "benchmark", durationSeconds: run.duration, passed: (raw.cpuCalcErrors ?? 0) == 0,
                                                   integrityErrors: raw.cpuCalcErrors ?? 0, maxTemperature: run.maxCPUTemp,
                                                   note: "general \(Format.number(run.general, decimals: 1))"))
            _ = NotificationHub.shared.post(AppNotification(kind: .testFinished, severity: .ok,
                                                            title: L.s("bench.notify.title", "Benchmark finished"),
                                                            body: L.s("bench.notify.body", "General mark {0} · {1}", Format.number(run.general, decimals: 1), Scoring.performanceClass(run.general).title),
                                                            page: .benchmark))
        }
        lastRun = run
        if raised, let rec = ChangeJournal.shared.record(forKey: EnergyMode.journalKey) {
            _ = await EnergyMode.revert(rec)
        }
        PreCheckMonitor.shared.refresh(energyModeRaised: false)
        PreCheckMonitor.shared.refreshSpace()
        step = nil
        progress = 1
        running = false
        stop = nil
    }

    nonisolated static func noteKeys(_ s: PreCheckState) -> [String] {
        PreChecks.evaluate(s).filter { !$0.ok }.map { ([$0.titleKey] + $0.args).joined(separator: "|") }
    }

    // MARK: Components

    private struct CPUResult { var raw = RawBenchValues(); var details: [String] = [] }

    private func runProcessor(cores: Int, stop: StopFlag, report: @escaping @Sendable (String, Int, Int, Double?) -> Void) async -> CPUResult {
        var out = CPUResult()
        report("bench.sub.cpuSingle", 1, 4, nil)
        let mb1 = await CPUBench.mandelbrotWork(duration: 3, threads: 1, stop: stop)
        let fft1 = await CPUBench.fftRate(duration: 2, threads: 1, stop: stop)
        if stop.isSet { return out }
        let single = CPUBench.points(mandelbrotWork: mb1, fftPerSecond: fft1.perSecond)
        out.raw.cpuSingle = single
        report("bench.sub.cpuMulti", 2, 4, single)
        let buckets = PerSecondCounter(seconds: 3)
        let mb = await CPUBench.mandelbrotWork(duration: 3, threads: cores, stop: stop, perSecond: buckets)
        let fft = await CPUBench.fftRate(duration: 2, threads: cores, stop: stop)
        if stop.isSet { return out }
        let multi = CPUBench.points(mandelbrotWork: mb, fftPerSecond: fft.perSecond)
        out.raw.cpuMulti = multi
        out.raw.cpuCalcErrors = fft1.mismatches + fft.mismatches
        let b = buckets.perSecond
        let early = b.count >= 2 ? Double(b[0] + b[1]) / 2 : mb
        out.details.append(String(format: "Mandelbrot %.0f iterations/s (÷ %.0f) · FFT %.0f ops/s (÷ %.0f) · 1 thread · FFT mismatches %d",
                                  locale: Locale(identifier: "en_US_POSIX"), mb1, CPUBench.mandelbrotNorm, fft1.perSecond, CPUBench.fftNorm, fft1.mismatches))
        out.details.append(String(format: "Mandelbrot %.0f iterations/s · FFT %.0f ops/s · %d threads · FFT mismatches %d · all / one = %.2f",
                                  locale: Locale(identifier: "en_US_POSIX"), mb, fft.perSecond, cores, fft.mismatches, single > 0 ? multi / single : 0))
        report("bench.sub.compress", 3, 4, multi)
        let sample = CPUBench.compressionSample()
        let comp = await CPUBench.compressionRate(duration: 3, threads: cores, stop: stop, sample: sample)
        if stop.isSet { return out }
        out.raw.cpuCompressMBps = comp
        report("bench.sub.sustained", 4, 4, comp)
        let late = await CPUBench.mandelbrotWork(duration: 4, threads: cores, stop: stop)
        if stop.isSet { return out }
        out.raw.cpuSustainedRatio = CPUBench.sustainedRatio(early: early, late: late)
        out.details.append(String(format: "Processor under load: first 2 s %.0f /s · later %.0f /s · kept %.0f %%", locale: Locale(identifier: "en_US_POSIX"),
                                  early, late, (out.raw.cpuSustainedRatio ?? 0) * 100))
        return out
    }

    private func runMemory(cores: Int, stop: StopFlag, report: @escaping @Sendable (String, Int, Int, Double?) -> Void) async -> RawBenchValues {
        var raw = RawBenchValues()
        report("bench.sub.bandwidth", 1, 2, nil)
        let bytes = MemoryBench.bufferBytes(physicalMemory: MachineInfo.current.physicalMemoryBytes)
        if let bw = await MemoryBench.bandwidth(bytes: bytes, threads: cores, secondsPerTest: 1.5, stop: stop) {
            raw.memReadGBps = bw.readGBps; raw.memWriteGBps = bw.writeGBps; raw.memCopyGBps = bw.copyGBps
        }
        if stop.isSet { return raw }
        report("bench.sub.latency", 2, 2, raw.memReadGBps)
        raw.memLatencyNs = await MemoryBench.latency(stop: stop)
        return raw
    }

    // MARK: Copy results

    /// Plain-text summary for "Copy results".
    nonisolated static func summaryText(_ run: BenchRun) -> String {
        var lines: [String] = []
        lines.append(L.s("bench.copy.title", "Mac Checkup benchmark · {0}", Format.date(run.date, time: true)))
        lines.append(run.machine)
        if run.general > 0 {
            let c = Scoring.performanceClass(run.general)
            lines.append(L.s("bench.copy.general", "General mark: {0} — {1} ({2})", Format.number(run.general, decimals: 1), c.title, c.goodFor))
        }
        if run.cancelled { lines.append(L.s("bench.run.stopped", "Test stopped")) }
        let suspectFields = Set(run.suspects.map(\.field))
        for t in BenchTest.runOrder where run.tested.contains(t) {
            let mark = run.marks[t].map { Format.number($0, decimals: 1) } ?? "–"
            lines.append("\(t.title): \(mark)")
            for (field, _) in Scoring.fields(t) {
                if let v = Scoring.valueText(field, raw: run.raw) {
                    lines.append("  \(Scoring.fieldTitle(field)): \(v)\(suspectFields.contains(field) ? " (?)" : "")")
                }
            }
            if let e = run.testErrors[t] { lines.append("  " + errorText(e)) }
        }
        if !run.notes.isEmpty {
            lines.append(L.s("bench.result.conditions", "Tested in conditions that lower the marks"))
            for n in run.notes { lines.append("  " + noteText(n)) }
        }
        lines.append(L.s("bench.estimates", "Marks are first estimates for Apple silicon and are not comparable with SMD Win marks."))
        return lines.joined(separator: "\n")
    }

    nonisolated static func noteText(_ note: String) -> String {
        let parts = note.split(separator: "|").map(String.init)
        guard let key = parts.first else { return note }
        return PreChecks.title(PreCheckTile(id: .power, ok: false, titleKey: key, hintKey: "", args: Array(parts.dropFirst())))
    }

    nonisolated static func errorText(_ e: String) -> String {
        let parts = e.split(separator: "|").map(String.init)
        switch parts.first ?? "" {
        case "bench.error.space":
            return L.s("bench.error.space", "Storage test skipped: {0} free, {1} needed (the test file plus a safety reserve).",
                       parts.count > 1 ? parts[1] : "", parts.count > 2 ? parts[2] : "")
        case "bench.error.noVolume": return L.s("bench.error.noVolume", "Storage test skipped: no writable volume was found.")
        case "bench.error.storage": return L.s("bench.error.storage", "The storage test could not run on this volume.")
        case "bench.error.graphics": return L.s("bench.error.graphics", "The graphics test could not run.")
        case "bench.error.memory": return L.s("bench.error.memory", "The memory test could not allocate its buffer.")
        default: return e
        }
    }

    static func copy(_ run: BenchRun) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(summaryText(run), forType: .string)
    }
}

/// Collects the 1-second sensor timeline of a run (thread-safe; fed from the SensorHub stream).
final class TimelineCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var _rows: [BenchmarkHistory.TimelineRow] = []
    private var _samples: [(step: String, sample: Scoring.CPUSample)] = []
    private var _step = "start"
    private var lastT = -1.0

    var step: String {
        get { lock.lock(); defer { lock.unlock() }; return _step }
        set { lock.lock(); _step = newValue; lock.unlock() }
    }

    func add(_ s: SensorSnapshot, start: Date) {
        let t = s.time.timeIntervalSince(start)
        lock.lock(); defer { lock.unlock() }
        guard t - lastT >= 0.9 else { return }
        lastT = t
        let p = s.cluster(.performance), e = s.cluster(.efficiency)
        _rows.append(BenchmarkHistory.TimelineRow(t: t, step: _step, cpuC: s.cpuTemp, cpuMHz: p?.mhz, eMHz: e?.mhz, cpuLoad: s.cpuLoad, cpuW: s.cpuPower,
                                                  gpuC: s.gpuTemp, gpuMHz: s.gpuMHz, gpuLoad: s.gpuLoad, gpuW: s.gpuPower))
        _samples.append((_step, Scoring.CPUSample(mhz: p?.mhz, maxMHz: p?.maxMHz, celsius: s.cpuTemp, thermalPressure: s.thermalPressure.rawValue)))
    }

    var rows: [BenchmarkHistory.TimelineRow] { lock.lock(); defer { lock.unlock() }; return _rows }

    func cpuSamples(step: String) -> [Scoring.CPUSample] {
        lock.lock(); defer { lock.unlock() }
        return _samples.filter { $0.step == step }.map(\.sample)
    }
}
