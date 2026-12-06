import SwiftUI
import CheckupCore

/// Module descriptor wired into the app shell. Implementation schema: docs/schemas/diagnostics-tools.md
/// Add pages, windows, health checks, report sections, diagnostics and launch hooks HERE; never edit the app target or core.
public enum DiagnosticsModule {
    public static let id = "diagnostics-tools"

    public static let descriptor: ModuleDescriptor = {
        LanguageStore.shared.register(bundle: .module)
        var m = ModuleDescriptor(id: id)
        m.pages = [
            PageDescriptor(id: .tools, group: .system, order: 4, symbol: "wrench.and.screwdriver",
                           title: { L.s("core.page.tools", "Tools") },
                           keywords: { [L.s("diag.kw.repair", "repair"), L.s("diag.kw.clean", "clean"), L.s("diag.kw.optimize", "optimize"), L.s("diag.kw.shutdown", "shutdown timer")] }) { ToolsPage() },
            PageDescriptor(id: .log, group: .diagnostics, order: 0, symbol: "doc.text.magnifyingglass",
                           title: { L.s("core.page.log", "Log") },
                           keywords: { [L.s("diag.kw.events", "events"), L.s("diag.kw.errors", "errors"), "Console"] }) { LogPage() },
            PageDescriptor(id: .crashes, group: .diagnostics, order: 1, symbol: "exclamationmark.triangle",
                           title: { L.s("core.page.crashes", "Crashes") },
                           keywords: { [L.s("diag.kw.panic", "kernel panic"), L.s("diag.kw.stability", "stability")] }) { CrashesPage() },
            PageDescriptor(id: .extensions, group: .diagnostics, order: 2, symbol: "puzzlepiece.extension",
                           title: { L.s("core.page.extensions", "Extensions") },
                           keywords: { [L.s("diag.kw.drivers", "drivers"), "kext", "USB"] }) { ExtensionsPage() },
        ]
        m.windows = [
            WindowDescriptor(id: "crash-detail", title: { L.s("diag.window.crash-detail", "Crash details") }) { value in CrashDetailWindow(value: value) },
        ]
        m.healthChecks = DiagnosticsHealth.checks
        m.reportSections = { await DiagnosticsReport.sections() }
        m.diagnostics = DiagnosticsPackage.contributions
        m.onLaunch = {
            ChangeJournal.shared.registerReverter(kind: OptimizeTweaks.journalKind) { rec in await DiagnosticsModule.revertTweak(rec) }
            ChangeJournal.shared.registerReverter(kind: Hibernate.journalKind) { rec in await Hibernate.revert(rec) }
            ChangeJournal.shared.registerReverter(kind: ShellActions.journalKind) { rec in await ShellActions.revert(rec) }
            ShutdownTimerStore.shared.restore()
            CrashStore.shared.refreshBadge()
        }
        return m
    }()

    /// Finds the tweak named by the journal key and restores the saved original exactly.
    static func revertTweak(_ rec: ChangeRecord) async -> Bool {
        let prefix = OptimizeTweaks.journalKey("")
        guard rec.key.hasPrefix(prefix) else { return false }
        let tweakID = String(rec.key.dropFirst(prefix.count))
        let tweaks = OptimizeTweaks.all
        guard let t = tweaks.first(where: { $0.id == tweakID }) else { return false }
        if t.needsAdmin, let script = t.revertScript?(rec.original) {
            let r = await CommandRunner.runAdmin(script: script, prompt: L.s("diag.opt.adminPrompt", "Mac Checkup wants to change system settings you selected."))
            // Keep the record unless the original is really back (read back, not just the exit code).
            guard r.ok else { return false }
            return await Optimizer.isRestored(t, original: rec.original)
        }
        guard await t.revert(rec.original) else { return false }
        return await Optimizer.isRestored(t, original: rec.original)
    }
}
