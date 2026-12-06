import Foundation
import CheckupCore

/// Saved result of the last full Health Check (health-last.json in the data folder).
struct HealthRunRecord: Codable, Equatable {
    var date: Date
    var duration: TimeInterval
    var results: [HealthCheckResult]
}

/// Runs every module's health checks concurrently, each bounded by its own timeout, and publishes results as
/// they finish. Lives as a shared store so a run survives closing and reopening the window.
final class HealthRunner: ObservableObject {
    static let shared = HealthRunner()

    @Published private(set) var results: [HealthCheckResult] = []
    @Published private(set) var running = false
    @Published private(set) var progress: Double = 0
    @Published private(set) var lastRun: Date?
    @Published private(set) var lastDuration: TimeInterval?
    /// Checks still running (id → (group, title)); shown as "Checking…" rows.
    @Published private(set) var pending: [PendingCheck] = []

    struct PendingCheck: Identifiable, Equatable {
        var id: String
        var group: HealthGroup
        var title: String
    }

    /// Results are reused for this long unless the user asks for a re-run.
    static let cacheLifetime: TimeInterval = 300
    /// Checks with a timeout at least this long are started after the others ("run last").
    static let slowTimeout: TimeInterval = 30

    let storeURL: URL
    private let definitionsProvider: () -> [HealthCheckDefinition]
    private var generation = 0
    private var task: Task<Void, Never>?

    init(storeURL: URL = AppPaths.file("health-last.json"),
         definitions: @escaping () -> [HealthCheckDefinition] = { HealthRunner.collectDefinitions(registered: ModuleRegistry.shared.healthChecks) }) {
        self.storeURL = storeURL
        self.definitionsProvider = definitions
        if let saved = AppPaths.readJSON(HealthRunRecord.self, from: storeURL) {
            results = saved.results
            lastRun = saved.date
            lastDuration = saved.duration
        }
    }

    var lastRecord: HealthRunRecord? {
        lastRun.map { HealthRunRecord(date: $0, duration: lastDuration ?? 0, results: results) }
    }

    /// All registered checks plus this module's fallbacks for areas no other module checks. Sorted by group/order.
    static func collectDefinitions(registered: [HealthCheckDefinition],
                                   fallbacks: [(token: String, definition: HealthCheckDefinition)] = OwnChecks.fallbackDefinitions) -> [HealthCheckDefinition] {
        var list = registered
        let foreignIDs = registered.map(\.id).filter { !$0.hasPrefix(OwnChecks.prefix) }.map { $0.lowercased() }
        let ids = Set(registered.map(\.id))
        // A token may list alternatives separated by "|" ("memory-test|benchmark-memory.lasttest").
        for f in fallbacks where !ids.contains(f.definition.id) {
            let tokens = f.token.lowercased().split(separator: "|").map(String.init)
            if foreignIDs.contains(where: { id in tokens.contains { id.contains($0) } }) { continue }
            list.append(f.definition)
        }
        return list.sorted { ($0.group.rawValue, $0.order) < ($1.group.rawValue, $1.order) }
    }

    /// Starts a run unless one is in progress (or recent results exist and `force` is false).
    func start(force: Bool = true) {
        if running { return }
        if !force, let last = lastRun, Date().timeIntervalSince(last) < Self.cacheLifetime, !results.isEmpty { return }
        task = Task { await self.runAll() }
    }

    /// Runs every definition; fast checks in parallel first, slow ones (long timeouts) afterwards.
    func runAll() async {
        let defs = definitionsProvider()
        let gen: Int = await MainActor.run {
            generation += 1
            running = true
            progress = 0
            results = []
            pending = defs.map { PendingCheck(id: $0.id, group: $0.group, title: $0.title()) }
            return generation
        }
        let started = Date()
        let fast = defs.filter { $0.timeout < Self.slowTimeout }
        let slow = defs.filter { $0.timeout >= Self.slowTimeout }
        let total = max(1, defs.count)

        for batch in [fast, slow] where !batch.isEmpty {
            await withTaskGroup(of: HealthCheckResult.self) { group in
                for d in batch { group.addTask { await HealthRunner.run(d) } }
                for await r in group {
                    let stillCurrent: Bool = await MainActor.run {
                        guard gen == generation, running else { return false }
                        results.append(r)
                        pending.removeAll { $0.id == r.id }
                        progress = Double(results.count) / Double(total)
                        return true
                    }
                    if !stillCurrent { group.cancelAll() }
                }
            }
            let cancelled = await MainActor.run { gen != generation || !running }
            if cancelled { return }
        }

        let duration = Date().timeIntervalSince(started)
        let record: HealthRunRecord = await MainActor.run {
            // Keep definition order for the group cards; ordering for display is done by HealthScore.ordered.
            let order = Dictionary(defs.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
            results.sort { (order[$0.id] ?? 0) < (order[$1.id] ?? 0) }
            running = false
            progress = 1
            pending = []
            lastRun = started
            lastDuration = duration
            return HealthRunRecord(date: started, duration: duration, results: results)
        }
        persist(record)
    }

    func cancel() {
        let apply = {
            guard self.running else { return }
            self.generation += 1
            self.running = false
            self.pending = []
            self.task?.cancel()
        }
        if Thread.isMainThread { apply() } else { DispatchQueue.main.async(execute: apply) }
    }

    private func persist(_ record: HealthRunRecord) {
        do { try AppPaths.writeJSON(record, to: storeURL) } catch { AppLog.swallowed(error) }
        let verdict = HealthScore.verdict(record.results)
        DispatchQueue.main.async {
            SettingsStore.shared.update { s in
                s.healthLastSeverity = verdict.severity
                s.healthLastRun = record.date
            }
            HealthMonitor.shared.fullRunFinished(record)
        }
        AppLog.info("health check: \(verdict.headline), score \(HealthScore.score(record.results)), \(record.results.count) checks in \(Int(record.duration)) s")
    }

    // MARK: Single check with timeout

    /// Runs one check; a check that does not finish in time becomes "Not checked" with the reason.
    static func run(_ d: HealthCheckDefinition) async -> HealthCheckResult {
        let r = await withTimeout(d.timeout) { await d.run() }
        guard var result = r else {
            return HealthCheckResult(id: d.id, group: d.group, title: d.title(), severity: .notTested,
                                     summary: L.s("dash.health.timedOut", "Not checked: no answer within {0} s.", Int(d.timeout)))
        }
        // The runner owns identity and grouping: keep them consistent with the definition.
        result.id = d.id
        result.group = d.group
        if result.title.isEmpty { result.title = d.title() }
        return result
    }

    /// Returns the operation's value, or nil when it takes longer than `seconds`. The operation is cancelled
    /// (cooperatively) on timeout and its late result is dropped; the caller never waits past the deadline.
    static func withTimeout<T>(_ seconds: TimeInterval, _ operation: @escaping @Sendable () async -> T) async -> T? {
        await withCheckedContinuation { (cont: CheckedContinuation<T?, Never>) in
            let gate = OnceGate()
            let work = Task {
                let value = await operation()
                if gate.claim() { cont.resume(returning: value) }
            }
            // The deadline runs on a dispatch queue, not in the Swift concurrency pool: a check from another
            // module that blocks its thread cannot starve the pool and keep the timeout from firing.
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + max(0.01, seconds)) {
                if gate.claim() {
                    work.cancel()
                    cont.resume(returning: nil)
                }
            }
        }
    }
}

/// Lets exactly one of several racers win.
final class OnceGate: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func claim() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if done { return false }
        done = true
        return true
    }
}
