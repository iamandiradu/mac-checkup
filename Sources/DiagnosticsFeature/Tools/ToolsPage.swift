import SwiftUI
import AppKit
import CheckupCore

/// Entry view of the "tools" page: repair, clean up & optimize, before a reinstall, tests & reports,
/// history, shutdown timer, shell quick actions and the permissions strip.
public struct ToolsPage: View {
    @ObservedObject private var router = AppRouter.shared
    @State private var sheet: ToolSheet?
    public init() {}

    enum ToolSheet: String, Identifiable {
        case autoClean, temporary, leftovers, optimize
        var id: String { rawValue }
    }

    public var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    PageHeader(L.s("core.page.tools", "Tools"), subtitle: L.s("diag.tools.subtitle", "Repair, clean up and prepare a Mac. Everything run here is kept in the history."))
                    PermissionsBanner()
                    RepairCard().id("repair")
                    CleanupCard(open: { sheet = $0 }).id("clean")
                    BeforeReinstallCard().id("reinstall")
                    TestsReportsCard().id("tests")
                    HistoryCard().id("history")
                    ShutdownTimerCard().id("shutdown")
                    ShellCard().id("shell")
                }
                .padding(20)
            }
            .onAppear { handle(router.consumeTarget(for: .tools), proxy) }
            .onChange(of: router.targetToken) { _, _ in handle(router.consumeTarget(for: .tools), proxy) }
        }
        .sheet(item: $sheet) { s in
            switch s {
            case .autoClean: CleanSheet(mode: .autoClean) { sheet = nil }
            case .temporary: CleanSheet(mode: .temporary) { sheet = nil }
            case .leftovers: CleanSheet(mode: .leftovers) { sheet = nil }
            case .optimize: OptimizeSheet { sheet = nil }
            }
        }
    }

    private func handle(_ target: String?, _ proxy: ScrollViewProxy) {
        guard let t = target else { return }
        switch t {
        case "optimize": sheet = .optimize; proxy.scrollTo("clean", anchor: .top)
        case "autoclean": sheet = .autoClean; proxy.scrollTo("clean", anchor: .top)
        case "repair", "clean", "reinstall", "tests", "history", "shutdown", "shell":
            withAnimation { proxy.scrollTo(t, anchor: .top) }
        default: break
        }
    }
}

// MARK: Repair

struct RepairCard: View {
    @ObservedObject private var store = RepairStore.shared
    @State private var quarantine: RepairOutcome?

    var body: some View {
        SectionCard(L.s("diag.repair.title", "Repair macOS"), subtitle: L.s("diag.repair.subtitle", "Each step shows its command, runs inside this page and explains the result")) {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(Repair.actions.filter(\.available)) { a in
                    VStack(alignment: .leading, spacing: 6) {
                        ToolRow(title: a.title, detail: a.explanation + " " + L.s("diag.repair.duration", "Takes {0}.", a.duration),
                                button: a.guideOnly ? nil : L.s("diag.repair.run", "Run"),
                                chips: a.needsAdmin ? [L.s("diag.chip.admin", "Needs admin")] : [],
                                disabled: store.running != nil) { store.run(a) }
                        if a.guideOnly {
                            HStack {
                                Button(L.s("diag.repair.openSU", "Open Software Update")) { SettingsPane.open(SettingsPane.softwareUpdate) }
                                Button(L.s("diag.repair.appleGuide", "Apple's instructions")) {
                                    if let u = URL(string: "https://support.apple.com/102655") { NSWorkspace.shared.open(u) }
                                }
                            }.controlSize(.small)
                        }
                        if store.running == a.id {
                            HStack(spacing: 8) {
                                if let p = store.progress[a.id] { ProgressView(value: Double(p), total: 100).frame(width: 200); Text("\(p)%").font(.caption.monospacedDigit()) }
                                else { ProgressView().controlSize(.small) }
                                Text(L.s("diag.repair.running", "Running. The app stays usable.")).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        if let r = store.results[a.id] { OutcomeView(outcome: r) }
                        if store.running == a.id || (store.results[a.id] != nil && !(store.output[a.id] ?? "").isEmpty) {
                            DisclosureGroup(L.s("diag.repair.output", "Tool output")) { MonoBox(text: store.output[a.id] ?? "", maxHeight: 160) }
                                .font(.caption)
                        }
                    }
                    Divider()
                }
                ToolRow(title: L.s("diag.repair.quarantine", "App 'is damaged and can't be opened'"),
                        detail: L.s("diag.repair.quarantine.x", "Removes the download flag from one app you choose, after a clear warning."),
                        button: L.s("diag.repair.quarantine.choose", "Choose app…"), disabled: store.running != nil) {
                    Task { @MainActor in quarantine = await Repair.clearQuarantine() }
                }
                if let q = quarantine { OutcomeView(outcome: q) }
            }
        }
    }
}

struct OutcomeView: View {
    var outcome: RepairOutcome
    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            StatusDot(outcome.severity)
            Text(outcome.message).font(.callout).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }
    }
}

