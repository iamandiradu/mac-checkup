import Foundation
import AppKit
import Combine
import CheckupCore

/// Owns the running stress test: plan, state machine, timers, shared auto-stop deadline, thermal safety stop,
/// sleep handling, live statistics and the result. Lives for the whole app session, so leaving the page does
/// not stop a test; quitting the app does (`onTerminate`).
@MainActor
public final class StressController: ObservableObject {
    public static let shared = StressController()

    /// Plan chosen in the plan bar (persisted).
    @Published var plan: StressPlan {
        didSet { SettingsStore.shared.setValue("thermal-stress.plan", plan) }
    }
    @Published public private(set) var running: StressPlan?
    @Published public private(set) var elapsed: TimeInterval = 0
    @Published public private(set) var live = StressLiveStats()
    @Published public private(set) var lastResult: StressResult?
    /// Message shown at the top of the page (result toast, sleep notice). Raw values; texts built in views.
    @Published var toast: Toast?
    /// Periods with a test running (red marks under the charts).
    @Published private(set) var testPeriods: [DateInterval] = []
    /// What each entry of `testPeriods` loaded (same order), so a GPU-only test is not marked on CPU charts.
    @Published private(set) var testKinds: [StressKind] = []
    @Published private(set) var startedAt: Date?

    struct Toast: Equatable, Identifiable {
        var id = UUID()
        var severity: Severity
        var text: String
    }

    private final class Run: @unchecked Sendable {
        let id = UUID()
        let plan: StressPlan
        let start = Date()
        let startMono = MonoClock.now()
        let stopFlag = StopFlag()
        let lock = NSLock()
        var cpu: CPUStressWorker?
        var gpu: GPUStressWorker?
        var memory: MemoryLoadWorker?
        var disk: DiskLoadWorker?
        var gpuStartFailure: GPUStressWorker.Failure?
        init(plan: StressPlan) { self.plan = plan }
        func set(_ f: (Run) -> Void) { lock.lock(); f(self); lock.unlock() }
        func workers() -> (CPUStressWorker?, GPUStressWorker?, MemoryLoadWorker?, DiskLoadWorker?) {
            lock.lock(); defer { lock.unlock() }; return (cpu, gpu, memory, disk)
        }
    }

    private var run: Run?
    private var timer: Timer?
    private var sensorSub: AnyCancellable?
    private var observers: [NSObjectProtocol] = []
    private let keepAwake = KeepAwake(reason: "Mac Checkup stress test")
    // Accumulators for the running test.
    private var cpuTemps = RunningStats()
    private var gpuTemps = RunningStats()
    private var sampleCount = 0
    private var throttledCount = 0
    private var throttleReasons: [ThrottleKind: Int] = [:]
    private var referenceMHz: Double?
    private var secondsAbove: Double = 0
    private var lastGPUWork: (UInt64, Double)?
    private var lastDiskBytes: (UInt64, Double)?
    private var sleptDuringTest = false

