import SwiftUI
import CheckupCore

/// Module descriptor wired into the app shell. Implementation schema: docs/schemas/storage.md
public enum StorageModule {
    public static let id = "storage"

    public static let descriptor: ModuleDescriptor = {
        LanguageStore.shared.register(bundle: .module)
        var m = ModuleDescriptor(id: id)
        m.pages = [
            PageDescriptor(id: .storage, group: .hardware, order: 0, symbol: "internaldrive",
                           title: { L.s("core.page.storage", "Storage") },
                           keywords: { [L.s("storage.kw.smart", "SMART"), L.s("storage.kw.disk", "disk"), L.s("storage.kw.ssd", "SSD"),
                                        L.s("storage.kw.space", "free space"), L.s("storage.kw.bench", "disk benchmark"), L.s("storage.kw.scan", "surface scan")] }) { StoragePage() },
        ]
        m.windows = [
            WindowDescriptor(id: "drive-tests", title: { L.s("storage.window.drive-tests", "More drive tests") }) { value in DriveTestsWindow(value: value) },
        ]
        m.healthChecks = StorageHealth.checks
        m.reportSections = { await StorageReport.sections() }
        m.diagnostics = StorageDiagnostics.contributions
        m.helperMain = { args in StorageHelper.main(args) }
        m.onLaunch = { StorageMonitor.shared.start() }
        return m
    }()
}

/// Background duties started at launch: leftover temp files, SMART history samples, drive-health and low-space
/// notifications, sidebar badge. Storage changes are not journaled (clean-up goes to the Trash or is announced as
/// permanent; snapshot deletion is not revertible and says so), so no reverter kinds are registered.
@MainActor
final class StorageMonitor {
    static let shared = StorageMonitor()
    private var timer: Timer?
    private var spaceTimer: Timer?

    func start() {
        Task.detached(priority: .utility) {
            DiskBenchmark.cleanLeftovers(mountPoints: [])
            let scanDir = FileManager.default.temporaryDirectory.appendingPathComponent("MacCheckupScan")
            try? FileManager.default.removeItem(at: scanDir)
        }
        Task { await self.hourly() }
        timer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { _ in Task { @MainActor in await StorageMonitor.shared.hourly() } }
        spaceTimer = Timer.scheduledTimer(withTimeInterval: 600, repeats: true) { _ in Task { @MainActor in StorageMonitor.shared.checkSpace() } }
        checkSpace()
    }

    func hourly() async {
        let store = StorageStore.shared
        await store.reload()
        let disks = store.loadedDisks
        let mounts = disks.flatMap { $0.volumes.compactMap(\.mountPoint) }
        Task.detached(priority: .utility) { DiskBenchmark.cleanLeftovers(mountPoints: mounts) }
        store.sampleHistory()
        var last = SettingsStore.shared.value("storage.lastVerdicts", default: [String: Int]())
        var worst = Severity.notTested
        for d in disks {
            let v = store.verdict(for: d)
            worst = max(worst, v.severity)
            let before = last[d.historyKey].flatMap(Severity.init(rawValue:)) ?? .ok
            if v.severity >= .warning && v.severity > before {
                _ = NotificationHub.shared.post(AppNotification(kind: .driveHealth, severity: v.severity,
                    title: L.s("storage.notify.health", "{0}: {1}", d.model, v.word),
                    body: v.reasons.first?.title ?? v.headline, page: .storage), dedupeKey: "drive-\(d.historyKey)")
            }
            last[d.historyKey] = v.severity.rawValue
        }
        SettingsStore.shared.setValue("storage.lastVerdicts", last)
        AppRouter.shared.setBadge(worst >= .warning ? PageBadge(severity: worst) : nil, for: .storage)
    }

    func checkSpace() {
        guard let f = StorageHealth.bootFreeFraction() else { return }
        let sev = Recommendations.spaceSeverity(freeFraction: f.fraction)
        if sev >= .warning {
            _ = NotificationHub.shared.post(AppNotification(kind: .lowDiskSpace, severity: sev,
                title: L.s("storage.notify.space", "The startup disk is almost full"),
                body: L.s("storage.notify.space.body", "Only {0} free ({1}). Free up space to keep the Mac fast.", Format.bytes(f.free), Format.percent(f.fraction * 100)),
                page: .storage), dedupeKey: "low-space")
        }
    }
}