// MARK: Clean up & optimize

struct CleanupCard: View {
    var open: (ToolsPage.ToolSheet) -> Void
    @State private var hib: (mode: Int?, imageBytes: UInt64?)?
    @State private var showAdvanced = false
    @State private var hibMessage: String?
    @ObservedObject private var journal = ChangeJournal.shared
    @ObservedObject private var activity = ActivityLog.shared

    var body: some View {
        SectionCard(L.s("diag.cleanup.title", "Clean up & optimize"), subtitle: L.s("diag.cleanup.subtitle", "Everything is previewed first; settings keep their original value for Undo")) {
            VStack(alignment: .leading, spacing: 10) {
                ToolRow(title: L.s("diag.clean.title", "Auto-Clean"), detail: lastRun(L.s("diag.clean.tool", "Auto-Clean"), L.s("diag.cleanup.auto.x", "Temporary files, caches and system junk.")),
                        button: L.s("diag.cleanup.open", "Open…")) { open(.autoClean) }
                ToolRow(title: L.s("diag.opt.title", "Optimize"), detail: L.s("diag.cleanup.opt.x", "Selectable settings, each with its original saved and Undo: animations, privacy and interface."),
                        button: L.s("diag.cleanup.open", "Open…")) { open(.optimize) }
                ToolRow(title: L.s("diag.clean.tempTitle", "Clear temporary files"), detail: L.s("diag.cleanup.temp.x", "Your temporary folder and caches: shows what is deleted first."),
                        button: L.s("diag.cleanup.open", "Open…")) { open(.temporary) }
                ToolRow(title: L.s("diag.clean.leftTitle", "Old system leftovers"), detail: L.s("diag.cleanup.left.x", "Local snapshots, old macOS installers and update leftovers. Usually small on macOS."),
                        button: L.s("diag.cleanup.open", "Open…")) { open(.leftovers) }
                Divider()
                sleepImageRow
            }
        }
        .task { hib = await Hibernate.read() }
    }

    private func lastRun(_ tool: String, _ text: String) -> String {
        guard let d = activity.last(tool: tool) else { return text }
        return text + " " + L.s("diag.cleanup.last", "Last run: {0}.", Format.date(d, time: true))
    }

