import Foundation
import AppKit
import Combine
import CheckupCore

/// Chart data of one row for the selected time window (already downsampled for drawing).
struct RowChartData: Equatable {
    var values: [Double?]
    /// Second line (network upload).
    var second: [Double?]?
    var range: ClosedRange<Double>?
    var minMax: (min: Double, max: Double)?
    /// Number of real readings in the window ("Collecting data…" until 15).
    var points: Int
    var unit: ChartUnit

    enum ChartUnit: Equatable { case percent, temperature, rate }

    static func == (a: RowChartData, b: RowChartData) -> Bool {
        a.values == b.values && a.second == b.second && a.range == b.range && a.points == b.points && a.unit == b.unit
            && a.minMax?.min == b.minMax?.min && a.minMax?.max == b.minMax?.max
    }

    func format(_ v: Double) -> String {
        switch unit {
        case .percent: Format.percent(v)
        case .temperature: Format.temperature(v)
        case .rate: Format.rate(v)
        }
    }
}

/// Dashboard state that must survive navigation: time window, cached slow facts, live row models,
/// chart scales and alert outlines. Only does work while the page is visible and the window not occluded.
final class DashboardStore: ObservableObject {
    static let shared = DashboardStore()

    static let windowKey = "dashboard-health.window"
    static let minimumPoints = 15
    static let maxChartPoints = 240
    /// Gaps up to this many samples are bridged with a straight line (background recording "Reduced").
    static let maxInterpolatedGap = 10

    @Published var window: DashboardWindow {
        didSet {
            SettingsStore.shared.setValue(Self.windowKey, window.rawValue)
            steady.removeAll()
            rebuild()
        }
    }
    @Published private(set) var rows: [ComponentRowModel] = []
    @Published private(set) var charts: [RowKind: RowChartData] = [:]
    @Published private(set) var outlines: [RowKind: Severity] = [:]
    @Published private(set) var volumes: [VolumeUsage] = []
    @Published private(set) var link: LinkFacts?
    @Published private(set) var gpuFacts: GPUFacts?
    @Published private(set) var topCPU: [AppUsage] = []
    @Published private(set) var topMemory: [AppUsage] = []
    @Published private(set) var processCount = 0
    @Published private(set) var systemFacts: SystemFacts?
    @Published private(set) var systemFactsLoading = false
    @Published private(set) var healthInputs: DashboardHealthScore.Inputs?
    @Published private(set) var tintActive = false
    @Published private(set) var snapshot: SensorSnapshot?

    let ping = PingProbe()

    private var visibleCount = 0
    private var occluded = false
    private var trackers: [RowKind: AlertOutlineTracker] = [:]
    private var steady: [RowKind: ChartScale.SteadyRange] = [:]
    private var cancellables: Set<AnyCancellable> = []
    private var slowTimer: Timer?
    private var processTimer: Timer?
    private var healthTimer: Timer?
    private let sampler = ProcessSampler()
    private let workQueue = DispatchQueue(label: "maccheckup.dashboard.slow", qos: .utility)

    private init() {
        let raw: Int = SettingsStore.shared.value(Self.windowKey, default: DashboardWindow.s60.rawValue)
        window = DashboardWindow(rawValue: raw) ?? .s60
    }

    var isActive: Bool { visibleCount > 0 && !occluded }

    // MARK: Lifetime

