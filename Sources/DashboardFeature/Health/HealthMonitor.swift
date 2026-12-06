import Foundation
import Combine
import CheckupCore

/// Background health state: re-evaluates cheaply in the background (live sensor problems every minute, a few
/// fast read-only checks every few hours), keeps the toolbar dot and the Dashboard sidebar badge current, and
/// posts a notification only when the state gets worse. Never uses the network and never runs slow checks.
final class HealthMonitor: ObservableObject {
    static let shared = HealthMonitor()

    /// Overall state shown by the toolbar dot.
    @Published private(set) var state: Severity = .notTested
    /// Problems seen in the live sensor data right now.
    @Published private(set) var liveProblems: [Problem] = []
    /// Last full results with the background-refreshed checks merged in.
    @Published private(set) var mergedResults: [HealthCheckResult] = []

    static let liveInterval: TimeInterval = 60
    static let checksInterval: TimeInterval = 6 * 3600
    /// Own checks that are cheap, local and safe to repeat in the background.
    static let backgroundCheckIDs: Set<String> = ["sip", "filevault", "firewall", "gatekeeper", "updates", "throttling", "uptime"].reduce(into: []) { $0.insert(OwnChecks.prefix + $1) }

    private var liveTimer: Timer?
    private var checksTimer: Timer?
    private var started = false
    private var notifiedSeverity: Severity = .ok

    private init() {}