/// Health check contributions (group storage). Read-only, never prompts.
enum StorageHealth {
    static func bootFreeFraction() -> (fraction: Double, free: UInt64)? {
        let url = URL(fileURLWithPath: "/System/Volumes/Data")
        guard let rv = try? url.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]),
              let total = rv.volumeTotalCapacity, total > 0 else { return nil }
        let free = rv.volumeAvailableCapacityForImportantUsage.map { UInt64($0) } ?? UInt64(rv.volumeAvailableCapacity ?? 0)
        return (Double(free) / Double(total), free)
    }

    /// Internal disks, collected off the cooperative pool (diskutil and IOKit calls block).
    static func internalDisks() async -> [PhysicalDisk]? {
        let collected = await Task.detached(priority: .utility) { DiskCollector.collect() }.value
        guard case .success(let all) = collected else { return nil }
        return all.filter { $0.isInternal }
    }

    /// The same verdict every screen shows (same history and free-space input as `StorageStore.verdict`).
    static func verdict(_ d: PhysicalDisk) -> DriveVerdictResult {
        DriveVerdict.evaluate(disk: d, history: SmartHistory.load(from: SmartHistory.url(forKey: d.historyKey)),
                              freeFraction: StorageStore.mainVolume(of: d)?.freeFraction)
    }

    static let checks: [HealthCheckDefinition] = [
        HealthCheckDefinition(id: "storage.drive-health", group: .storage, order: 0, title: { L.s("storage.hc.health", "Drive health") }, timeout: 30) {
            let open = JumpAction.page(PageID.storage.rawValue, target: "smart")
            guard let disks = await internalDisks(), !disks.isEmpty else {
                return HealthCheckResult(id: "storage.drive-health", group: .storage, title: L.s("storage.hc.health", "Drive health"), severity: .notTested,
                                         summary: L.s("storage.hc.health.none", "The drives could not be read."))
            }
            let results = disks.map { d in (d, verdict(d)) }
            let worst = results.max { $0.1.severity < $1.1.severity }!
            return HealthCheckResult(id: "storage.drive-health", group: .storage, title: L.s("storage.hc.health", "Drive health"), severity: worst.1.severity,
                                     summary: "\(worst.0.model): \(worst.1.headline)",
                                     advice: worst.1.reasons.first?.explanation,
                                     actionTitle: L.s("storage.action.open-smart", "Open SMART details"), action: open)
        },
        HealthCheckDefinition(id: "storage.free-space", group: .storage, order: 1, title: { L.s("storage.hc.space", "Free space") }, timeout: 5) {
            guard let f = bootFreeFraction() else {
                return HealthCheckResult(id: "storage.free-space", group: .storage, title: L.s("storage.hc.space", "Free space"), severity: .notTested,
                                         summary: L.s("storage.hc.space.none", "Free space could not be read."))
            }
            let sev = Recommendations.spaceSeverity(freeFraction: f.fraction)
            return HealthCheckResult(id: "storage.free-space", group: .storage, title: L.s("storage.hc.space", "Free space"), severity: sev,
                                     summary: L.s("storage.hc.space.sum", "{0} free on the startup disk ({1})", Format.bytes(f.free), Format.percent(f.fraction * 100)),
                                     advice: sev >= .warning ? L.s("storage.hc.space.advice", "Keep at least 10 % free: macOS needs room for updates, swap and snapshots.") : nil,
                                     actionTitle: sev >= .warning ? L.s("storage.action.free-space", "Free up space") : nil,
                                     action: sev >= .warning ? .page(PageID.storage.rawValue, target: "space") : nil)
        },
        HealthCheckDefinition(id: "storage.smart-trend", group: .storage, order: 2, title: { L.s("storage.hc.trend", "SMART trend") }, timeout: 30) {
            guard let disks = await internalDisks() else {
                return HealthCheckResult(id: "storage.smart-trend", group: .storage, title: L.s("storage.hc.trend", "SMART trend"), severity: .notTested,
                                         summary: L.s("storage.hc.health.none", "The drives could not be read."))
            }
            let histories = disks.map { SmartHistory.load(from: SmartHistory.url(forKey: $0.historyKey)) }
            guard histories.contains(where: { $0.count >= 2 }) else {
                return HealthCheckResult(id: "storage.smart-trend", group: .storage, title: L.s("storage.hc.trend", "SMART trend"), severity: .notTested,
                                         summary: L.s("storage.hc.trend.few", "Not enough SMART readings yet; the history grows while the app runs."))
            }
            let alerts = histories.flatMap { SmartHistory.alerts($0) }
            let sev = Severity.worst(alerts.map(\.severity))
            return HealthCheckResult(id: "storage.smart-trend", group: .storage, title: L.s("storage.hc.trend", "SMART trend"), severity: alerts.isEmpty ? .ok : sev,
                                     summary: alerts.first?.title ?? L.s("storage.hc.trend.ok", "No SMART value got worse."),
                                     advice: alerts.first?.explanation, actionTitle: alerts.isEmpty ? nil : L.s("storage.action.open-smart", "Open SMART details"),
                                     action: alerts.isEmpty ? nil : .page(PageID.storage.rawValue, target: "smart"))
        },
        HealthCheckDefinition(id: "storage.surface-scan", group: .storage, order: 3, title: { L.s("storage.hc.scan", "Last surface scan") }, timeout: 5) {
            let title = L.s("storage.hc.scan", "Last surface scan")
            guard let r = TestResultStore.shared.latest(kind: "surface-scan") else {
                return HealthCheckResult(id: "storage.surface-scan", group: .storage, title: title, severity: .notTested,
                                         summary: L.s("storage.hc.scan.never", "No surface scan run yet."),
                                         actionTitle: L.s("storage.smart.go-scan", "Run a surface scan"), action: .page(PageID.storage.rawValue, target: "tests"))
            }
            let old = Date().timeIntervalSince(r.date) > 30 * 86400
            return HealthCheckResult(id: "storage.surface-scan", group: .storage, title: title, severity: r.passed ? .ok : .critical,
                                     summary: r.passed ? L.s("storage.hc.scan.ok", "{0}: no unreadable blocks", Format.date(r.date))
                                                       : L.s("storage.hc.scan.bad", "{0}: {1} unreadable blocks", Format.date(r.date), r.integrityErrors),
                                     advice: r.passed ? nil : L.s("storage.hc.scan.advice", "Copy important data off this drive and plan a replacement."),
                                     actionTitle: L.s("storage.smart.go-scan", "Run a surface scan"), action: .page(PageID.storage.rawValue, target: "tests"),
                                     tag: old ? L.s("storage.hc.old", "OLD TEST") : nil)
        },
    ]
}

