import SwiftUI
import AppKit
import CheckupCore

/// Entry view of the "background-items" page (the Windows Services analog).
public struct BackgroundItemsPage: View {
    @ObservedObject private var store = BackgroundStore.shared
    @ObservedObject private var router = AppRouter.shared
    @ObservedObject private var journal = ChangeJournal.shared

    public init() {}

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            PageHeader(L.s("core.page.background-items", "Background services"),
                       subtitle: L.s("soft.bg.subtitle", "Programs that macOS starts by itself and keeps running in the background")) {
                HStack {
                    if store.busy { ProgressView().controlSize(.small) }
                    Button(L.s("soft.apps.reload", "Reload")) { store.load() }
                    Button(L.s("soft.bg.activityMonitor", "Activity Monitor")) { SoftOpen.activityMonitor() }
                }
            }
            OutcomeBanner(outcome: store.lastOutcome)
            switch store.state {
            case .loaded:
                content
            default:
                store.state.view(loadingText: L.s("soft.bg.loading", "Reading background services…")) { _ in EmptyView() }
            }
        }
        .padding(20)
        .onAppear { store.loadIfNeeded(); consume() }
        .onChange(of: router.targetToken) { _, _ in consume() }
        .onChange(of: router.refreshToken) { _, _ in store.load() }
        .onChange(of: store.selectedID) { _, _ in if let s = store.selected { store.loadRuntime(s) } }
    }

    private func consume() {
        guard let t = router.consumeTarget(for: .backgroundItems) else { return }
        Task { @MainActor in
            for _ in 0..<40 where store.items.isEmpty { try? await Task.sleep(nanoseconds: 250_000_000) }
            store.select(label: t)
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 10) {
            let problems = store.problems
            if !problems.isEmpty {
                SectionCard(L.s("soft.bg.problems", "Needs attention"), alert: Severity.worst(problems.map(\.severity))) {
                    ProblemList(problems, allGoodText: "", limit: 4)
                }
            }
            HStack(spacing: 8) {
                Picker("", selection: $store.view) {
                    ForEach(ServiceView.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 360)
                if store.view == .all {
                    Toggle(L.s("soft.bg.showSystem", "Show macOS items"), isOn: $store.showSystem).toggleStyle(.checkbox)
                }
                Spacer()
                SoftSearchField(prompt: L.s("soft.bg.search", "Search service or developer"), text: $store.search)
            }
            if store.view == .nonApple {
                Text(L.s("soft.bg.nonAppleHint", "Services that are not part of macOS. The first place to look when a Mac behaves oddly."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            HSplitView {
                ServicesTable(store: store).frame(minWidth: 440)
                ScrollView {
                    if let item = store.selected {
                        ServiceCard(item: item, store: store)
                    } else {
                        VStack(alignment: .leading, spacing: 12) {
                            ServicesSummary(store: store, journal: journal)
                            QuickSwitchesCard(store: store)
                            UpdatesControlCard(store: store)
                        }
                    }
                }
                .frame(minWidth: 320, idealWidth: 380, maxWidth: 480)
            }
        }
    }
}

struct ServicesTable: View {
    @ObservedObject var store: BackgroundStore

    var body: some View {
        let rows = store.visible()
        if rows.isEmpty {
            StateView(.empty(store.search.isEmpty ? L.s("soft.bg.noneInView", "No services in this view.") : L.s("soft.bg.noMatch", "No service matches the search.")))
        } else {
            Table(rows, selection: $store.selectedID) {
                TableColumn(L.s("soft.bg.col.service", "Service")) { item in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(ServiceKnowledge.friendlyName(for: item)).lineLimit(1)
                        Text(item.label).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                TableColumn(L.s("soft.bg.col.status", "Status")) { item in
                    let s = ServiceCard.status(item)
                    StatusPill(s.0, severity: s.1)
                }
                .width(min: 90, ideal: 120)
                TableColumn(L.s("soft.bg.col.starts", "Starts")) { item in
                    Text(ServiceCard.startMode(item)).foregroundStyle(.secondary).lineLimit(1)
                }
                .width(min: 90, ideal: 130)
                TableColumn(L.s("soft.bg.col.risk", "Risk")) { item in
                    let r = ServiceKnowledge.risk(for: item)
                    Text(r.title).font(.caption).foregroundStyle(.secondary)
                }
                .width(min: 70, ideal: 100)
            }
        }
    }
}

/// Selected service card.
struct ServiceCard: View {
    let item: LaunchItem
    @ObservedObject var store: BackgroundStore

    nonisolated static func status(_ item: LaunchItem) -> (String, Severity) {
        if item.disabled { return (L.s("soft.bg.st.disabled", "Disabled"), .notTested) }
        if let pid = item.pid { return (L.s("soft.bg.st.running", "Running · PID {0}", pid), .ok) }
        if let s = item.lastExitStatus, s != 0 {
            return (s < 0 ? L.s("soft.bg.st.killed", "Stopped by signal {0}", -s) : L.s("soft.bg.st.failing", "Failed · code {0}", s), item.keepAlive ? .warning : .info)
        }
        if !item.loaded { return (L.s("soft.bg.st.notLoaded", "Not loaded"), .notTested) }
        return (L.s("soft.bg.st.stopped", "Not running"), .notTested)
    }

    nonisolated static func startMode(_ item: LaunchItem) -> String {
        if item.disabled { return L.s("soft.bg.start.disabled", "Disabled") }
        if item.keepAlive { return L.s("soft.bg.start.keepAlive", "At start · kept alive") }
        if item.runAtLoad { return item.domain.isDaemon ? L.s("soft.bg.start.boot", "At boot") : L.s("soft.bg.start.login", "At login") }
        if item.startInterval != nil || item.hasCalendarInterval { return L.s("soft.bg.start.timer", "On a schedule") }
        return L.s("soft.bg.start.demand", "On demand")
    }

    var body: some View {
        let risk = ServiceKnowledge.risk(for: item)
        let protected = ServiceKnowledge.isProtected(item)
        let problems = ServiceProblems.evaluate(item, fileExists: FileManager.default.fileExists(atPath:))
        let s = Self.status(item)
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(ServiceKnowledge.friendlyName(for: item)).font(.title3.weight(.semibold))
                Text(item.label).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                HStack { StatusPill(s.0, severity: s.1); StatusPill(risk.title, severity: risk.severity) }
            }
            if !problems.isEmpty { ProblemList(problems.map { var p = $0; p.action = nil; p.actionTitle = nil; return p }, allGoodText: "") }
            Text(ServiceKnowledge.description(for: item)).font(.callout)
            Text(risk.advice).font(.callout).foregroundStyle(.secondary)
            if ServiceKnowledge.isManaged(item.label) {
                Label(L.s("soft.bg.managed", "Managed by your organisation. Mac Checkup does not change it."), systemImage: "building.2").font(.callout)
            }
            if item.keepAlive && !item.disabled {
                Label(L.s("soft.bg.keepAliveNote", "macOS restarts this service by itself. Use Disable to keep it off."), systemImage: "arrow.clockwise").font(.caption).foregroundStyle(.secondary)
            }
            SectionCard(L.s("soft.app.details", "Details")) {
                FactRow(L.s("soft.bg.f.starts", "Starts"), Self.startMode(item))
                FactRow(L.s("soft.bg.f.domain", "Where"), item.domain.title)
                FactRow(L.s("soft.bg.f.developer", "Developer"), item.vendor)
                FactRow(L.s("soft.bg.f.program", "Program"), item.executable.map(SoftText.scrubHome))
                FactRow(L.s("soft.bg.f.plist", "Settings file"), item.plistURL.map { SoftText.scrubHome($0.path) })
                FactRow(L.s("soft.bg.f.runs", "Started since boot"), item.runs.map { L.s("soft.bg.f.runsN", "{0} times", $0) })
                FactRow(L.s("soft.bg.f.owner", "Belongs to"), item.owningApp.map { ($0 as NSString).lastPathComponent })
                FactRow(L.s("soft.bg.f.provides", "Provides"), provides)
                FactRow(L.s("soft.bg.f.trigger", "Triggered by"), triggers)
            }
            if item.domain.isSystem {
                Text(L.s("soft.bg.readOnly", "Items that are part of macOS cannot be changed.")).font(.caption).foregroundStyle(.secondary)
            } else {
                HStack {
                    Button(L.s("soft.bg.start", "Start")) { confirmThen(L.s("soft.bg.confirmStart", "Start {0}?", ServiceKnowledge.friendlyName(for: item)), ServiceController().startCommands(item)) { await store.start(item) } }
                        .disabled(item.isRunning || item.disabled || store.busy)
                    Button(L.s("soft.bg.stop", "Stop")) { confirmThen(L.s("soft.bg.confirmStop", "Stop {0}?", ServiceKnowledge.friendlyName(for: item)), ServiceController().stopCommands(item)) { await store.stop(item) } }
                        .disabled(!item.isRunning || protected || store.busy)
                    Picker("", selection: Binding(get: { !item.disabled }, set: { on in toggle(on) })) {
                        Text(L.s("soft.bg.enabled", "Enabled")).tag(true)
                        Text(L.s("soft.bg.disabledOpt", "Disabled")).tag(false)
                    }
                    .pickerStyle(.segmented).labelsHidden().frame(width: 180)
                    .disabled((protected && !item.disabled) || store.busy)
                }
                if protected {
                    Text(L.s("soft.bg.protected", "macOS needs this service, so Mac Checkup does not turn it off.")).font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    if let p = item.plistURL { Button(L.s("soft.apps.reveal", "Reveal in Finder")) { SoftOpen.reveal(p.path) } }
                    if !protected, item.plistURL != nil {
                        Button(L.s("soft.bg.remove", "Remove…")) { remove() }.disabled(store.busy)
                    }
                    Button(L.s("soft.bg.close", "Back to summary")) { store.selectedID = nil }
                }
                Text(item.domain.needsAdmin ? L.s("soft.bg.needsAdmin", "Changes to system daemons ask for your password.") : L.s("soft.bg.noAdmin", "Changes apply to your account and can be undone from this page or Tools > History."))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.leading, 4)
    }

    private var provides: String? {
        var parts = item.machServices.prefix(3).map { $0 }
        if item.machServices.count > 3 { parts.append("+\(item.machServices.count - 3)") }
        if item.hasSockets { parts.append(L.s("soft.bg.sockets", "network or local sockets")) }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    private var triggers: String? {
        var parts: [String] = []
        if let i = item.startInterval { parts.append(L.s("soft.bg.every", "every {0}", Format.duration(TimeInterval(i)))) }
        if item.hasCalendarInterval { parts.append(L.s("soft.bg.calendar", "a calendar schedule")) }
        if !item.watchPaths.isEmpty { parts.append(L.s("soft.bg.watch", "changes to {0}", item.watchPaths.map(SoftText.scrubHome).joined(separator: ", "))) }
        if !item.queueDirectories.isEmpty { parts.append(L.s("soft.bg.queue", "files in {0}", item.queueDirectories.map(SoftText.scrubHome).joined(separator: ", "))) }
        return parts.isEmpty ? nil : parts.joined(separator: "; ")
    }

    private func confirmThen(_ title: String, _ commands: [[String]], _ action: @escaping () async -> Void) {
        guard Confirm.ask(title: title, message: item.domain.needsAdmin ? L.s("soft.bg.needsAdmin", "Changes to system daemons ask for your password.") : "",
                          details: ServiceController.display(commands), confirmTitle: L.s("soft.ui.continue", "Continue")) else { return }
        Task { await action() }
    }

    private func toggle(_ on: Bool) {
        let name = ServiceKnowledge.friendlyName(for: item)
        let title = on ? L.s("soft.bg.confirmEnable", "Turn on {0}?", name) : L.s("soft.bg.confirmDisable", "Turn off {0}?", name)
        let msg = on ? L.s("soft.bg.enableMsg", "It will start again as its settings say.")
                     : L.s("soft.bg.disableMsg", "It stops now and does not start again until you turn it back on. Its app keeps working, but features that need this service may not.")
        guard Confirm.ask(title: title, message: msg, details: ServiceController.display(ServiceController().enableCommands(item, enabled: on)),
                          confirmTitle: on ? L.s("soft.bg.turnOn", "Turn on") : L.s("soft.bg.turnOff", "Turn off")) else { return }
        Task { await store.setEnabled(item, on) }
    }

    private func remove() {
        let folder = SoftFiles.launchdBackupFolder()
        guard Confirm.ask(title: L.s("soft.bg.confirmRemove", "Remove {0}?", ServiceKnowledge.friendlyName(for: item)),
                          message: L.s("soft.bg.removeMsg", "It is stopped and its settings file is moved to Mac Checkup's backup folder. Undo puts it back."),
                          details: ServiceController.display(ServiceController().removeCommands(item, backupFolder: folder)),
                          confirmTitle: L.s("soft.bg.removeBtn", "Remove"), destructive: true) else { return }
        Task { await store.remove(item) }
    }
}

/// Summary when no service is selected: recent problems, changed from Mac Checkup, non-Apple count.
struct ServicesSummary: View {
    @ObservedObject var store: BackgroundStore
    @ObservedObject var journal: ChangeJournal

    var body: some View {
        let changes = ServiceController.changes(in: journal)
        let nonApple = store.items.filter { !$0.isApple && !$0.domain.isSystem }
        VStack(alignment: .leading, spacing: 12) {
            SectionCard(L.s("soft.bg.recent", "Recent problems"), subtitle: L.s("soft.bg.last7", "Last 7 days")) {
                incidentsView
            }
            if !changes.isEmpty {
                SectionCard(L.s("soft.bg.changed", "Changed from Mac Checkup")) {
                    ForEach(changes) { c in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(c.title).font(.callout)
                                Text(Format.date(c.date, time: true)).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button(L.s("soft.bg.undo", "Undo")) { Task { await store.undo(c) } }.buttonStyle(.accentLink).disabled(store.busy)
                        }
                    }
                }
            }
            SectionCard(L.s("soft.bg.others", "Services of other developers")) {
                HStack {
                    Text(L.s("soft.bg.othersN", "{0} services not part of macOS · {1} running", nonApple.count, nonApple.filter(\.isRunning).count)).font(.callout)
                    Spacer()
                    Button(L.s("soft.prob.show", "Show")) { store.view = .nonApple }.buttonStyle(.accentLink)
                }
            }
        }
    }

    @ViewBuilder
    private var incidentsView: some View {
        let known = Dictionary(store.items.map { ($0.label, $0) }, uniquingKeysWith: { a, _ in a })
        let crashRows = store.crashCounts.sorted { $0.value.last > $1.value.last }.prefix(3)
        switch store.incidents {
        case .idle, .loading:
            HStack { ProgressView().controlSize(.small); Text(L.s("soft.bg.readingLog", "Reading the system log…")).font(.callout).foregroundStyle(.secondary) }
        case .noPermission:
            Text(L.s("soft.bg.logNoAdmin", "Reading the system log needs an administrator account. Crash reports are still checked.")).font(.callout).foregroundStyle(.secondary)
        case .failed(let t):
            VStack(alignment: .leading) {
                Text(L.s("soft.bg.logFailed", "The system log could not be read.")).font(.callout)
                DisclosureGroup(L.s("soft.ui.details", "Details")) { Text(t).font(.caption).textSelection(.enabled) }
                Button(L.s("soft.ui.retry", "Retry")) { store.loadIncidents(force: true) }
            }
        case .loaded(let list):
            let relevant = list.filter { known[$0.label] != nil }.prefix(6)
            if relevant.isEmpty && crashRows.isEmpty {
                Label(L.s("soft.bg.noProblems", "No service problems in the last 7 days."), systemImage: "checkmark.circle").foregroundStyle(.green).font(.callout)
            }
            ForEach(Array(relevant)) { inc in
                Button { store.select(label: inc.label) } label: {
                    HStack {
                        VStack(alignment: .leading) {
                            Text(known[inc.label].map(ServiceKnowledge.friendlyName(for:)) ?? inc.label).font(.callout)
                            Text(L.s("soft.bg.incident", "{0} · {1} times · {2}",
                                     inc.kind == .crashed ? L.s("soft.bg.stoppedUnexpectedly", "stopped unexpectedly") : L.s("soft.bg.didNotStart", "did not start"),
                                     inc.count, SoftText.ago(inc.last))).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        StatusPill(inc.kind == .crashed ? L.s("soft.bg.crashed", "Crashed") : L.s("soft.bg.notStarted", "Did not start"), severity: inc.kind == .crashed ? .critical : .warning)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        ForEach(Array(crashRows), id: \.key) { row in
            HStack {
                Text(L.s("soft.bg.crashReports", "{0}: {1} crash reports, last {2}", row.key, row.value.count, SoftText.ago(row.value.last))).font(.caption)
                Spacer()
                StatusPill(L.s("soft.bg.crashed", "Crashed"), severity: .critical)
            }
        }
    }
}

/// "Quick switches": Mac equivalents of the Windows service toggles.
struct QuickSwitchesCard: View {
    @ObservedObject var store: BackgroundStore

    var body: some View {
        let managed = store.updateState?.managed ?? false
        SectionCard(L.s("soft.qs.title", "Quick switches"), subtitle: L.s("soft.qs.subtitle", "Common changes, one click each. All reversible.")) {
            VStack(alignment: .leading, spacing: 10) {
                switchRow(title: L.s("soft.qs.spotlight", "Spotlight indexing"),
                          detail: L.s("soft.qs.spotlight.d", "Indexes files for fast search in Spotlight, Finder and Mail."),
                          value: store.spotlightOn, disabled: managed) { on in
                    let ok = Confirm.ask(title: on ? L.s("soft.qs.spotlight.onQ", "Turn on Spotlight indexing?") : L.s("soft.qs.spotlight.offQ", "Turn off Spotlight indexing?"),
                                         message: on ? L.s("soft.qs.spotlight.onM", "macOS rebuilds the index; the Mac may be busy for a while.")
                                                     : L.s("soft.qs.spotlight.offM", "Spotlight, Finder search and search inside Mail will stop finding new files. You can turn it back on at any time."),
                                         details: [CommandRunner.shellCommand("/usr/bin/mdutil", Array(SpotlightSwitch.command(on: on).dropFirst()))],
                                         confirmTitle: L.s("soft.ui.continue", "Continue"))
                    if ok { Task { await store.setSpotlight(on) } }
                }
                linkRow(title: L.s("soft.qs.analytics", "Share Mac Analytics"),
                        detail: analyticsText, button: L.s("soft.qs.openPrivacy", "Open Analytics settings")) {
                    SettingsPane.open("x-apple.systempreferences:com.apple.preference.security?Privacy_Analytics")
                }
                linkRow(title: L.s("soft.qs.siri", "Siri suggestions"),
                        detail: L.s("soft.qs.siri.d", "Suggestions in Spotlight and apps. Change them in System Settings."), button: L.s("core.openSettings", "Open System Settings")) {
                    SettingsPane.open("x-apple.systempreferences:com.apple.Siri-Settings.extension")
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(L.s("soft.qs.sysmain", "App preloading (SysMain)")).font(.callout.weight(.medium))
                    Text(L.s("soft.qs.sysmain.d", "Not applicable: macOS manages memory compression and app caching itself, so there is nothing to switch."))
                        .font(.caption).foregroundStyle(.secondary)
                }
                if managed {
                    Label(L.s("soft.qs.managed", "Managed by your organisation"), systemImage: "building.2").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var analyticsText: String {
        let a = store.analytics
        guard let apple = a.apple else { return L.s("soft.qs.analytics.d", "Diagnostics and usage data sent to Apple and app developers.") }
        let state = apple ? L.s("soft.qs.on", "On") : L.s("soft.qs.off", "Off")
        let dev = a.developers.map { $0 ? L.s("soft.qs.on", "On") : L.s("soft.qs.off", "Off") } ?? "?"
        return L.s("soft.qs.analytics.state", "Sharing with Apple: {0}. Sharing with app developers: {1}.", state, dev)
    }

    private func switchRow(title: String, detail: String, value: Bool?, disabled: Bool, set: @escaping (Bool) -> Void) -> some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.callout.weight(.medium))
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if let value {
                Toggle("", isOn: Binding(get: { value }, set: set)).toggleStyle(.switch).labelsHidden().disabled(disabled || store.busy)
            } else {
                ProgressView().controlSize(.small)
            }
        }
    }

    private func linkRow(title: String, detail: String, button: String, action: @escaping () -> Void) -> some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.callout.weight(.medium))
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button(button, action: action).buttonStyle(.accentLink)
        }
    }
}

/// "macOS updates" control (the Windows Update blocking analog).
struct UpdatesControlCard: View {
    @ObservedObject var store: BackgroundStore

    var body: some View {
        SectionCard(L.s("soft.upd.title", "macOS updates")) {
            if let s = store.updateState {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L.s("soft.upd.auto", "Automatic updates")).font(.callout.weight(.medium))
                            Text(L.s("soft.upd.auto.d", "Off = macOS no longer checks, downloads or installs updates by itself. You can still update by hand in System Settings."))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Toggle("", isOn: Binding(get: { s.automaticOn }, set: { on in toggle(on, s) }))
                            .toggleStyle(.switch).labelsHidden().disabled(s.isReadOnly || store.busy)
                    }
                    if !s.automaticOn || !s.isReadOnly {
                        Toggle(L.s("soft.upd.security", "Also turn off security responses and system data files (not recommended)"), isOn: $store.includeSecurity)
                            .toggleStyle(.checkbox).font(.caption).disabled(s.isReadOnly)
                    }
                    if s.isReadOnly {
                        Label(L.s("soft.upd.managed", "Updates are managed by your organisation."), systemImage: "building.2").font(.callout)
                    }
                    if !s.pendingProducts.isEmpty {
                        Label(L.s("soft.upd.pending", "An update is already downloaded and waiting to install. It was prepared before automatic updates were turned off."), systemImage: "arrow.down.circle")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L.s("soft.upd.stay", "Stay on this macOS version")).font(.callout.weight(.medium))
                        Text(L.s("soft.upd.stay.d", "This Mac runs macOS {0}. macOS never installs a new major version without your agreement; postponing the offer is only possible through device management.", ProcessInfo.processInfo.operatingSystemVersionString))
                            .font(.caption).foregroundStyle(.secondary)
                        if let m = s.majorUpgradeOffered {
                            Text(L.s("soft.upd.offered", "macOS {0} is being offered.", m)).font(.caption)
                        }
                    }
                    HStack {
                        Button(L.s("soft.upd.saveScript", "Save restore script…")) {
                            if let url = UpdateControl.exportRestoreScript(current: s) { ReportExporter.reveal(url) }
                        }
                        Button(L.s("soft.upd.open", "Software Update settings")) { SettingsPane.open(SettingsPane.softwareUpdate) }.buttonStyle(.accentLink)
                    }
                    Text(L.s("soft.upd.scriptNote", "When you turn updates off, a restore script is also saved in /Library/Application Support/Mac Checkup, so updates can be turned back on without this app."))
                        .font(.caption2).foregroundStyle(.secondary)
                }
            } else {
                HStack { ProgressView().controlSize(.small); Text(L.s("soft.upd.reading", "Reading update settings…")).font(.callout).foregroundStyle(.secondary) }
            }
        }
    }

    private func toggle(_ on: Bool, _ s: UpdateSettingsState) {
        let details = on ? UpdateControl.setLines(UpdateControl.decodeOriginalOrDefault())
                         : UpdateControl.setLines(UpdateControl.offValues(includeSecurity: store.includeSecurity))
        let ok = Confirm.ask(title: on ? L.s("soft.upd.onQ", "Turn automatic updates back on?") : L.s("soft.upd.offQ", "Turn off automatic macOS updates?"),
                             message: on ? L.s("soft.upd.onM", "The settings saved before Mac Checkup changed them are restored exactly.")
                                         : L.s("soft.upd.offM", "Your Mac will miss bug and security fixes until you update by hand. The current values are saved and can be restored at any time."),
                             details: details, confirmTitle: L.s("soft.ui.continue", "Continue"), destructive: !on)
        if ok { Task { await store.setAutomaticUpdates(on) } }
    }
}

extension UpdateControl {
    /// The values "on" will restore (saved originals, else the macOS defaults).
    @MainActor
    static func decodeOriginalOrDefault() -> [String: Bool?] {
        if let r = ChangeJournal.shared.record(forKey: journalKey) { return decodeOriginal(r.original) }
        return ["AutomaticCheckEnabled": true, "AutomaticDownload": true, "commerce.AutoUpdate": true, "schedule": true]
    }
}
