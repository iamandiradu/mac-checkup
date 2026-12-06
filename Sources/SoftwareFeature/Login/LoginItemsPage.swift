import SwiftUI
import AppKit
import CheckupCore

/// Entry view of the "login-items" page (the Startup Manager analog).
public struct LoginItemsPage: View {
    @ObservedObject private var store = LoginStore.shared
    @ObservedObject private var boot = BootHistoryStore.shared
    @ObservedObject private var router = AppRouter.shared

    public init() {}

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            PageHeader(L.s("core.page.login-items", "Startup"), subtitle: subtitle) {
                HStack {
                    if store.busy { ProgressView().controlSize(.small) }
                    Button(L.s("soft.apps.reload", "Reload")) { store.load() }
                    Button(L.s("soft.login.settings", "Login Items settings")) { SettingsPane.open(SettingsPane.loginItems) }
                    Button(L.s("soft.bg.activityMonitor", "Activity Monitor")) { SoftOpen.activityMonitor() }
                }
            }
            OutcomeBanner(outcome: store.lastOutcome)
            switch store.state {
            case .loaded:
                content
            default:
                store.state.view(loadingText: L.s("soft.login.loading", "Reading what starts with your Mac…")) { _ in EmptyView() }
            }
        }
        .padding(20)
        .onAppear { store.loadIfNeeded(); consume() }
        .onChange(of: router.targetToken) { _, _ in consume() }
        .onChange(of: router.refreshToken) { _, _ in store.load() }
    }

    private var subtitle: String? {
        guard !store.entries.isEmpty else { return nil }
        let on = store.enabledCount
        return L.s("soft.login.counter", "{0} entries · {1} on", store.entries.count, on)
    }

    private func consume() {
        guard let t = router.consumeTarget(for: .loginItems) else { return }
        Task { @MainActor in
            for _ in 0..<40 where store.entries.isEmpty { try? await Task.sleep(nanoseconds: 250_000_000) }
            store.select(target: t)
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 10) {
            if store.automation == .denied {
                SectionCard(alert: .info) {
                    HStack {
                        Label(L.s("soft.login.noAutomation", "Apps that open at login cannot be listed: Mac Checkup is not allowed to ask System Events. Background agents are still listed."), systemImage: "lock")
                            .font(.callout)
                        Spacer()
                        Button(L.s("core.openSettings", "Open System Settings")) { SettingsPane.open(SettingsPane.automation) }
                    }
                }
            } else if case .failed(let t) = store.automation {
                Text(L.s("soft.login.openFailed", "The list of apps that open at login could not be read: {0}", t)).font(.caption).foregroundStyle(.secondary)
            }
            BootTimeCard(boot: boot)
            HStack {
                Picker("", selection: $store.segment) {
                    ForEach(LoginSegment.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 360)
                let high = store.entries.filter { $0.enabled && store.impact($0) == .high }.count
                let broken = store.entries.filter(\.broken).count
                Text(L.s("soft.login.highN", "High impact: {0}", high)).font(.caption).foregroundStyle(high > 0 ? .orange : .secondary)
                Text(L.s("soft.login.brokenN", "Broken: {0}", broken)).font(.caption).foregroundStyle(broken > 0 ? .red : .secondary)
                Spacer()
                SoftSearchField(prompt: L.s("soft.login.search", "Search name, developer or command"), text: $store.search)
            }
            HSplitView {
                LoginTable(store: store).frame(minWidth: 440)
                ScrollView {
                    if let e = store.selected {
                        LoginCard(entry: e, store: store)
                    } else {
                        LoginSummary(store: store, boot: boot)
                    }
                }
                .frame(minWidth: 300, idealWidth: 360, maxWidth: 460)
            }
            Text(L.s("soft.login.footer", "Turning a startup item off does not uninstall it. Changes apply at the next login. Removed items are kept in a backup."))
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct LoginTable: View {
    @ObservedObject var store: LoginStore

    var body: some View {
        let rows = store.visible()
        if rows.isEmpty {
            StateView(.empty(store.search.isEmpty ? L.s("soft.login.empty", "No apps or services start by themselves.") : L.s("soft.login.noMatch", "Nothing matches the search.")))
        } else {
            Table(rows, selection: $store.selectedID) {
                TableColumn(L.s("soft.login.col.program", "Program")) { e in
                    HStack(spacing: 6) {
                        Toggle("", isOn: Binding(get: { e.enabled }, set: { on in LoginCard.toggle(e, on, store: store) }))
                            .toggleStyle(.checkbox).labelsHidden().disabled(!e.isSwitchable || store.busy)
                        if let p = e.owningApp ?? (e.path?.hasSuffix(".app") == true ? e.path : nil) {
                            Image(nsImage: IconCache.icon(p)).resizable().frame(width: 16, height: 16)
                        }
                        VStack(alignment: .leading, spacing: 0) {
                            HStack(spacing: 4) {
                                Text(e.name).lineLimit(1).foregroundStyle(e.enabled ? .primary : .secondary)
                                if e.isNew(now: Date()) { StatusPill(L.s("soft.apps.new", "New"), severity: .info) }
                                if e.broken { StatusPill(L.s("soft.login.notFound", "File not found"), severity: .critical) }
                            }
                            if let d = e.developer { Text(d).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                        }
                    }
                }
                TableColumn(L.s("soft.login.col.impact", "Impact")) { e in
                    let i = store.impact(e)
                    StatusPill(i.title, severity: i.severity)
                }
                .width(min: 90, ideal: 110)
                TableColumn(L.s("soft.login.col.measured", "CPU at login")) { e in
                    Text(store.measures[e.id]?.cpuSeconds.map { L.s("soft.login.cpuS", "{0} s", Format.number($0, decimals: 1)) } ?? "")
                        .monospacedDigit().foregroundStyle(.secondary)
                }
                .width(min: 70, ideal: 90)
                TableColumn(L.s("soft.login.col.where", "Where")) { e in
                    Text(e.kind.whereText).foregroundStyle(.secondary).lineLimit(1).help(e.plistPath.map(SoftText.scrubHome) ?? e.path.map(SoftText.scrubHome) ?? "")
                }
                .width(min: 110, ideal: 160)
            }
            .contextMenu(forSelectionType: String.self) { ids in
                if let id = ids.first, let e = store.entries.first(where: { $0.id == id }) {
                    if e.isSwitchable {
                        Button(e.enabled ? L.s("soft.login.disable", "Disable at login") : L.s("soft.login.enable", "Enable at login")) { LoginCard.toggle(e, !e.enabled, store: store) }
                        Button(L.s("soft.login.remove", "Remove entry…")) { LoginCard.remove(e, store: store) }
                    }
                    if let p = e.plistPath ?? e.path { Button(L.s("soft.apps.reveal", "Reveal in Finder")) { SoftOpen.reveal(p) } }
                }
            } primaryAction: { ids in
                if let id = ids.first, let e = store.entries.first(where: { $0.id == id }), e.isSwitchable {
                    LoginCard.toggle(e, !e.enabled, store: store)
                }
            }
        }
    }
}

struct LoginCard: View {
    let entry: LoginEntry
    @ObservedObject var store: LoginStore

    @MainActor
    static func toggle(_ e: LoginEntry, _ on: Bool, store: LoginStore) {
        guard e.isSwitchable else { return }
        let ok = Confirm.ask(title: on ? L.s("soft.login.enableQ", "Start {0} at login again?", e.name) : L.s("soft.login.disableQ", "Stop {0} from starting at login?", e.name),
                             message: on ? L.s("soft.login.enableM", "It will start automatically at the next login.")
                                         : L.s("soft.login.disableM", "It still opens normally when you start it yourself. Turning it off only stops the automatic start. Changes apply at the next login."),
                             details: details(e, enable: on), confirmTitle: on ? L.s("soft.bg.turnOn", "Turn on") : L.s("soft.bg.turnOff", "Turn off"))
        if ok { Task { await store.setEnabled(e, on) } }
    }

    @MainActor
    static func remove(_ e: LoginEntry, store: LoginStore) {
        let ok = Confirm.ask(title: L.s("soft.login.removeQ", "Remove {0} from startup?", e.name),
                             message: e.kind == .openAtLogin ? L.s("soft.login.removeOpenM", "It is taken off the Login Items list. Undo adds it back.")
                                                              : L.s("soft.bg.removeMsg", "It is stopped and its settings file is moved to Mac Checkup's backup folder. Undo puts it back."),
                             details: details(e, enable: false), confirmTitle: L.s("soft.bg.removeBtn", "Remove"), destructive: true)
        if ok { Task { await store.remove(e) } }
    }

    @MainActor
    static func details(_ e: LoginEntry, enable: Bool) -> [String] {
        switch e.kind {
        case .openAtLogin:
            return [enable ? LoginItemActions.addScript(path: e.path ?? "", hidden: e.hidden ?? false) : LoginItemActions.deleteScript(name: e.name)]
        default:
            guard let li = e.launchItem else { return [] }
            return ServiceController.display(ServiceController().enableCommands(li, enabled: enable))
        }
    }

    var body: some View {
        let impact = store.impact(entry)
        let m = store.measures[entry.id]
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(entry.name).font(.title3.weight(.semibold))
                HStack {
                    if entry.broken { StatusPill(L.s("soft.login.notFound", "File not found"), severity: .critical) }
                    else { StatusPill(impact.title, severity: impact.severity) }
                    if entry.isNew(now: Date()) { StatusPill(L.s("soft.apps.new", "New"), severity: .info) }
                }
            }
            Text(explanation(impact)).font(.callout)
            SectionCard(L.s("soft.app.details", "Details")) {
                FactRow(L.s("soft.login.f.status", "Status"), entry.enabled ? L.s("soft.login.on", "On at login") : L.s("soft.login.off", "Off"))
                FactRow(L.s("soft.login.f.command", "Command"), entry.command.map(SoftText.scrubHome))
                FactRow(L.s("soft.bg.f.developer", "Developer"), entry.developer)
                FactRow(L.s("soft.login.f.file", "File"), fileText)
                FactRow(L.s("soft.bg.f.domain", "Where"), entry.kind.whereText)
                FactRow(L.s("soft.bg.f.plist", "Settings file"), entry.plistPath.map(SoftText.scrubHome))
                if let m {
                    FactRow(L.s("soft.login.f.cpu", "CPU used since login"), m.cpuSeconds.map { L.s("soft.login.cpuS", "{0} s", Format.number($0, decimals: 1)) })
                    FactRow(L.s("soft.login.f.mem", "Memory now"), m.footprintBytes.map { Format.bytes($0) })
                    FactRow(L.s("soft.login.f.delay", "Started after login"), m.startDelay.map { L.s("soft.login.cpuS", "{0} s", Format.number($0, decimals: 0)) })
                }
            }
            if m != nil {
                Text(L.s("soft.login.measuredNote", "Measured by Mac Checkup in this session. An estimate, not a figure from macOS.")).font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                if entry.isSwitchable {
                    Button(entry.enabled ? L.s("soft.login.disable", "Disable at login") : L.s("soft.login.enable", "Enable at login")) {
                        Self.toggle(entry, !entry.enabled, store: store)
                    }.disabled(store.busy)
                    Button(L.s("soft.login.remove", "Remove entry…")) { Self.remove(entry, store: store) }.disabled(store.busy)
                } else if entry.kind == .appHelper {
                    Button(L.s("soft.login.settings", "Login Items settings")) { SettingsPane.open(SettingsPane.loginItems) }
                }
                if let p = entry.plistPath ?? entry.path { Button(L.s("soft.apps.reveal", "Reveal in Finder")) { SoftOpen.reveal(p) } }
                Button(L.s("soft.bg.close", "Back to summary")) { store.selectedID = nil }
            }
            if !entry.isSwitchable { Text(notSwitchableText).font(.caption).foregroundStyle(.secondary) }
            if entry.kind != .openAtLogin, entry.owningApp != nil {
                Text(L.s("soft.login.reinstall", "Some apps (for example Google and Microsoft updaters) add their helper again the next time they start. If it comes back, that is why.")).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.leading, 4)
    }

    private var fileText: String? {
        guard let p = entry.measuredPath ?? entry.path else { return nil }
        if entry.broken { return L.s("soft.login.missing", "missing") }
        if let s = entry.bundleSize { return L.s("soft.login.found", "found · {0}", Format.bytes(s)) }
        return FileManager.default.fileExists(atPath: p) ? L.s("soft.login.foundOnly", "found") : nil
    }

    private func explanation(_ impact: ImpactLevel) -> String {
        if entry.broken { return L.s("soft.login.ex.broken", "The file it should start no longer exists. It does nothing and can be removed.") }
        if entry.isApple { return L.s("soft.login.ex.system", "Part of macOS. Usually best left on.") }
        if entry.managed { return L.s("soft.login.managedNo", "Managed by your organisation. It cannot be changed here.") }
        if impact == .high { return L.s("soft.login.ex.high", "It uses a lot of the Mac's time when you log in. It still opens normally when you click it; turning it off only stops the automatic start.") }
        return L.s("soft.login.ex.default", "Starts automatically when you log in. Turning it off here does not uninstall it.")
    }

    private var notSwitchableText: String {
        switch entry.kind {
        case .appHelper: return L.s("soft.login.helperNo", "Only you can switch this item, in System Settings > General > Login Items & Extensions.")
        case .cron, .loginHook: return L.s("soft.login.legacyNo", "This older start mechanism is not switched from here. Ask a technician to remove it.")
        default: return entry.managed ? L.s("soft.login.managedNo", "Managed by your organisation. It cannot be changed here.") : L.s("soft.login.ex.system", "Part of macOS. Usually best left on.")
        }
    }
}

/// Shown when nothing is selected: what slowed the start, suggestions, added recently.
struct LoginSummary: View {
    @ObservedObject var store: LoginStore
    @ObservedObject var boot: BootHistoryStore
    @ObservedObject private var journal = ChangeJournal.shared

    var body: some View {
        let slow = store.entries.filter { store.measures[$0.id]?.cpuSeconds != nil && $0.enabled }
            .sorted { (store.measures[$0.id]?.cpuSeconds ?? 0) > (store.measures[$1.id]?.cpuSeconds ?? 0) }.prefix(5)
        let heavy = store.entries.filter { $0.enabled && $0.isSwitchable && store.impact($0) == .high }
        let broken = store.entries.filter(\.broken)
        let recent = store.entries.filter { $0.isNew(now: Date()) }
        let changes = journal.records(module: SoftwareModule.id).filter { $0.kind == LoginItemActions.kind || ($0.kind == ServiceController.kind && $0.original["action"]?.stringValue == "remove") }
        VStack(alignment: .leading, spacing: 12) {
            SectionCard(L.s("soft.login.slowed", "What slowed the start"), subtitle: L.s("soft.login.slowedSub", "Measured by Mac Checkup in this session")) {
                if slow.isEmpty {
                    Text(L.s("soft.login.noMeasure", "Nothing measured yet.")).font(.callout).foregroundStyle(.secondary)
                }
                ForEach(Array(slow)) { e in
                    Button { store.selectedID = e.id } label: {
                        HStack {
                            Text(e.name).lineLimit(1)
                            Spacer()
                            Text(L.s("soft.login.cpuS", "{0} s", Format.number(store.measures[e.id]?.cpuSeconds ?? 0, decimals: 1))).monospacedDigit().foregroundStyle(.secondary)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }
            SectionCard(L.s("soft.login.suggestions", "Suggestions")) {
                if heavy.isEmpty && broken.isEmpty {
                    Label(L.s("soft.login.noSuggestions", "Nothing to suggest. The start is in good shape."), systemImage: "checkmark.circle").foregroundStyle(.green).font(.callout)
                }
                if !heavy.isEmpty {
                    Text(L.s("soft.login.heavy", "{0} programs slow the start noticeably. Turning them off is reversible.", heavy.count)).font(.callout)
                }
                if !broken.isEmpty {
                    HStack {
                        Text(L.s("soft.login.broken", "{0} broken entries: the file no longer exists.", broken.count)).font(.callout)
                        Spacer()
                        Button(L.s("soft.login.clean", "Clean")) {
                            if Confirm.ask(title: L.s("soft.login.cleanQ", "Remove the {0} entries whose file no longer exists?", broken.count),
                                           message: L.s("soft.login.cleanM", "They start nothing. Their settings files are kept in a backup folder."),
                                           details: broken.map(\.name), confirmTitle: L.s("soft.bg.removeBtn", "Remove")) {
                                Task { await store.cleanBroken() }
                            }
                        }.buttonStyle(.accentLink)
                    }
                }
            }
            if !recent.isEmpty {
                SectionCard(L.s("soft.login.recent", "Added recently")) {
                    ForEach(recent) { e in
                        Button { store.selectedID = e.id } label: {
                            HStack { Text(e.name); StatusPill(L.s("soft.apps.new", "New"), severity: .info); Spacer() }.contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }
            }
            if !changes.isEmpty {
                SectionCard(L.s("soft.login.removedEntries", "Changed or removed entries")) {
                    ForEach(changes) { c in
                        HStack {
                            Text(c.title).font(.callout)
                            Spacer()
                            Button(L.s("soft.bg.undo", "Undo")) { Task { _ = await ChangeJournal.shared.revert(c.id); store.load() } }.buttonStyle(.accentLink)
                        }
                    }
                }
            }
            SectionCard(L.s("soft.login.more", "More")) {
                if let r = store.reopenWindows {
                    FactRow(L.s("soft.login.reopen", "Reopen windows when logging back in"), r ? L.s("soft.qs.on", "On") : L.s("soft.qs.off", "Off"))
                }
                if !store.btmLoaded {
                    Button(L.s("soft.login.btm", "Read the complete list (administrator)…")) { Task { await store.readBTM() } }
                    Text(L.s("soft.login.btmHint", "macOS keeps the full list of background items in a protected database. Reading it needs your password once.")).font(.caption).foregroundStyle(.secondary)
                }
                Text(L.s("soft.login.fus", "With fast user switching, only your own account's items are shown and changed.")).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// Boot time: last / average / slowest and a column chart (blue below average, orange above).
struct BootTimeCard: View {
    @ObservedObject var boot: BootHistoryStore
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let records = boot.records.filter { $0.total != nil }
        let avg = BootHistory.average(records)
        SectionCard(L.s("soft.boot.title", "Start time"), subtitle: L.s("soft.boot.sub", "Until login window + from login to desktop")) {
            if records.isEmpty {
                Text(L.s("soft.boot.none", "No start measured yet. The history starts when Mac Checkup first runs after a restart.")).font(.callout).foregroundStyle(.secondary)
            } else {
                HStack(spacing: 18) {
                    if let last = records.last { stat(L.s("soft.boot.last", "Last start"), last) }
                    if let avg { VStack(alignment: .leading) { Text(Format.number(avg, decimals: 1) + " s").font(.title3.monospacedDigit()); Text(L.s("soft.boot.avg", "Average")).font(.caption).foregroundStyle(.secondary) } }
                    if let s = BootHistory.slowest(records) { stat(L.s("soft.boot.slowest", "Slowest"), s) }
                    Spacer()
                }
                chart(records, avg: avg ?? 0).frame(height: 90)
                if records.count < 5 {
                    Text(L.s("soft.boot.short", "History starts when Mac Checkup first ran; it grows with every restart.")).font(.caption).foregroundStyle(.secondary)
                }
            }
            HStack {
                if boot.readingLog { ProgressView().controlSize(.small) }
                Button(L.s("soft.boot.readLog", "Read earlier starts from the system log")) { Task { await boot.readFromLog() } }
                    .disabled(boot.readingLog).buttonStyle(.accentLink)
                if let m = boot.logMessage { Text(m).font(.caption).foregroundStyle(.secondary) }
            }
            Text(L.s("soft.boot.note", "The time before the Apple logo (firmware) cannot be measured."))
                .font(.caption2).foregroundStyle(.secondary)
        }
    }

    private func stat(_ title: String, _ r: BootRecord) -> some View {
        VStack(alignment: .leading) {
            Text(Format.number(r.total ?? 0, decimals: 1) + " s").font(.title3.monospacedDigit())
            Text("\(title) · \(Format.date(r.bootTime))").font(.caption).foregroundStyle(.secondary)
        }
        .help(L.s("soft.boot.tip", "Until login window: {0} s · Login to desktop: {1} s",
                  Format.number(r.loginWindowSeconds ?? 0, decimals: 1), r.desktopSeconds.map { Format.number($0, decimals: 1) } ?? "?"))
    }

    private func chart(_ records: [BootRecord], avg: Double) -> some View {
        let pal = Palette.current(scheme)
        let shown = Array(records.suffix(20))
        let maxV = ChartScale.niceMax(shown.compactMap(\.total).max() ?? 1, floor: 10)
        return GeometryReader { geo in
            let w = geo.size.width / CGFloat(max(shown.count, 1))
            ZStack(alignment: .bottomLeading) {
                HStack(alignment: .bottom, spacing: 0) {
                    ForEach(shown) { r in
                        let h = CGFloat((r.total ?? 0) / maxV) * geo.size.height
                        RoundedRectangle(cornerRadius: 2)
                            .fill((r.total ?? 0) > avg ? pal.warning : pal.chartBlue)
                            .frame(width: max(2, w - 4), height: max(1, h))
                            .frame(width: w)
                            .help("\(Format.date(r.bootTime, time: true)) · \(Format.number(r.total ?? 0, decimals: 1)) s")
                    }
                }
                Path { p in
                    let y = geo.size.height - CGFloat(avg / maxV) * geo.size.height
                    p.move(to: CGPoint(x: 0, y: y)); p.addLine(to: CGPoint(x: geo.size.width, y: y))
                }
                .stroke(Color.secondary, style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            }
        }
    }
}
