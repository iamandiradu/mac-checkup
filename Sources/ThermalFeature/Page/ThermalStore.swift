import Foundation
import AppKit
import Combine
import CheckupCore

/// Chart range of the CPU/GPU cards and My charts.
enum ChartRange: Int, CaseIterable, Codable {
    case oneMinute = 60, fiveMinutes = 300, fifteenMinutes = 900, oneHour = 3600

    var label: String {
        switch self {
        case .oneMinute: L.s("thermal.range.1m", "1 min")
        case .fiveMinutes: L.s("thermal.range.5m", "5 min")
        case .fifteenMinutes: L.s("thermal.range.15m", "15 min")
        case .oneHour: L.s("thermal.range.1h", "1 h")
        }
    }
}

/// How a running stress test is marked on the charts.
enum StressMarking: String, CaseIterable, Codable {
    case tint, line, none

    var label: String {
        switch self {
        case .tint: L.s("thermal.marks.tint", "Red curve while the test runs")
        case .line: L.s("thermal.marks.line", "Line under the chart")
        case .none: L.s("thermal.marks.none", "Not marked")
        }
    }
}

/// One point of the long session history used by the stress PDF (every 5 s, capped at 24 h).
struct SessionPoint: Codable, Equatable, Sendable {
    var time: Date
    var cpuTemp: Double?
    var gpuTemp: Double?
    var cpuLoad: Double?
    var gpuLoad: Double?
}

/// Page state that must survive navigation: sensor table statistics, My charts, chart options,
/// throttling episodes, top processes, the long session history. Started at launch (`onLaunch`).
@MainActor
final class ThermalStore: ObservableObject {
    static let shared = ThermalStore()

    @Published private(set) var rows: [SensorRow] = []
    @Published private(set) var extras = SensorExtras()
    @Published private(set) var tick = 0
    @Published var range: ChartRange { didSet { SettingsStore.shared.setValue("thermal-stress.range", range) } }
    @Published var marking: StressMarking { didSet { SettingsStore.shared.setValue("thermal-stress.marking", marking) } }
    @Published var markThrottling: Bool { didSet { SettingsStore.shared.setValue("thermal-stress.markThrottle", markThrottling) } }
    @Published var markTests: Bool { didSet { SettingsStore.shared.setValue("thermal-stress.markTests", markTests) } }
    @Published private(set) var myCharts: [String]
    @Published var showingMyCharts = false
    @Published var collapsed: Set<String> { didSet { SettingsStore.shared.setValue("thermal-stress.collapsed", Array(collapsed)) } }
    @Published private(set) var throttlePeriods: [DateInterval] = []
    @Published private(set) var finding: ThrottleFinding?
    @Published private(set) var pmsetTherm = PmsetTherm()
    @Published private(set) var topProcesses: [ProcessGroup] = []
    @Published private(set) var processesLoaded = false

    private(set) var tracker = SensorStatsTracker()
    private(set) var session: [SessionPoint] = []
    private(set) var recent: [SensorSnapshot] = []
    private var sub: AnyCancellable?
    private var throttleEpisode = false
    private var lastSessionPoint: Date?
    private var extrasTask: Task<Void, Never>?
    private var processTask: Task<Void, Never>?
    private var processViewers = 0
    private var smcTempKeys: [String]?

    private init() {
        let s = SettingsStore.shared
        range = s.value("thermal-stress.range", default: ChartRange.oneMinute)
        marking = s.value("thermal-stress.marking", default: StressMarking.line)
        markThrottling = s.value("thermal-stress.markThrottle", default: true)
        markTests = s.value("thermal-stress.markTests", default: true)
        myCharts = s.value("thermal-stress.mycharts", default: [String]())
        let stored: [String]? = s.value("thermal-stress.collapsed", default: [String]?.none)
        collapsed = Set(stored ?? SensorGroup.allCases.filter(\.collapsedByDefault).map(\.rawValue))
    }