    @ViewBuilder private var sleepImageRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L.s("diag.hib.row", "Sleep image")).font(.callout.weight(.semibold))
                    if let m = hib?.mode {
                        Text(Hibernate.describe(m)).font(.caption).foregroundStyle(.secondary)
                    } else if hib != nil {
                        Text(L.s("diag.hib.unknown", "The sleep mode could not be read.")).font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text(L.s("diag.hib.reading", "Reading the sleep setting…")).font(.caption).foregroundStyle(.secondary)
                    }
                    if let b = hib?.imageBytes { Text(L.s("diag.hib.size", "Sleep image file: {0}", Format.bytes(b))).font(.caption).foregroundStyle(.secondary) }
                    Text(L.s("diag.hib.note", "macOS manages the sleep image itself; deleting it gains little because it is created again at the next sleep."))
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                if journal.record(forKey: Hibernate.journalKey) != nil {
                    Button(L.s("diag.undo", "Undo")) { Task { await undoHib() } }
                }
            }
            if let m = hib?.mode {
                let laptop = MachineInfo.current.isLaptop
                if !laptop || showAdvanced {
                    HStack {
                        Text(L.s("diag.hib.change", "Change to:")).font(.caption)
                        ForEach([0, 3, 25].filter { $0 != m }, id: \.self) { v in
                            Button(Hibernate.shortName(v)) { Task { await change(v, current: m) } }.controlSize(.small)
                        }
                    }
                    if laptop {
                        Text(L.s("diag.hib.laptopWarn", "On a notebook, mode 0 risks losing unsaved work if the battery runs flat during sleep."))
                            .font(.caption).foregroundStyle(Color.orange)
                    }
                } else {
                    Button(L.s("diag.hib.advanced", "Advanced…")) { showAdvanced = true }.buttonStyle(.accentLink).font(.caption)
                }
            }
            if let hibMessage { Text(hibMessage).font(.caption) }
        }
    }

    @MainActor private func change(_ mode: Int, current: Int) async {
        let cmd = CommandRunner.shellCommand("/usr/bin/pmset", ["-a", "hibernatemode", String(mode)])
        guard Confirm.ask(title: L.s("diag.hib.confirm", "Change the sleep mode to '{0}'?", Hibernate.shortName(mode)),
                          message: Hibernate.describe(mode) + ". " + L.s("diag.hib.confirmX", "The current mode is saved and can be put back with Undo. Your password is needed."),
                          details: [cmd], confirmTitle: L.s("diag.hib.apply", "Change")) else { return }
        let r = await Hibernate.set(mode, current: current)
        hibMessage = r == nil ? L.s("diag.repair.cancelled", "Nothing was changed: the administrator prompt was cancelled.")
            : r == true ? L.s("diag.hib.done", "Sleep mode changed.") : L.s("diag.hib.failed", "macOS did not accept the change; nothing was changed.")
        hib = await Hibernate.read()
    }

    @MainActor private func undoHib() async {
        guard let rec = journal.record(forKey: Hibernate.journalKey) else { return }
        let ok = await ChangeJournal.shared.revert(rec.id)
        hibMessage = ok ? L.s("diag.hib.reverted", "The original sleep mode is back.") : L.s("diag.hib.failed", "macOS did not accept the change; nothing was changed.")
        hib = await Hibernate.read()
    }
}

extension Hibernate {
    static func shortName(_ mode: Int) -> String {
        switch mode {
        case 0: return L.s("diag.hib.short0", "Memory only (0)")
        case 3: return L.s("diag.hib.short3", "Safe sleep (3)")
        case 25: return L.s("diag.hib.short25", "Hibernate (25)")
        default: return String(mode)
        }
    }
}

// MARK: Shutdown timer

