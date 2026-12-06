import SwiftUI
import CheckupCore

/// Module descriptor wired into the app shell. Implementation schema: docs/schemas/shell-settings.md
public enum ShellModule {
    public static let id = "shell-settings"

    public static let descriptor: ModuleDescriptor = {
        LanguageStore.shared.register(bundle: .module)
        var m = ModuleDescriptor(id: id)
        m.pages = [
            PageDescriptor(id: .settings, group: .pinned, order: 0, symbol: "gearshape",
                           title: { L.s("core.page.settings", "Settings") },
                           keywords: { SettingsIndex.entries.map { SettingsIndex.translateCurrent($0.titleKey) } }) { SettingsPage() },
        ]
        m.windows = [
            WindowDescriptor(id: "about", title: { L.s("shell.window.about", "About Mac Checkup") }, defaultSize: CGSize(width: 520, height: 520)) { value in AboutWindow(value: value) },
            WindowDescriptor(id: "features", title: { L.s("shell.window.features", "What Mac Checkup can do") }, defaultSize: CGSize(width: 820, height: 620)) { value in FeaturesWindow(value: value) },
            WindowDescriptor(id: "licenses", title: { L.s("shell.window.licenses", "Licenses") }, defaultSize: CGSize(width: 600, height: 520)) { value in LicensesWindow(value: value) },
            WindowDescriptor(id: "developer", title: { L.s("shell.window.developer", "Developer panel") }, defaultSize: CGSize(width: 860, height: 680)) { value in DeveloperPanelWindow(value: value) },
            WindowDescriptor(id: "welcome", title: { L.s("shell.window.welcome", "Welcome") }, defaultSize: CGSize(width: 580, height: 520)) { _ in WelcomeNoticeView() },
        ]
        m.toolbar = [
            ToolbarEntry(id: "screenshot", order: 20) { ScreenshotToolbarButton() },
            ToolbarEntry(id: "notifications", order: 30) { NotificationsToolbarButton() },
        ]
        m.healthChecks = [ShellHealth.setupCheck]
        m.diagnostics = [
            DiagnosticContribution(id: "shell.self-test", title: { L.s("shell.diag.selfTest", "Mac Checkup self-test") },
                                   detail: { "self-test.txt" }) { folder, _ in
                let items = await SelfTest.run()
                try? SelfTest.text(items).write(to: folder.appendingPathComponent("self-test.txt"), atomically: true, encoding: .utf8)
            },
            DiagnosticContribution(id: "shell.unknown-hardware", title: { L.s("shell.diag.hardware", "Sensor and chip details") },
                                   detail: { "unknown-hardware.txt" }) { folder, _ in
                let text = await UnknownHardwareReport.build()
                try? text.write(to: folder.appendingPathComponent("unknown-hardware.txt"), atomically: true, encoding: .utf8)
            },
        ]
        m.onLaunch = { ShellRuntime.shared.launch() }
        m.onTerminate = { ShellRuntime.shared.terminate() }
        return m
    }()
}

/// Health check "Mac Checkup setup" (group system, info at most).
enum ShellHealth {
    static let setupCheck = HealthCheckDefinition(id: "shell.setup", group: .system, order: 900,
                                                  title: { L.s("shell.health.title", "Mac Checkup setup") }, timeout: 5) {
        let sources = await MainActor.run { SensorHub.shared.sources }
        let alertsOn = SettingsStore.shared.settings.notificationsEnabled
        let authorized = await MainActor.run { NotificationHub.shared.systemAuthorized }
        let writable = AppPaths.isWritableDirectory(AppPaths.dataRoot)
        return evaluate(sources: sources, hasBattery: MachineInfo.current.hasBattery, hasFans: MachineInfo.current.hasFans,
                        alertsOn: alertsOn, notificationsAuthorized: authorized, dataWritable: writable)
    }

    /// Pure verdict (unit-tested).
    static func evaluate(sources: SensorSources, hasBattery: Bool, hasFans: Bool, alertsOn: Bool,
                         notificationsAuthorized: Bool?, dataWritable: Bool) -> HealthCheckResult {
        var issues: [String] = []
        var action: JumpAction? = .page(PageID.settings.rawValue, target: "advanced")
        var actionTitle = L.s("shell.health.openSettings", "Open Settings")
        if !dataWritable { issues.append(L.s("shell.health.dataNotWritable", "the data folder cannot be written, so settings and logs are not saved")) ; action = .page(PageID.settings.rawValue, target: "data") }
        if sources.safeMode { issues.append(L.s("shell.health.safeMode", "sensors run in safe mode after a crashed start")) }
        else if !SensorAccess.lines(sources, hasBattery: hasBattery, hasFans: hasFans).allSatisfy(\.ok) {
            issues.append(L.s("shell.health.sensorsMissing", "some sensor sources do not answer on this Mac"))
        }
        if alertsOn, notificationsAuthorized == false {
            issues.append(L.s("shell.health.notifDenied", "macOS notifications are turned off for Mac Checkup"))
            if dataWritable { action = .url(SettingsPane.notifications); actionTitle = L.s("shell.alerts.openNotifSettings", "Notification settings…") }
        }
        let title = L.s("shell.health.title", "Mac Checkup setup")
        if issues.isEmpty {
            return HealthCheckResult(id: "shell.setup", group: .system, title: title, severity: .ok,
                                     summary: L.s("shell.health.ok", "Sensors, alerts and the data folder are working."))
        }
        return HealthCheckResult(id: "shell.setup", group: .system, title: title, severity: .info,
                                 summary: L.s("shell.health.issues", "Mac Checkup works, but {0}.", issues.joined(separator: "; ")),
                                 advice: L.s("shell.health.advice", "See Settings for details. The rest of the checks are not affected."),
                                 actionTitle: actionTitle, action: action)
    }
}