/// Report sections: disks, health, volumes.
enum StorageReport {
    static func sections() async -> [ReportSection] {
        let collected = await Task.detached(priority: .utility) { DiskCollector.collect() }.value
        guard case .success(let disks) = collected else {
            return [ReportSection(id: "storage.disks", title: L.s("storage.report.disks", "Drives"), severity: .notTested,
                                  summary: L.s("storage.hc.health.none", "The drives could not be read."))]
        }
        var verdicts: [(PhysicalDisk, DriveVerdictResult)] = []
        for d in disks { verdicts.append((d, StorageHealth.verdict(d))) }
        let worst = Severity.worst(verdicts.map { $0.1.severity })
        let diskTable = ReportTable(headers: [L.s("storage.report.drive", "Drive"), L.s("storage.report.size", "Size"), L.s("storage.report.bus", "Connection"),
                                              L.s("storage.report.state", "State")],
                                    rows: verdicts.map { d, v in [d.model, Format.bytes(d.sizeBytes), (d.isInternal ? L.s("storage.card.internal", "Internal") : L.s("storage.card.external", "External")) + " · " + d.busProtocol, v.headline] })
        var out = [ReportSection(id: "storage.disks", title: L.s("storage.report.disks", "Drives"), severity: worst,
                                 summary: verdicts.first.map { "\($0.0.model): \($0.1.headline)" }, table: diskTable)]
        for (d, v) in verdicts {
            var rows: [ReportRow] = [ReportRow(L.s("storage.report.verdict", "Verdict"), v.headline, severity: v.severity)]
            if let s = d.smart, s.hasDetail {
                rows += SmartExplain.rows(for: s).map { ReportRow($0.name, $0.value.isEmpty ? ($0.raw ?? "") : $0.value, severity: $0.status >= .warning ? $0.status : nil) }
                if let f = SmartHistory.forecast(SmartHistory.load(from: SmartHistory.url(forKey: d.historyKey))) {
                    rows.append(ReportRow(L.s("storage.report.forecast", "Endurance forecast"), SmartHistory.forecastText(f)))
                }
            }
            var notes = v.reasons.map { "\($0.title). \($0.explanation)" }
            if d.smart?.hasDetail != true { notes.append(L.s("storage.strip.no-smart", "This drive does not report health data to macOS (USB enclosures usually hide it). A surface scan still checks it.")) }
            out.append(ReportSection(id: "storage.health.\(d.id)", title: L.s("storage.report.health", "Health: {0}", d.model), severity: v.severity,
                                     summary: v.headline, rows: rows, notes: notes))
        }
        let vols = disks.flatMap { d in d.volumes.filter { $0.isUserFacing } }
        out.append(ReportSection(id: "storage.volumes", title: L.s("storage.report.volumes", "Volumes"),
                                 table: ReportTable(headers: [L.s("storage.report.volume", "Volume"), L.s("storage.report.fs", "Format"),
                                                              L.s("storage.report.size", "Size"), L.s("storage.report.free", "Free"), L.s("storage.report.mount", "Mounted at")],
                                                    rows: vols.map { [$0.name, $0.fileSystem ?? "", Format.bytes($0.sizeBytes), $0.freeBytes.map { Format.bytes($0) } ?? "", $0.mountPoint ?? ""] }),
                                 notes: [L.s("storage.report.apfs-note", "APFS volumes in one container share its free space; the free value is the container's.")]))
        if let scan = TestResultStore.shared.latest(kind: "surface-scan") {
            out.append(ReportSection(id: "storage.scan", title: L.s("storage.hc.scan", "Last surface scan"), severity: scan.passed ? .ok : .critical,
                                     summary: scan.passed ? L.s("storage.hc.scan.ok", "{0}: no unreadable blocks", Format.date(scan.date))
                                                          : L.s("storage.hc.scan.bad", "{0}: {1} unreadable blocks", Format.date(scan.date), scan.integrityErrors),
                                     duration: scan.durationSeconds))
        }
        return out
    }
}