    private init() {
        plan = SettingsStore.shared.value("thermal-stress.plan", default: StressPlan())
        lastResult = StressResultFile.load()
        let nc = NSWorkspace.shared.notificationCenter
        observers.append(nc.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { StressController.shared.handleSleep() }
        })
        observers.append(nc.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { StressController.shared.handleWake() }
        })
    }

    var isRunning: Bool { running != nil }

    /// Total length of the current plan's deadline (nil = until stopped).
    var total: TimeInterval? { running?.stop.seconds }

    // MARK: Start / stop

    public func start(_ plan: StressPlan) {
        guard run == nil else { return }
        let r = Run(plan: plan)
        run = r
        running = plan          // the button flips to Stop before the load starts
        elapsed = 0
        startedAt = r.start
        live = StressLiveStats()
        resetAccumulators()
        toast = nil
        testPeriods.append(DateInterval(start: r.start, duration: 0))
        testKinds.append(plan.kind)
        if testPeriods.count > 100 { testPeriods.removeFirst(); testKinds.removeFirst() }
        keepAwake.begin()
        SensorHub.shared.beginBoost()
        AppRouter.shared.setTestRunning(true, on: .thermal)
        AppLog.info("Stress test started: \(plan.kind.rawValue) \(plan.intensity.rawValue) \(String(describing: plan.stop))")

        sensorSub = SensorHub.shared.$latest.compactMap { $0 }.receive(on: RunLoop.main).sink { [weak self] s in
            MainActor.assumeIsolated { self?.handle(snapshot: s) }
        }
        let t = Timer(timeInterval: 0.5, repeats: true) { _ in
            MainActor.assumeIsolated { StressController.shared.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t

        let logical = MachineInfo.current.logicalCores
        let available = SensorHub.shared.latest.map { $0.memory.freeBytes + $0.memory.cachedBytes }
        let memSnapshot = SensorHub.shared.latest?.memory
        Thread.detachNewThread {
            Self.startWorkers(r, logical: logical, availableMemory: available, memory: memSnapshot)
        }
    }

    /// Starts the engines in order: GPU first (waits for its first completed pass, at most 3 s), then CPU,
    /// then memory and disk. Runs off the main thread; a stop that arrives meanwhile prevents later starts.
    nonisolated private static func startWorkers(_ r: Run, logical: Int, availableMemory: UInt64?, memory: MemoryStats?) {
        let plan = r.plan
        if plan.kind.usesGPU && !r.stopFlag.isStopped {
            let g = GPUStressWorker(intensity: plan.intensity)
            if g.start(availableMemory: availableMemory) {
                r.set { $0.gpu = g }
                _ = g.waitForFirstPass(timeout: 3)
            } else {
                r.set { $0.gpuStartFailure = g.failure }
            }
            if r.stopFlag.isStopped { g.stop() }
        }
        if plan.kind.usesCPU && !r.stopFlag.isStopped {
            let known = Integrity.KnownAnswers.compute()
            let c = CPUStressWorker(threads: plan.cpuThreads(logicalCores: logical), intensity: plan.intensity, known: known)
            c.start()
            r.set { $0.cpu = c }
            if r.stopFlag.isStopped { c.stop() }
        }
        if plan.kind.usesMemoryAndDisk && !r.stopFlag.isStopped {
            if let m = memory, let bytes = MemoryLoadWorker.plannedBytes(freeBytes: m.freeBytes, cachedBytes: m.cachedBytes, pressure: m.pressure) {
                let w = MemoryLoadWorker(bytes: bytes)
                w.start()
                r.set { $0.memory = w }
            }
            let d = DiskLoadWorker()
            d.start()
            r.set { $0.disk = d }
            if r.stopFlag.isStopped { r.workers().2?.stop(); d.stop() }
        }
    }

    public func stop(reason: StressEnd = .stoppedByUser) {
        stop(reason: reason, safety: nil, detail: nil)
    }

    /// - Parameter restoreTemporaries: false on the quit path, where `ThermalModule.onTerminate` restores fans and
    ///   energy modes with ONE combined admin prompt (restoring here as well would ask twice).
    private func stop(reason: StressEnd, safety: (component: String, temp: Double?, limit: Double?)?, detail: String?,
                      restoreTemporaries: Bool = true) {
        guard let r = run else { return }
        r.stopFlag.stop()
        let (c, g, m, d) = r.workers()
        // Signal every engine first (non-blocking), then join off the main thread.
        let workersToJoin = (c, g, m, d)
        Thread.detachNewThread {
            workersToJoin.1?.stop(); workersToJoin.0?.stop(); workersToJoin.2?.stop(); workersToJoin.3?.stop()
        }
        timer?.invalidate(); timer = nil
        sensorSub?.cancel(); sensorSub = nil
        updateLive(r)
        let duration = Date().timeIntervalSince(r.start)
        var result = StressResult(plan: r.plan, started: r.start, duration: duration, end: reason)
        result.cpuErrors = live.cpuErrors
        result.gpuErrors = live.gpuErrors
        result.memoryErrors = live.memoryErrors
        result.diskFaults = live.diskFaults
        result.maxCPU = cpuTemps.max; result.avgCPU = cpuTemps.average
        result.maxGPU = gpuTemps.max; result.avgGPU = gpuTemps.average
        result.throttledPercent = r.plan.kind.usesCPU && sampleCount > 0 ? Double(throttledCount) / Double(sampleCount) * 100 : nil
        result.throttleReason = throttleReasons.max { $0.value < $1.value }?.key
        result.safetyComponent = safety?.component; result.safetyTemp = safety?.temp; result.safetyLimit = safety?.limit
        result.detail = detail ?? [c?.counters.faultMessage, m?.counters.faultMessage, d?.counters.faultMessage].compactMap { $0 }.first
        result.gpuPassesPerSecond = live.gpuPassesPerSecond
        result.cpuThreads = live.cpuThreads
        result.memoryMB = live.memoryMB
        if reason == .stoppedByUser || reason == .completed, result.integrityErrors > 0 { result.end = .integrityError }

        run = nil
        running = nil
        startedAt = nil
        if let last = testPeriods.last { testPeriods[testPeriods.count - 1] = DateInterval(start: last.start, end: max(last.start, Date())) }
        lastResult = result
        keepAwake.end()
        SensorHub.shared.endBoost()
        AppRouter.shared.setTestRunning(false, on: .thermal)
        StressResultFile.save(result)
        for rec in result.testRecords() { TestResultStore.shared.save(rec) }
        AppLog.info("Stress test ended: \(reason.rawValue) after \(Int(duration)) s, errors \(result.integrityErrors)")
        ActivityLog.shared.add(tool: L.s("thermal.activity.stress", "Stress test"), note: result.verdict,
                               kind: result.severity >= .warning ? .warn : .ok)

        toast = Toast(severity: result.severity == .ok ? .ok : result.severity, text: result.verdict)
        if !NSApp.isActive || reason == .thermalSafety {
            _ = NotificationHub.shared.post(AppNotification(kind: .testFinished, severity: result.severity,
                                                            title: L.s("thermal.notify.finished", "Stress test finished"),
                                                            body: result.verdict, page: .thermal), force: reason == .thermalSafety)
        }
        // Temporary changes made "only for this test" are restored now (at quit, onTerminate does it in one prompt).
        if restoreTemporaries {
            EnergyModeStore.shared.testEnded()
            Task { await FanController.shared.restoreAfterTest() }
        }
    }

    /// Changes the stop time while running (if already exceeded the test stops at the next tick).
    func changeStop(_ stop: StressStop) {
        plan.stop = stop
        if var p = running { p.stop = stop; running = p; tick() }
    }

    /// Quit path: stop everything and wait (bounded) for the threads.
    func terminate() {
        guard let r = run else { return }
        stop(reason: .stoppedByUser, safety: nil, detail: nil, restoreTemporaries: false)
        let (c, g, m, d) = r.workers()
        g?.stop(timeout: 1); c?.stop(timeout: 1); m?.stop(timeout: 0.5); d?.stop(timeout: 0.5)
        DiskLoadWorker.cleanupLeftovers()
    }

    // MARK: Ticks

    private func tick() {
        guard let r = run else { return }
        elapsed = MonoClock.now() - r.startMono
        updateLive(r)
        if let f = r.gpuStartFailure ?? (r.workers().1?.failure).flatMap({ $0 == .none ? nil : $0 }) {
            switch f {
            case .deviceLost(let text): stop(reason: .deviceLost, safety: nil, detail: text); return
            case .none: break
            case .noDevice: if r.plan.kind == .gpu { stop(reason: .error, safety: nil, detail: "Metal device not available"); return }
            case .compile(let t), .error(let t): if r.plan.kind == .gpu || r.gpuStartFailure == nil { stop(reason: .error, safety: nil, detail: t); return }
            case .allocation: if r.plan.kind == .gpu { stop(reason: .error, safety: nil, detail: "GPU memory allocation failed"); return }
            }
        }
        // One shared deadline for every engine; `running.stop` follows changes made during the run.
        if StressTiming.deadlineReached(elapsed: elapsed, stop: running?.stop ?? r.plan.stop) {
            stop(reason: .completed)
        }
    }

    private func updateLive(_ r: Run) {
        let (c, g, m, d) = r.workers()
        var l = live
        l.cpuErrors = c?.counters.errors ?? 0
        l.gpuErrors = g?.counters.errors ?? 0
        l.memoryErrors = m?.counters.errors ?? 0
        l.diskFaults = (d?.counters.faults ?? 0) + (d?.counters.errors ?? 0)
        l.cpuThreads = c?.threadCount ?? 0
        l.memoryMB = m.map { $0.bytes >> 20 }
        l.memorySkipped = r.plan.kind == .system && m == nil && elapsed > 4
        l.diskSkipped = d?.counters.faultMessage == "space"
        let now = MonoClock.now()
        if let g {
            let w = g.counters.work
            if let (pw, pt) = lastGPUWork, now - pt >= 1 {
                l.gpuPassesPerSecond = Double(w &- pw) / (now - pt)
                lastGPUWork = (w, now)
            } else if lastGPUWork == nil { lastGPUWork = (w, now) }
        }
        if let d {
            let b = d.bytesRead
            if let (pb, pt) = lastDiskBytes, now - pt >= 1 {
                l.diskReadMBps = Double(b &- pb) / (now - pt) / 1_048_576
                lastDiskBytes = (b, now)
            } else if lastDiskBytes == nil { lastDiskBytes = (b, now) }
        }
        l.maxCPU = cpuTemps.max; l.avgCPU = cpuTemps.average
        l.maxGPU = gpuTemps.max; l.avgGPU = gpuTemps.average
        l.throttledPercent = sampleCount > 0 ? Double(throttledCount) / Double(sampleCount) * 100 : 0
        if l != live { live = l }
    }

    private func handle(snapshot s: SensorSnapshot) {
        guard run != nil else { return }
        if let t = s.cpuTemp { cpuTemps.add(t) }
        if let t = s.gpuTemp { gpuTemps.add(t) }
        sampleCount += 1
        if ThrottleDetector.load(s) >= ThrottleDetector.referenceLoad, let mhz = ThrottleDetector.pMHz(s) {
            referenceMHz = max(referenceMHz ?? 0, mhz)
        }
        if ThrottleDetector.isThrottled(s, reference: referenceMHz) {
            throttledCount += 1
            let k: ThrottleKind = (s.thermalPressure.rawValue >= ThermalPressure.serious.rawValue || (s.cpuTemp ?? 0) >= ThermalLimits.cpu.warning) ? .thermal
                : (s.lowPowerMode ? .lowPower : (s.onBattery ? .battery : .powerLimit))
            throttleReasons[k, default: 0] += 1
        }
        // Thermal safety stop.
        let cpuL = ThermalLimits.cpu, gpuL = ThermalLimits.gpu
        if s.thermalPressure == .critical {
            stop(reason: .thermalSafety, safety: ("pressure", nil, nil), detail: nil); return
        }
        if let above = ThermalSafety.isAbove(cpu: s.cpuTemp, gpu: s.gpuTemp, cpuLimits: cpuL, gpuLimits: gpuL) {
            secondsAbove += 1
            if ThermalSafety.shouldStop(cpu: s.cpuTemp, gpu: s.gpuTemp, cpuLimits: cpuL, gpuLimits: gpuL, pressure: s.thermalPressure, secondsAbove: secondsAbove) {
                stop(reason: .thermalSafety, safety: (above.component, above.temp, above.limit), detail: nil)
            }
        } else {
            secondsAbove = 0
        }
    }

    private func resetAccumulators() {
        cpuTemps = RunningStats(); gpuTemps = RunningStats()
        sampleCount = 0; throttledCount = 0; throttleReasons = [:]; referenceMHz = nil; secondsAbove = 0
        lastGPUWork = nil; lastDiskBytes = nil
    }

    // MARK: Sleep

    private func handleSleep() {
        guard run != nil else { return }
        sleptDuringTest = true
        stop(reason: .sleep)
    }

    private func handleWake() {
        guard sleptDuringTest else { return }
        sleptDuringTest = false
        let text = L.s("thermal.result.sleep", "Stress test stopped: the Mac went to sleep. Start it again if you want to continue.")
        toast = Toast(severity: .warning, text: text)
        _ = NotificationHub.shared.post(AppNotification(kind: .testFinished, severity: .warning,
                                                        title: L.s("thermal.notify.finished", "Stress test finished"), body: text, page: .thermal))
    }
}

/// Incremental max / average.
struct RunningStats: Equatable {
    private(set) var count = 0
    private(set) var sum = 0.0
    private(set) var max: Double?
    mutating func add(_ v: Double) { count += 1; sum += v; max = Swift.max(max ?? v, v) }
    var average: Double? { count > 0 ? sum / Double(count) : nil }
}
