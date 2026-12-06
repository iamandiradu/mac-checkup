import SwiftUI
import CheckupCore

/// Module descriptor wired into the app shell. Implementation schema: docs/schemas/software.md
public enum SoftwareModule {
    public static let id = "software"

    public static let descriptor: ModuleDescriptor = {
        LanguageStore.shared.register(bundle: .module)
        var m = ModuleDescriptor(id: id)
        m.pages = [
            PageDescriptor(id: .applications, group: .system, order: 0, symbol: "square.grid.2x2",
                           title: { L.s("core.page.applications", "Applications") },
                           keywords: { [L.s("soft.kw.uninstall", "uninstall"), "apps", "rosetta", "homebrew"] }) { ApplicationsPage() },
            PageDescriptor(id: .backgroundItems, group: .system, order: 1, symbol: "gearshape.2",
                           title: { L.s("core.page.background-items", "BackgroundItems") },
                           keywords: { [L.s("soft.kw.services", "services"), "launchd", "daemon", "agent", "spotlight", L.s("soft.kw.updates", "updates")] }) { BackgroundItemsPage() },
            PageDescriptor(id: .processes, group: .system, order: 2, symbol: "list.bullet.rectangle",
                           title: { L.s("core.page.processes", "Processes") },
                           keywords: { [L.s("soft.kw.taskManager", "task manager"), "kill", "cpu"] }) { ProcessesPage() },
            PageDescriptor(id: .loginItems, group: .system, order: 3, symbol: "power",
                           title: { L.s("core.page.login-items", "LoginItems") },
                           keywords: { [L.s("soft.kw.startup", "startup"), L.s("soft.kw.boot", "boot time")] }) { LoginItemsPage() },
        ]
        m.windows = [
            WindowDescriptor(id: "process-analyzer", title: { L.s("soft.window.process-analyzer", "Process Analyzer") },
                             defaultSize: CGSize(width: 820, height: 760)) { value in ProcessAnalyzerWindow(value: value) },
            WindowDescriptor(id: "pinned-process", title: { L.s("soft.window.pinned-process", "Pinned process") },
                             defaultSize: CGSize(width: 250, height: 200)) { value in PinnedProcessWindow(value: value) },
        ]
        m.healthChecks = SoftwareHealth.checks
        m.reportSections = { await SoftwareReport.sections() }
        m.diagnostics = SoftwareDiagnostics.contributions
        m.onLaunch = { onLaunch() }
        m.onTerminate = { PausedProcesses.shared.resumeAll() }
        return m
    }()

    @MainActor
    static func onLaunch() {
        let journal = ChangeJournal.shared
        journal.registerReverter(kind: ServiceController.kind) { record in await ServiceController().revert(record) }
        journal.registerReverter(kind: LoginItemActions.kind) { record in await LoginItemActions.revert(record) }
        journal.registerReverter(kind: UpdateControl.kind) { record in await UpdateControl.revert(record) }
        journal.registerReverter(kind: SpotlightSwitch.kind) { record in await SpotlightSwitch.revert(record) }
        // Processes paused in a session that ended abnormally are resumed (identity checked by start time).
        let resumed = PausedProcesses.shared.resumeAll()
        if resumed > 0 { AppLog.info("software: resumed \(resumed) processes paused in the previous session") }
        // Boot time sample of this boot + background-items badge, off the critical launch path.
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 15_000_000_000)
            let items = await LaunchdCollector.collect(includeSystem: false)
            let auto = items.filter { $0.runAtLoad || $0.keepAlive }.count
            BootHistoryStore.shared.sampleCurrentBoot(loginItems: auto)
            let fm = FileManager.default
            let problems = items.flatMap { ServiceProblems.evaluate($0, fileExists: fm.fileExists(atPath:)) }.filter { $0.severity >= .warning }
            AppRouter.shared.setBadge(problems.isEmpty ? nil : PageBadge(text: "\(problems.count)", severity: .warning), for: .backgroundItems)
        }
    }
}