/// Diagnostic package: disks.json, smart-history.json, diskutil-list.txt.
enum StorageDiagnostics {
    static let contributions: [DiagnosticContribution] = [
        DiagnosticContribution(id: "storage.disks", title: { L.s("storage.diag.disks", "Drives and SMART data") },
                               detail: { "disks.json, smart-history.json, diskutil-list.txt" }) { folder, redact in
            let collected = await Task.detached(priority: .utility) { DiskCollector.collect() }.value
            if case .success(var disks) = collected {
                // History is keyed by serial: load it before the serials are removed.
                var hist: [String: [SmartSample]] = [:]
                for (n, d) in disks.enumerated() {
                    hist[redact ? "\(d.id)-\(n)-\(d.model)" : d.historyKey] = SmartHistory.load(from: SmartHistory.url(forKey: d.historyKey))
                }
                if redact { for i in disks.indices { disks[i].serial = nil; disks[i].smart?.serial = nil } }
                try? AppPaths.writeJSON(disks, to: folder.appendingPathComponent("disks.json"))
                try? AppPaths.writeJSON(hist, to: folder.appendingPathComponent("smart-history.json"))
            }
            let r = await CommandRunner.run("/usr/sbin/diskutil", ["list"], timeout: 20)
            try? r.stdout.write(to: folder.appendingPathComponent("diskutil-list.txt"), atomically: true, encoding: .utf8)
        },
    ]
}