    func pageAppeared() {
        visibleCount += 1
        guard visibleCount == 1 else { return }
        SensorHub.shared.start()
        SensorHub.shared.$latest
            .receive(on: DispatchQueue.main)
            .sink { [weak self] s in self?.snapshot = s; self?.rebuild() }
            .store(in: &cancellables)
        NotificationCenter.default.publisher(for: NSApplication.didChangeOcclusionStateNotification)
            .sink { [weak self] _ in
                guard let self else { return }
                self.occluded = !NSApp.occlusionState.contains(.visible)
                self.ping.setActive(self.isActive || SettingsStore.shared.settings.pingBackgroundTracking)
                if !self.occluded { self.rebuild() }
            }
            .store(in: &cancellables)
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .sink { [weak self] _ in self?.refreshGPU() }
            .store(in: &cancellables)
        // After sleep the link (IP, router, Wi-Fi) is usually different: re-read it instead of waiting for the timer.
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) { if self.isActive { self.refreshSlow() } }
            }
            .store(in: &cancellables)
        refreshSlow()
        refreshProcesses()
        refreshHealthInputs()
        refreshGPU()
        if systemFacts == nil { refreshSystemFacts() }
        slowTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            guard let self, self.isActive else { return }
            self.refreshSlow()
        }
        processTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            guard let self, self.isActive else { return }
            self.refreshProcesses()
        }
        healthTimer = Timer.scheduledTimer(withTimeInterval: 120, repeats: true) { [weak self] _ in
            guard let self, self.isActive else { return }
            self.refreshHealthInputs()
        }
        ping.setActive(true)
    }

    func pageDisappeared() {
        visibleCount = max(0, visibleCount - 1)
        guard visibleCount == 0 else { return }
        cancellables.removeAll()
        slowTimer?.invalidate(); slowTimer = nil
        processTimer?.invalidate(); processTimer = nil
        healthTimer?.invalidate(); healthTimer = nil
        ping.setActive(SettingsStore.shared.settings.pingBackgroundTracking)
    }

    /// Cmd-R: re-read everything, including the slow System card facts.
    func refreshAll() {
        refreshSlow()
        refreshProcesses()
        refreshGPU()
        refreshHealthInputs()
        refreshSystemFacts()
    }

    // MARK: Slow facts

    private func refreshSlow() {
        workQueue.async {
            let v = SlowFacts.volumes()
            let l = SlowFacts.linkFacts()
            DispatchQueue.main.async {
                if v != self.volumes { self.volumes = v }
                if l != self.link { self.link = l }
                self.rebuild()
            }
        }
    }

    private func refreshProcesses() {
        workQueue.async {
            let samples = self.sampler.sample()
            let groups = ProcessSampler.group(samples)
            let cpu = ProcessSampler.top(groups, by: \.cpuPercent, count: 3).map(AppUsage.init)
            let mem = groups.sorted { $0.footprintBytes > $1.footprintBytes }.prefix(3).map(AppUsage.init)
            DispatchQueue.main.async {
                self.topCPU = cpu
                self.topMemory = Array(mem)
                self.processCount = samples.count
            }
        }
    }

    private func refreshGPU() {
        workQueue.async {
            let device = SlowFacts.gpuDeviceFacts()
            DispatchQueue.main.async {
                let facts = MainActor.assumeIsolated { SlowFacts.addDisplayFacts(to: device) }
                if facts != self.gpuFacts { self.gpuFacts = facts }
            }
        }
    }

    private func refreshSystemFacts() {
        guard !systemFactsLoading else { return }
        systemFactsLoading = true
        Task.detached(priority: .utility) {
            let facts = await SystemFactsReader.read()
            await MainActor.run {
                self.systemFacts = facts
                self.systemFactsLoading = false
            }
        }
    }

    private func refreshHealthInputs() {
        let cpuHistory = SensorHub.shared.history(.cpuTemp, last: 300)
        let battery = SensorHub.shared.latest?.battery
        let boot = volumes.first { $0.isBoot }
        Task.detached(priority: .utility) {
            let inputs = await DashboardHealthScore.readInputs(cpuHistory: cpuHistory, battery: battery, bootVolume: boot)
            await MainActor.run { self.healthInputs = inputs }
        }
    }

    // MARK: Rows and charts

    /// Rebuilds row models, charts, outlines and tint from the latest snapshot. Cheap; runs once per sample.
    func rebuild(now: Date = Date()) {
        guard isActive, let s = snapshot else { return }
        let cpuLimits = ThermalLimits.cpu, gpuLimits = ThermalLimits.gpu
        let n = window.rawValue
        let hub = SensorHub.shared
        let down = hub.history(.netDownBps, last: n), up = hub.history(.netUpBps, last: n)
        let peak = RowModels.networkPeak([down, up])

        var list: [ComponentRowModel] = [
            RowModels.cpu(s, limits: cpuLimits, topProcess: topCPU.first?.name),
            RowModels.gpu(s, limits: gpuLimits, facts: gpuFacts),
            RowModels.memory(s, apps: topMemory),
            RowModels.storage(s, volumes: volumes),
            RowModels.network(s, link: link, peak: peak),
        ]
        if MachineInfo.current.hasBattery, let b = RowModels.battery(s.battery) { list.append(b) }

        var newCharts: [RowKind: RowChartData] = [:]
        for row in list { newCharts[row.kind] = chartData(row.chart, kind: row.kind, last: n, peak: peak, now: now) }

        var newOutlines: [RowKind: Severity] = [:]
        for row in list {
            var t = trackers[row.kind] ?? AlertOutlineTracker()
            if let o = t.update(row.alertSeverity, now: now) { newOutlines[row.kind] = o }
            trackers[row.kind] = t
        }

        let hot = (s.cpuTemp.map { cpuLimits.severity(for: $0) == .critical } ?? false)
            || (s.gpuTemp.map { gpuLimits.severity(for: $0) == .critical } ?? false)
            || s.thermalPressure == .critical
        let tint = hot || SettingsStore.shared.settings.healthLastSeverity == .critical

        if list != rows { rows = list }
        if newCharts != charts { charts = newCharts }
        if newOutlines != outlines { outlines = newOutlines }
        if tint != tintActive { tintActive = tint }
    }

    private func chartData(_ chart: RowChart, kind: RowKind, last n: Int, peak: Double, now: Date) -> RowChartData {
        let hub = SensorHub.shared
        func prepared(_ v: [Double?]) -> [Double?] {
            ChartScale.bucketMax(ChartGaps.interpolate(v, maxGap: Self.maxInterpolatedGap), maxPoints: Self.maxChartPoints)
        }
        switch chart {
        case .metric(let key, let temperature):
            let raw = hub.history(key, last: n)
            let mm = ChartGaps.minMax(raw)
            var range: ClosedRange<Double>?
            if temperature, let mm {
                var sr = steady[kind] ?? ChartScale.SteadyRange()
                range = sr.update(min: mm.min, max: mm.max, now: now)
                steady[kind] = sr
            }
            return RowChartData(values: prepared(raw), second: nil, range: range, minMax: mm,
                                points: raw.compactMap { $0 }.count, unit: temperature ? .temperature : .rate)
        case .percent(let key):
            let raw = hub.history(key, last: n)
            return RowChartData(values: prepared(raw), second: nil, range: 0...100, minMax: ChartGaps.minMax(raw),
                                points: raw.compactMap { $0 }.count, unit: .percent)
        case .sum(let a, let b):
            let ra = hub.history(a, last: n), rb = hub.history(b, last: n)
            let sum = zip(ra, rb).map { x, y -> Double? in (x == nil && y == nil) ? nil : (x ?? 0) + (y ?? 0) }
            let mm = ChartGaps.minMax(sum)
            return RowChartData(values: prepared(sum), second: nil,
                                range: 0...ChartScale.niceMax(mm?.max ?? 0, floor: RowModels.networkFloor),
                                minMax: mm, points: sum.compactMap { $0 }.count, unit: .rate)
        case .pair(let a, let b):
            let ra = hub.history(a, last: n), rb = hub.history(b, last: n)
            return RowChartData(values: prepared(ra), second: prepared(rb), range: 0...peak,
                                minMax: ChartGaps.minMax(ra), points: ra.compactMap { $0 }.count, unit: .rate)
        }
    }

    /// True when the hub runs but no temperature source answered (private APIs blocked or safe mode).
    var sensorsUnavailable: Bool {
        let src = SensorHub.shared.sources
        return snapshot != nil && (src.safeMode || (src.hidTemperatureSensors == 0 && !src.smc))
    }
}