struct ShutdownTimerCard: View {
    @ObservedObject private var store = ShutdownTimerStore.shared
    @State private var action: PowerAction = .shutDown
    @State private var minutes = 60
    @State private var force = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        SectionCard(L.s("diag.timer.title", "Shutdown timer"), subtitle: L.s("diag.timer.subtitle", "Shut down, restart or sleep the Mac after a set time")) {
            VStack(alignment: .leading, spacing: 10) {
                if let p = store.plan {
                    let sev = ShutdownTimer.severity(remaining: store.remaining)
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text(Format.clock(TimeInterval(store.remaining))).font(.system(size: 30, weight: .semibold, design: .rounded).monospacedDigit())
                            .foregroundStyle(sev == .info ? Color.primary : Palette.current(scheme).color(for: sev))
                        VStack(alignment: .leading) {
                            Text(L.s("diag.timer.at", "{0} at {1}", p.action.label, Format.date(p.fireDate, time: true))).font(.callout)
                            if p.force { Text(L.s("diag.timer.forced", "Forced: apps close without saving")).font(.caption).foregroundStyle(.secondary) }
                        }
                        Spacer()
                        Button(L.s("diag.timer.cancel", "Cancel timer")) { ShutdownTimer.cancel() }.keyboardShortcut(.cancelAction)
                    }
                } else {
                    Text(L.s("diag.timer.inactive", "Timer inactive")).foregroundStyle(.secondary)
                    Picker(L.s("diag.timer.action", "Action"), selection: $action) {
                        ForEach(PowerAction.allCases, id: \.self) { Text($0.label).tag($0) }
                    }.pickerStyle(.segmented).frame(maxWidth: 360)
                    HStack {
                        ForEach(ShutdownTimer.presets, id: \.self) { m in
                            Button(Format.duration(TimeInterval(m * 60))) { minutes = m }.controlSize(.small)
                                .background(minutes == m ? RoundedRectangle(cornerRadius: 5).fill(Color.accentColor.opacity(0.2)) : nil)
                        }
                    }
                    HStack {
                        Stepper(L.s("diag.timer.minutes", "{0} minutes", minutes), value: $minutes, in: 1...1440)
                        if action != .sleep {
                            Toggle(L.s("diag.timer.force", "Force (close apps without saving)"), isOn: $force).toggleStyle(.checkbox)
                        }
                        Spacer()
                        Button(L.s("diag.timer.start", "Start timer")) { start() }.buttonStyle(.borderedProminent)
                    }
                    Text(L.s("diag.timer.note", "Graceful by default: apps with unsaved documents can still ask to save. The Mac is kept awake while the timer runs."))
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func start() {
        let fire = ShutdownTimer.fireDate(now: Date(), minutes: minutes)
        let useForce = force && action != .sleep
        let msg = useForce
            ? L.s("diag.timer.confirmForce", "At {0} the Mac will {1}. Open apps are closed without saving. Your password is needed to schedule it.", Format.date(fire, time: true), action.label.lowercased())
            : L.s("diag.timer.confirmX", "At {0} the Mac will {1}. Apps with unsaved documents may ask to save first. You get a warning one minute before and can cancel any time.", Format.date(fire, time: true), action.label.lowercased())
        guard Confirm.ask(title: L.s("diag.timer.confirm", "Start the timer?"), message: msg, confirmTitle: L.s("diag.timer.start", "Start timer")) else { return }
        store.start(action, after: TimeInterval(minutes * 60), force: useForce)
    }
}

// MARK: Shell quick actions

struct ShellCard: View {
    @ObservedObject private var store = ShellCommandStore.shared
    @State private var output: (title: String, command: String, result: CommandResult)?
    @State private var running: String?
    @State private var editing: ShellCommand?
    @ObservedObject private var journal = ChangeJournal.shared

    private let columns = [GridItem(.adaptive(minimum: 170), spacing: 8)]

    var body: some View {
        SectionCard(L.s("diag.sh.title", "Shell quick actions"), subtitle: L.s("diag.sh.subtitle", "One-click commands. The exact command is shown before it runs; commands run with your rights, not as administrator, unless marked.")) {
            VStack(alignment: .leading, spacing: 12) {
                Text(L.s("diag.sh.curated", "Built in")).font(.headline)
                LazyVGrid(columns: columns, alignment: .leading, spacing: 8) {
                    ForEach(ShellActions.catalogue) { a in
                        tile(title: a.title, admin: a.needsAdmin, changes: a.changesSystem, help: a.explanation, busy: running == a.id) { run(a) }
                    }
                }
                if let rec = journal.record(forKey: ShellActions.journalKey("hidden-files")) {
                    HStack {
                        Text(L.s("diag.sh.hiddenOn", "Hidden files are shown in Finder.")).font(.caption)
                        Button(L.s("diag.undo", "Undo")) { Task { _ = await ChangeJournal.shared.revert(rec.id) } }.controlSize(.small)
                    }
                }
                HStack {
                    Text(L.s("diag.sh.mine", "My commands")).font(.headline)
                    Spacer()
                    Button(L.s("diag.sh.new", "New command…")) { editing = ShellCommand(name: "", command: "") }
                }
                LazyVGrid(columns: columns, alignment: .leading, spacing: 8) {
                    ForEach(store.commands) { c in
                        tile(title: c.name, admin: c.asAdmin, changes: false, help: c.command, busy: running == c.id.uuidString) { run(c) }
                            .contextMenu {
                                Button(L.s("diag.sh.edit", "Edit…")) { editing = c }
                                Button(L.s("diag.sh.delete", "Delete"), role: .destructive) { store.delete(c.id) }
                            }
                    }
                }
                Text(L.s("diag.sh.hint", "Right-click one of your commands to edit or delete it.")).font(.caption).foregroundStyle(.secondary)
            }
        }
        .sheet(item: $editing) { c in ShellEditor(command: c) { editing = nil } }
        .sheet(isPresented: Binding(get: { output != nil }, set: { if !$0 { output = nil } })) {
            if let o = output { ShellOutputView(title: o.title, command: o.command, result: o.result) { output = nil } }
        }
    }

    private func tile(title: String, admin: Bool, changes: Bool, help: String, busy: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.callout.weight(.medium)).lineLimit(2).multilineTextAlignment(.leading)
                HStack(spacing: 4) {
                    if admin { Chip(text: L.s("diag.chip.admin", "Needs admin"), severity: .info) }
                    if changes { Chip(text: L.s("diag.sh.changes", "Changes a setting"), severity: .warning) }
                    if busy { ProgressView().controlSize(.mini) }
                }
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .topLeading)
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
        }
        .buttonStyle(.plain)
        .help(help)
        .disabled(running != nil)
    }

    private func run(_ a: ShellAction) {
        let cmd = CommandRunner.shellCommand(a.executable, a.arguments)
        if a.changesSystem || a.needsAdmin {
            guard Confirm.ask(title: a.title, message: a.explanation, details: [cmd], confirmTitle: L.s("diag.repair.run", "Run")) else { return }
        }
        running = a.id
        Task {
            let r = await ShellActions.execute(a)
            await MainActor.run {
                running = nil
                if r.cancelledByUser { return }
                ActivityLog.shared.add(tool: L.s("diag.sh.tool", "Shell action"), note: a.title, kind: r.ok ? .ok : .warn)
                output = (a.title, cmd, r)
            }
        }
    }

    private func run(_ c: ShellCommand) {
        guard Confirm.ask(title: L.s("diag.sh.confirm", "Run '{0}'?", c.name),
                          message: c.asAdmin ? L.s("diag.sh.confirmAdmin", "This command runs as administrator after you enter your password. Only run commands you understand.")
                                             : L.s("diag.sh.confirmUser", "This command runs with your rights through zsh. Only run commands you understand."),
                          details: [c.command], confirmTitle: L.s("diag.repair.run", "Run")) else { return }
        running = c.id.uuidString
        Task {
            let r = await ShellCommandStore.run(c)
            await MainActor.run {
                running = nil
                if r.cancelledByUser { return }
                ActivityLog.shared.add(tool: L.s("diag.sh.tool", "Shell action"), note: c.name, kind: r.ok ? .ok : .warn)
                output = (c.name, c.command, r)
            }
        }
    }
}

