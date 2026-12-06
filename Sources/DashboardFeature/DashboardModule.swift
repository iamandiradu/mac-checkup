import SwiftUI
import CheckupCore

/// Module descriptor wired into the app shell. Implementation schema: docs/schemas/dashboard-health.md
/// Add pages, windows, health checks, report sections, diagnostics and launch hooks HERE; never edit the app target or core.
public enum DashboardModule {
    public static let id = "dashboard-health"

    public static let descriptor: ModuleDescriptor = {
        LanguageStore.shared.register(bundle: .module)
        var m = ModuleDescriptor(id: id)
        m.pages = [
            PageDescriptor(id: .dashboard, group: .overview, order: 0, symbol: "gauge.medium",
                           title: { L.s("core.page.dashboard", "Dashboard") }) { DashboardPage() },
        ]
        m.windows = [
            WindowDescriptor(id: "health-check", title: { L.s("dash.window.health-check", "System Health Check") }) { value in HealthCheckWindow(value: value) },
        ]
        m.toolbar = [
            ToolbarEntry(id: "health", order: 10) { HealthToolbarButton() },
        ]
        return m
    }()
}

/// Entry view of the "dashboard" page.
public struct DashboardPage: View {
    public init() {}
    public var body: some View {
        ScaffoldPlaceholder(title: L.s("core.page.dashboard", "Dashboard"), schema: "docs/schemas/dashboard-health.md")
    }
}

/// Auxiliary window "health-check".
public struct HealthCheckWindow: View {
    let value: String?
    public init(value: String? = nil) { self.value = value }
    public var body: some View {
        ScaffoldPlaceholder(title: L.s("dash.window.health-check", "System Health Check"), schema: "docs/schemas/dashboard-health.md")
    }
}

/// Toolbar item "health".
public struct HealthToolbarButton: View {
    public init() {}
    public var body: some View {
        Button { } label: { Image(systemName: "stethoscope") }
            .help(L.s("dash.toolbar.health", "Health"))
    }
}
