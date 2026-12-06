import SwiftUI
import CheckupCore

/// Module descriptor wired into the app shell. Implementation schema: docs/schemas/power.md
public enum PowerModule {
    public static let id = "power"

    public static let descriptor: ModuleDescriptor = {
        LanguageStore.shared.register(bundle: .module)
        var m = ModuleDescriptor(id: id)
        m.pages = [
            PageDescriptor(id: .power, group: .hardware, order: 2, symbol: "bolt.fill",
                           title: { L.s("core.page.power", "Power") },
                           keywords: { [L.s("power.kw.battery", "battery"), L.s("power.kw.sleep", "sleep"), L.s("power.kw.energy", "energy"),
                                        L.s("power.kw.lowPower", "Low Power Mode"), "pmset"] }) { PowerPage() },
        ]
        m.windows = [
            WindowDescriptor(id: "power-history", title: { L.s("power.window.power-history", "Power History") },
                             defaultSize: CGSize(width: 860, height: 640)) { value in PowerHistoryWindow(value: value) },
            WindowDescriptor(id: "power-check", title: { L.s("power.window.power-check", "Power check") },
                             defaultSize: CGSize(width: 640, height: 600)) { value in PowerCheckWindow(value: value) },
            WindowDescriptor(id: "battery-history", title: { L.s("power.window.battery-history", "Battery history") },
                             defaultSize: CGSize(width: 820, height: 700)) { value in BatteryHistoryWindow(value: value) },
        ]
        m.healthChecks = PowerHealthChecks.all(hasBattery: MachineInfo.current.hasBattery)
        m.reportSections = { await PowerModule.reportSections() }
        m.diagnostics = PowerDiagnostics.all
        m.onLaunch = { PowerModule.launch() }
        m.onTerminate = { PowerModule.terminate() }
        return m
    }()

    // MARK: Launch / terminate

