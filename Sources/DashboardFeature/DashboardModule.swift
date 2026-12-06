import SwiftUI
import CheckupCore

/// Module descriptor wired into the app shell. Implementation schema: docs/schemas/dashboard-health.md
/// Pages, windows, toolbar entry, own health checks, report section, diagnostics and the launch hook live here.
public enum DashboardModule {
    public static let id = "dashboard-health"

    public static let descriptor: ModuleDescriptor = {
        LanguageStore.shared.register(bundle: .module)
        var m = ModuleDescriptor(id: id)
        m.pages = [
            PageDescriptor(id: .dashboard, group: .overview, order: 0, symbol: "gauge.medium",
                           title: { L.s("core.page.dashboard", "Dashboard") },
                           keywords: { [L.s("dash.kw.overview", "overview"), L.s("dash.kw.live", "live"), L.s("dash.kw.health", "health"),
                                        L.s("dash.kw.ping", "ping"), L.s("dash.kw.export", "export")] }) { DashboardPage() },
        ]
        m.windows = [
            WindowDescriptor(id: "health-check", title: { L.s("dash.window.health-check", "System Health Check") },
                             defaultSize: CGSize(width: 980, height: 720)) { value in HealthCheckWindow(value: value) },
        ]
        m.toolbar = [
            ToolbarEntry(id: "health", order: 10) { HealthToolbarButton() },
        ]
        m.healthChecks = OwnChecks.definitions
        m.reportSections = {
            guard let record = await MainActor.run(body: { HealthRunner.shared.lastRecord }) else { return [] }
            return [HealthReport.summarySection(record)]
        }
        m.diagnostics = [
            DiagnosticContribution(id: id + ".health-last",
                                   title: { L.s("dash.diag.title", "Last Health Check") },
                                   detail: { L.s("dash.diag.detail", "health-last.json: the results of the last System Health Check") }) { folder, _ in
                let source = AppPaths.file("health-last.json")
                guard FileManager.default.fileExists(atPath: source.path) else { return }
                let target = folder.appendingPathComponent("health-last.json")
                try? FileManager.default.removeItem(at: target)
                do { try FileManager.default.copyItem(at: source, to: target) } catch { AppLog.swallowed(error) }
            },
        ]
        m.onLaunch = {
            HealthMonitor.shared.start()
            if SettingsStore.shared.settings.pingBackgroundTracking { DashboardStore.shared.ping.setActive(true) }
        }
        m.onTerminate = {
            HealthMonitor.shared.stop()
            DashboardStore.shared.ping.setActive(false)
        }
        return m
    }()
}