struct ShellEditor: View {
    @State var command: ShellCommand
    var close: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L.s("diag.sh.editTitle", "Command")).font(.title3.weight(.semibold))
            TextField(L.s("diag.sh.name", "Name"), text: $command.name)
            TextEditor(text: $command.command).font(.system(.body, design: .monospaced)).frame(height: 100)
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.secondary.opacity(0.3)))
            Toggle(L.s("diag.sh.asAdmin", "Run as administrator (asks for your password each time)"), isOn: $command.asAdmin).toggleStyle(.checkbox)
            HStack {
                Button(L.s("diag.sh.clear", "Clear")) { command.name = ""; command.command = "" }
                Spacer()
                Button(L.s("core.cancel", "Cancel"), action: close).keyboardShortcut(.cancelAction)
                Button(L.s("diag.sh.save", "Save")) { ShellCommandStore.shared.save(command); close() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(command.name.trimmingCharacters(in: .whitespaces).isEmpty || command.command.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20).frame(width: 520)
    }
}

struct ShellOutputView: View {
    var title: String
    var command: String
    var result: CommandResult
    var close: () -> Void
    var body: some View {
        let text = [result.stdout, result.stderr].filter { !$0.isEmpty }.joined(separator: "\n")
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.title3.weight(.semibold))
            Text(command).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
            HStack {
                StatusDot(result.ok ? .ok : .warning)
                Text(result.ok ? L.s("diag.sh.ok", "Finished") : result.timedOut ? L.s("diag.sh.timeout", "Stopped: it took longer than two minutes")
                     : L.s("diag.sh.exit", "Finished with exit code {0}", Int(result.exitCode))).font(.callout)
            }
            MonoBox(text: text.isEmpty ? L.s("diag.sh.noOutput", "(no output)") : text, maxHeight: 360)
            HStack {
                Button(L.s("diag.copy", "Copy")) { Pasteboard.copy(command + "\n\n" + text) }
                Spacer()
                Button(L.s("diag.close", "Close"), action: close).keyboardShortcut(.defaultAction)
            }
        }
        .padding(20).frame(width: 640)
    }
}