    @MainActor
    static func launch() {
        let journal = ChangeJournal.shared
        journal.registerReverter(kind: Pmset.journalKind) { await Pmset.revert($0) }
        journal.registerReverter(kind: PowerJournal.scheduleKind) { await PowerJournal.revertSchedule($0) }
        journal.registerReverter(kind: PowerJournal.nvramKind) { await PowerJournal.revertNVRAM($0) }
        BatteryHistoryStore.shared.start()
        SessionPower.shared.start()
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            await restoreTemporaryLeftovers()
            await PowerStore.shared.refresh()
            postBatteryServiceIfNeeded()
        }
    }

    /// Temporary changes still in the journal at launch mean the last session did not quit cleanly.
    @MainActor
    static func restoreTemporaryLeftovers() async {
        let temp = ChangeJournal.shared.temporaryRecords.filter { $0.module == id }
        guard !temp.isEmpty else { return }
        if Confirm.ask(title: L.s("power.leftover.title", "Put back the energy settings changed only while Mac Checkup was open?"),
                       message: L.s("power.leftover.message", "Mac Checkup did not quit normally last time, so these temporary changes are still active:"),
                       details: temp.map(\.title), confirmTitle: L.s("power.undo.confirm", "Undo")) {
            await PowerActions.undo(temp)
        }
    }

    @MainActor
    static func postBatteryServiceIfNeeded() {
        let store = PowerStore.shared
        guard store.hasBattery, store.profile?.serviceRecommended == true else { return }
        NotificationHub.shared.post(AppNotification(kind: .batteryService, severity: .warning,
                                                    title: L.s("power.health.serviceTitle", "macOS recommends a battery service"),
                                                    body: L.s("power.health.serviceText", "The battery holds much less charge than when new or reports a fault. An Apple Store or authorised service provider can test and replace it."),
                                                    page: .power), dedupeKey: "power.batteryService")
    }

    @MainActor
    static func terminate() {
        KeepAwakeController.shared.stop()
        BatteryTestModel.shared.suspendForQuit()
        let temp = ChangeJournal.shared.temporaryRecords.filter { $0.module == id && $0.kind == Pmset.journalKind }
        guard let script = Pmset.revertScript(for: temp) else { return }
        // Synchronous at quit: one admin prompt puts every temporary change back.
        let source = "do shell script \(CommandRunner.appleScriptQuote(script)) with prompt \(CommandRunner.appleScriptQuote(L.s("power.admin.promptQuit", "Mac Checkup puts back the energy settings it changed only while it was open."))) with administrator privileges"
        let r = CommandRunner.runSync("/usr/bin/osascript", ["-e", source], timeout: 120)
        guard !r.cancelledByUser else { return }   // records stay: offered again at the next launch
        // Forget only the keys that are verifiably back; the rest are offered again at the next launch.
        let now = CommandRunner.runSync(Pmset.path, ["-g", "custom"], timeout: 10)
        guard now.ok else { return }
        for rec in Pmset.restoredRecords(temp, settings: Pmset.parseCustom(now.stdout)) { ChangeJournal.shared.forget(key: rec.key) }
    }

    // MARK: Report sections

    static func reportSections() async -> [ReportSection] {
        async let settingsTask = Pmset.read()
        async let profileTask = SystemPowerProfile.read()
        let battery = BatteryParser.read()
        let (settings, profile) = await (settingsTask, profileTask)
        var out: [ReportSection] = []

        if let b = battery {
            let pct = profile?.maximumCapacityPercent ?? b.healthPercent
            let v = BatteryVerdict.health(maxCapacityPercent: pct, cycles: b.cycleCount, designCycles: b.designCycleCount,
                                          condition: profile?.condition, temperatureC: b.temperatureC)
            let a = BatteryVerdict.assess(b, confirmed: true)
            var rows = [ReportRow(L.s("power.report.charge", "Charge"), "\(Format.percent(b.percent)) · \(BatteryVerdict.headline(a.verdict))", severity: a.severity)]
            if let pct { rows.append(ReportRow(L.s("power.health.title", "Battery health"), "\(Format.percent(pct)) · \(v.headline)", severity: v.severity)) }
            if let c = profile?.condition { rows.append(ReportRow(L.s("power.health.condition", "macOS says"), c)) }
            if let c = b.cycleCount { rows.append(ReportRow(L.s("power.batt.cycles", "Charge cycles"), b.designCycleCount.map { "\(c) / \($0)" } ?? "\(c)")) }
            if let w = b.fullChargeWh { rows.append(ReportRow(L.s("power.health.holdsNow", "Holds now"), Format.number(w, decimals: 1) + " Wh")) }
            if let w = b.designWh { rows.append(ReportRow(L.s("power.health.whenNew", "When new"), Format.number(w, decimals: 1) + " Wh")) }
            if let t = b.temperatureC { rows.append(ReportRow(L.s("power.batt.temperature", "Temperature"), Format.temperature(t))) }
            if let w = b.adapterWatts, b.externalConnected { rows.append(ReportRow(L.s("power.batt.adapter", "Power adapter"), "\(w) W")) }
            out.append(ReportSection(id: "power.battery", title: L.s("power.batt.title", "Battery"), severity: v.severity, summary: v.headline,
                                     rows: rows, notes: v.reasons.map { "\($0.title). \($0.explanation)" }))
        }

        if !settings.isEmpty {
            let sources = PowerSource.allCases.filter { settings[$0] != nil }
            let keys = ["powermode", "lowpowermode", "displaysleep", "sleep", "disksleep", "powernap", "womp", "tcpkeepalive", "standby", "hibernatemode", "autorestart", "lessbright"]
                .filter { k in sources.contains { settings[$0]?[k] != nil } }
            let table = ReportTable(headers: [L.s("power.report.setting", "Setting")] + sources.map(\.title),
                                    rows: keys.map { k in [PowerKeys.label(k)] + sources.map { s in settings[s]?[k].map { PowerKeys.valueText(k, $0) } ?? "" } })
            let changed = ChangeJournal.shared.records(module: id).map { "\($0.title): \($0.original.stringValue ?? "?") → \($0.applied.stringValue ?? "?")" }
            out.append(ReportSection(id: "power.settings", title: L.s("power.report.settings", "Energy settings"), table: table,
                                     notes: changed.isEmpty ? [] : [L.s("power.report.changed", "Changed by Mac Checkup (can be undone):")] + changed))
        }

        let events = PowerHistoryLoader.loadStored()
        let since = Date().addingTimeInterval(-14 * 86400)
        let recent = events.filter { $0.date >= since && $0.kind != .darkWake }.sorted { $0.date > $1.date }
        let unexpected = PowerTimeline.unexpectedCount(events, since: Date().addingTimeInterval(-30 * 86400))
        if !recent.isEmpty || unexpected > 0 {
            out.append(ReportSection(id: "power.events", title: L.s("power.recent.title", "Recent starts and stops"),
                                     severity: unexpected == 0 ? .ok : unexpected >= 3 ? .critical : .warning,
                                     summary: unexpected == 0 ? L.s("power.hist.noCrash", "No unexpected shut-downs in 30 days")
                                                              : L.s("power.hist.crashes", "{0} unexpected shut-downs in 30 days", unexpected),
                                     table: ReportTable(headers: [L.s("power.report.when", "When"), L.s("power.report.event", "Event"), L.s("power.report.detail", "Detail")],
                                                        rows: recent.prefix(40).map { [Format.date($0.date, time: true), PowerEventText.title($0), PowerEventText.detail($0)] })))
        }
        return out
    }
}