    func start() {
        guard !started else { return }
        started = true
        if let last = HealthRunner.shared.lastRecord { mergedResults = last.results }
        notifiedSeverity = max(.ok, SettingsStore.shared.settings.healthLastSeverity)
        recompute(notify: false)
        liveTimer = Timer.scheduledTimer(withTimeInterval: Self.liveInterval, repeats: true) { [weak self] _ in self?.evaluateLive() }
        checksTimer = Timer.scheduledTimer(withTimeInterval: Self.checksInterval, repeats: true) { [weak self] _ in self?.refreshBackgroundChecks() }
        // First background pass shortly after launch so badges are right without opening the window.
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in
            self?.evaluateLive()
            self?.refreshBackgroundChecks()
        }
    }

    func stop() {
        liveTimer?.invalidate(); liveTimer = nil
        checksTimer?.invalidate(); checksTimer = nil
        started = false
    }

    /// Called by the runner when a full Health Check finished.
    func fullRunFinished(_ record: HealthRunRecord) {
        mergedResults = record.results
        recompute(notify: true)
    }

    // MARK: Background passes

    private func evaluateLive() {
        let snapshot = SensorHub.shared.latest
        let cpu = ThermalLimits.cpu, gpu = ThermalLimits.gpu
        DispatchQueue.global(qos: .utility).async {
            let boot = SlowFacts.volumes().first { $0.isBoot }
            let problems = HealthMonitor.liveProblems(snapshot: snapshot, bootVolume: boot, cpuLimits: cpu, gpuLimits: gpu)
            DispatchQueue.main.async {
                self.liveProblems = problems
                self.recompute(notify: true)
            }
        }
    }

    private func refreshBackgroundChecks() {
        let defs = OwnChecks.definitions.filter { Self.backgroundCheckIDs.contains($0.id) }
        Task.detached(priority: .utility) {
            var fresh: [HealthCheckResult] = []
            for d in defs { fresh.append(await HealthRunner.run(d)) }
            let results = fresh
            await MainActor.run {
                // Only checks that were part of the last full run are replaced; before a first full run, the
                // background results alone decide the dot.
                self.mergedResults = HealthMonitor.merge(base: self.mergedResults, fresh: results)
                self.recompute(notify: true)
            }
        }
    }

    private func recompute(notify: Bool) {
        let newState = HealthMonitor.combinedState(results: mergedResults, live: liveProblems)
        state = newState
        let problems = HealthScore.problems(mergedResults).count + liveProblems.filter { $0.severity >= .warning }.count
        AppRouter.shared.setBadge(newState >= .warning ? PageBadge(text: problems > 0 ? "\(problems)" : nil, severity: newState) : nil, for: .dashboard)
        if notify, HealthMonitor.shouldNotify(previous: notifiedSeverity, current: newState) {
            let top = liveProblems.sorted { $0.severity > $1.severity }.first.map { ($0.title, $0.explanation) }
                ?? HealthScore.problems(mergedResults).first.map { ($0.title, $0.advice ?? $0.summary) }
            NotificationHub.shared.post(AppNotification(kind: .general, severity: newState,
                                                        title: L.s("dash.notify.title", "Mac Checkup found something to check"),
                                                        body: top.map { "\($0.0): \($0.1)" } ?? HealthScore.verdict(mergedResults).headline,
                                                        page: .dashboard),
                                        dedupeKey: "health")
        }
        // Remember the level so that only a worsening notifies again; going back to fine re-arms it.
        notifiedSeverity = newState
    }

    // MARK: Pure decisions (unit-tested)

    /// Notify only when the state gets worse and is at least a warning.
    static func shouldNotify(previous: Severity, current: Severity) -> Bool {
        current >= .warning && current > previous
    }

    /// Worst of the last results' verdict and the live problems.
    static func combinedState(results: [HealthCheckResult], live: [Problem]) -> Severity {
        let fromResults = HealthScore.verdict(results).severity
        let fromLive = Severity.worst(live.map(\.severity))
        if results.isEmpty && live.isEmpty { return .notTested }
        return max(fromResults == .notTested ? .ok : fromResults, fromLive == .notTested ? .ok : fromLive)
    }

    /// Replaces results with the same id; appends fresh ones that were not there.
    static func merge(base: [HealthCheckResult], fresh: [HealthCheckResult]) -> [HealthCheckResult] {
        var out = base
        for r in fresh {
            if let i = out.firstIndex(where: { $0.id == r.id }) { out[i] = r } else { out.append(r) }
        }
        return out
    }

    /// Problems visible in live data: heat (temperature at the critical limit or thermal pressure), memory
    /// pressure, almost full start-up disk.
    static func liveProblems(snapshot s: SensorSnapshot?, bootVolume: VolumeUsage?, cpuLimits: ThermalLimits, gpuLimits: ThermalLimits) -> [Problem] {
        var out: [Problem] = []
        if let s {
            if s.thermalPressure == .critical || s.thermalPressure == .serious {
                out.append(Problem(id: "live.thermal", severity: s.thermalPressure == .critical ? .critical : .warning,
                                   title: L.s("dash.live.thermal", "The Mac is slowed down by heat"),
                                   explanation: L.s("dash.live.thermalText", "Keep the vents free and close heavy apps."),
                                   actionTitle: L.s("dash.health.openThermal", "Open Temp & Stress"), action: .page(PageID.thermal.rawValue, target: "sensors")))
            }
            if let t = s.cpuTemp, cpuLimits.severity(for: t) == .critical {
                out.append(Problem(id: "live.cputemp", severity: .critical,
                                   title: L.s("dash.live.cpuHot", "Processor at {0}", Format.temperature(t)),
                                   explanation: L.s("dash.live.hotText", "This is at the temperature limit set in Settings."),
                                   actionTitle: L.s("dash.health.openThermal", "Open Temp & Stress"), action: .page(PageID.thermal.rawValue, target: "sensors")))
            }
            if let t = s.gpuTemp, gpuLimits.severity(for: t) == .critical {
                out.append(Problem(id: "live.gputemp", severity: .critical,
                                   title: L.s("dash.live.gpuHot", "Graphics at {0}", Format.temperature(t)),
                                   explanation: L.s("dash.live.hotText", "This is at the temperature limit set in Settings."),
                                   actionTitle: L.s("dash.health.openThermal", "Open Temp & Stress"), action: .page(PageID.thermal.rawValue, target: "sensors")))
            }
            if s.memory.totalBytes > 0, s.memory.pressure == .critical {
                out.append(Problem(id: "live.memory", severity: .warning,
                                   title: L.s("dash.live.memory", "Memory is under heavy pressure"),
                                   explanation: L.s("dash.health.press.advice", "Close apps or browser tabs you do not need."),
                                   actionTitle: L.s("dash.health.mem.open", "Open Memory"), action: .page(PageID.memory.rawValue, target: nil)))
            }
        }
        if let v = bootVolume {
            let sev = RowModels.diskSeverity(usedPercent: v.usedPercent, known: true)
            if sev >= .warning {
                out.append(Problem(id: "live.disk", severity: sev,
                                   title: L.s("dash.live.disk", "The start-up disk is {0} full", Format.percent(v.usedPercent)),
                                   explanation: L.s("dash.live.diskText", "macOS slows down and updates can fail when the disk is almost full."),
                                   actionTitle: L.s("dash.live.diskOpen", "Free up space"), action: .page(PageID.storage.rawValue, target: "space")))
            }
        }
        return out
    }
}