    /// Subscribes to the sensor hub and starts the slow readers. Safe to call more than once.
    func start() {
        guard sub == nil else { return }
        sub = SensorHub.shared.$latest.compactMap { $0 }.receive(on: RunLoop.main).sink { [weak self] s in
            MainActor.assumeIsolated { self?.handle(s) }
        }
        extrasTask = Task.detached(priority: .utility) {
            var therm = 0
            while !Task.isCancelled {
                let keys = await ThermalStore.shared.smcTempKeysOrLoad()
                let ex = ThermalStore.readExtras(smcTempKeys: keys)
                let t: PmsetTherm? = therm % 5 == 0 ? await PmsetTherm.read() : nil
                therm += 1
                await MainActor.run {
                    let store = ThermalStore.shared
                    if ex != store.extras { store.extras = ex }
                    if let t, t != store.pmsetTherm { store.pmsetTherm = t }
                }
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
    }

    private func smcTempKeysOrLoad() async -> [String] {
        if let k = smcTempKeys { return k }
        let keys = await Task.detached(priority: .utility) { ThermalStore.discoverSMCTemperatureKeys() }.value
        smcTempKeys = keys
        return keys
    }

    private func handle(_ s: SensorSnapshot) {
        let r = SensorTableModel.rows(from: s, extras: extras)
        tracker.record(r)
        rows = r
        recent.append(s)
        if recent.count > 120 { recent.removeFirst(recent.count - 120) }
        if lastSessionPoint.map({ s.time.timeIntervalSince($0) >= 5 }) ?? true {
            lastSessionPoint = s.time
            session.append(SessionPoint(time: s.time, cpuTemp: s.cpuTemp, gpuTemp: s.gpuTemp, cpuLoad: s.cpuLoad, gpuLoad: s.gpuLoad))
            if session.count > 17_280 { session.removeFirst(session.count - 17_280) }
        }
        evaluateThrottling()
        tick &+= 1
    }

    // MARK: Throttling

    private func evaluateThrottling() {
        let underLoad = StressController.shared.isRunning || (recent.last.map { ThrottleDetector.load($0) >= ThrottleDetector.referenceLoad } ?? false)
        let f = ThrottleDetector.evaluate(samples: Array(recent.suffix(60)), underLoad: underLoad, speedLimit: pmsetTherm.speedLimit,
                                          hasFans: MachineInfo.current.hasFans, limits: ThermalLimits.cpu)
        if f != finding { finding = f }
        let throttling = f.map { $0.kind == .thermal || $0.kind == .fanless || $0.kind == .unknown } ?? false
        let now = Date()
        if throttling {
            if !throttleEpisode {
                throttleEpisode = true
                throttlePeriods.append(DateInterval(start: now, duration: 0))
                if let f, f.severity >= .warning {
                    _ = NotificationHub.shared.post(AppNotification(kind: .thermalThrottling, severity: f.severity, title: f.title,
                                                                    body: f.explanation, page: .thermal), dedupeKey: "thermal-stress.throttle")
                }
                AppRouter.shared.setBadge(PageBadge(severity: f?.severity == .info ? .info : .warning), for: .thermal)
            } else if let last = throttlePeriods.last {
                throttlePeriods[throttlePeriods.count - 1] = DateInterval(start: last.start, end: now)
            }
        } else if throttleEpisode {
            throttleEpisode = false
            AppRouter.shared.setBadge(nil, for: .thermal)
        }
        if throttlePeriods.count > 200 { throttlePeriods.removeFirst(throttlePeriods.count - 200) }
    }

    // MARK: Actions

    func resetMinMax() {
        tracker.reset()
        SensorHub.shared.resetHistories()
        recent.removeAll()
        tick &+= 1
    }

    func toggleChart(_ id: String) {
        let r = MyChartsModel.toggle(id, list: myCharts, showing: showingMyCharts)
        myCharts = r.list
        showingMyCharts = r.showing
        SettingsStore.shared.setValue("thermal-stress.mycharts", myCharts)
    }

    func toggleGroup(_ g: SensorGroup) {
        if collapsed.contains(g.rawValue) { collapsed.remove(g.rawValue) } else { collapsed.insert(g.rawValue) }
    }

    func rowName(_ id: String) -> String? { rows.first { $0.id == id }?.name }
    func rowUnit(_ id: String) -> SensorUnit? { rows.first { $0.id == id }?.unit }

    // MARK: Top processes

    func beginProcessSampling() {
        processViewers += 1
        guard processTask == nil else { return }
        processTask = Task.detached(priority: .utility) {
            let sampler = ProcessSampler()
            _ = sampler.sample()
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                var samples = sampler.sample()
                let ps = await CommandRunner.run("/bin/ps", ["-Aceo", "pid,pcpu,comm"], timeout: 5)
                samples = TopProcesses.fill(samples, ps: TopProcesses.parsePS(ps.stdout))
                let top = ProcessSampler.top(ProcessSampler.group(samples), by: \.cpuPercent, count: 8)
                await MainActor.run {
                    ThermalStore.shared.topProcesses = top
                    ThermalStore.shared.processesLoaded = true
                }
            }
        }
    }

    func endProcessSampling() {
        processViewers = max(0, processViewers - 1)
        if processViewers == 0 { processTask?.cancel(); processTask = nil }
    }

    // MARK: Slow readers (off the main thread)

    nonisolated static func readExtras(smcTempKeys: [String]) -> SensorExtras {
        var e = SensorExtras()
        let counts = ProcessCounts.read()
        e.processCount = counts?.tasks
        e.threadCount = counts?.threads
        let smc = SMC.shared
        if smc.isAvailable && !SensorHub.shared.sources.safeMode {
            for def in SensorTableModel.electricalKeys {
                if let v = smc.double(def.key) { e.electrical.append((def.key, v)) }
            }
            for k in smcTempKeys { if let v = smc.double(k) { e.smcTemperatures.append((k, v)) } }
        }
        return e
    }

    /// SMC temperature keys ("T…" with a float type and a plausible value), found once by enumeration.
    nonisolated static func discoverSMCTemperatureKeys() -> [String] {
        let smc = SMC.shared
        guard smc.isAvailable, !SensorHub.shared.sources.safeMode else { return [] }
        return smc.allKeys().filter { $0.hasPrefix("T") }.filter { k in
            guard let v = smc.read(k), v.type == "flt " || v.type == "sp78", let d = v.double else { return false }
            return SensorNaming.isPlausible(d)
        }.prefix(80).map { $0 }
    }
}

/// Process and thread counts for the whole system (unprivileged processor-set statistics).
enum ProcessCounts {
    static func read() -> (tasks: Int, threads: Int)? {
        var pset = processor_set_name_t()
        guard processor_set_default(mach_host_self(), &pset) == KERN_SUCCESS else { return nil }
        var info = processor_set_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<processor_set_load_info>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                processor_set_statistics(pset, PROCESSOR_SET_LOAD_INFO, $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return nil }
        return (Int(info.task_count), Int(info.thread_count))
    }
}

/// Top processes helpers (pure parts unit-tested).
enum TopProcesses {
    /// Parses `ps -Aceo pid,pcpu,comm` into pid → CPU %.
    static func parsePS(_ text: String) -> [Int32: Double] {
        var out: [Int32: Double] = [:]
        for line in text.components(separatedBy: .newlines).dropFirst() {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            guard parts.count >= 2, let pid = Int32(parts[0]), let cpu = Double(parts[1].replacingOccurrences(of: ",", with: ".")) else { continue }
            out[pid] = cpu
        }
        return out
    }

    /// Fills the CPU % of processes libproc could not read (other users, root) from `ps`.
    static func fill(_ samples: [ProcessSample], ps: [Int32: Double]) -> [ProcessSample] {
        samples.map { s in
            guard s.cpuPercent == nil, let v = ps[s.pid] else { return s }
            var c = s; c.cpuPercent = v; return c
        }
    }

    static func isOwn(_ g: ProcessGroup) -> Bool { g.pids.contains(getpid()) }
}
