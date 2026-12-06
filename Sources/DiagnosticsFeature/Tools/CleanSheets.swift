import SwiftUI
import CheckupCore

/// Auto-Clean / Clear temporary files / Old system leftovers: analyse first, show sizes, user picks, then clean.
struct CleanSheet: View {
    enum Mode { case autoClean, temporary, leftovers }
    var mode: Mode
    var close: () -> Void
    @State private var categories: [CleanCategory]?
    @State private var selected: Set<String> = []
    @State private var running = false
    @State private var summary: CleanSummary?
    @State private var snapshots: [SystemLeftovers.Snapshot] = []
    @State private var purgeable: UInt64?

    private var ids: Set<String>? {
        switch mode {
        case .autoClean: return nil
        case .temporary: return ["temp", "caches", "browsers", "quicklook", "logs"]
        case .leftovers: return ["installers", "updates", "iosBackups", "systemCaches", "simulators", "xcode"]
        }
    }

    private var title: String {
        switch mode {
        case .autoClean: return L.s("diag.clean.title", "Auto-Clean")
        case .temporary: return L.s("diag.clean.tempTitle", "Clear temporary files")
        case .leftovers: return L.s("diag.clean.leftTitle", "Old system leftovers")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.title2.weight(.semibold))
            Text(L.s("diag.clean.intro", "Only files older than 7 days in known cache and temporary folders are removed. Your documents are never touched. Nothing is deleted until you press Clean."))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let categories {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        if categories.isEmpty { Text(L.s("diag.clean.nothing", "Nothing to clean.")).foregroundStyle(.secondary) }
                        ForEach(categories) { c in row(c) }
                        if mode == .leftovers { leftoversInfo }
                    }
                }
                .frame(minHeight: 240)
                let total = categories.filter { selected.contains($0.id) }.reduce(UInt64(0)) { $0 + $1.bytes }
                if let summary {
                    Text(L.s("diag.clean.done", "Done: about {0} freed, {1} items removed, {2} skipped.", Format.bytes(summary.freedBytes), summary.removed, summary.skipped + summary.failed))
                        .font(.callout.weight(.medium))
                    if summary.cancelledAdmin { Text(L.s("diag.clean.adminCancelled", "System files were not removed: the administrator prompt was cancelled.")).font(.caption) }
                }
                HStack {
                    Text(L.s("diag.clean.selected", "Selected: {0}", Format.bytes(total))).font(.callout.monospacedDigit())
                    Spacer()
                    Button(L.s("diag.close", "Close"), action: close).keyboardShortcut(.cancelAction)
                    Button(running ? L.s("diag.clean.cleaning", "Cleaning…") : L.s("diag.clean.go", "Clean")) { Task { await clean() } }
                        .keyboardShortcut(.defaultAction).disabled(running || selected.isEmpty)
                }
            } else {
                HStack { ProgressView().controlSize(.small); Text(L.s("diag.clean.analysing", "Measuring folders…")).foregroundStyle(.secondary) }
                    .frame(maxWidth: .infinity, minHeight: 240)
                HStack { Spacer(); Button(L.s("diag.close", "Close"), action: close).keyboardShortcut(.cancelAction) }
            }
        }
        .padding(20)
        .frame(width: 600, height: 520)
        .task { await analyse() }
    }

    private func row(_ c: CleanCategory) -> some View {
        HStack(alignment: .top) {
            Toggle("", isOn: Binding(get: { selected.contains(c.id) }, set: { if $0 { selected.insert(c.id) } else { selected.remove(c.id) } }))
                .labelsHidden().toggleStyle(.checkbox).disabled(c.bytes == 0 && c.method != .tool)
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(c.title).fontWeight(.medium)
                    if c.risk == .review { Chip(text: L.s("diag.clean.review", "check first"), severity: .warning) }
                    if c.needsAdmin { Chip(text: L.s("diag.clean.admin", "needs password"), severity: .info) }
                }
                Text(c.explanation).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if !c.largest.isEmpty {
                    Text(c.largest.prefix(3).map { "\($0.name) \(Format.bytes($0.bytes))" }.joined(separator: " · ")).font(.caption2).foregroundStyle(.secondary)
                }
                if let n = c.note { Text(n).font(.caption2).foregroundStyle(.secondary) }
            }
            Spacer()
            Text(c.bytes > 0 ? Format.bytes(c.bytes) : "–").font(.callout.monospacedDigit())
        }
    }

    private var leftoversInfo: some View {
        VStack(alignment: .leading, spacing: 6) {
            Divider()
            Text(L.s("diag.left.snapshots", "Local Time Machine snapshots: {0}", snapshots.count)).fontWeight(.medium)
            Text(L.s("diag.left.snapshotsX", "macOS removes them on its own after about 24 hours or when space is needed. The space they hold shows as purgeable."))
                .font(.caption).foregroundStyle(.secondary)
            if let purgeable { Text(L.s("diag.left.purgeable", "Purgeable space now: {0}", Format.bytes(purgeable))).font(.caption) }
            if !snapshots.isEmpty {
                Button(L.s("diag.left.thin", "Remove local snapshots…")) { Task { await thinSnapshots() } }.controlSize(.small)
            }
        }
    }

    private func analyse() async {
        let all = await AutoClean.scan()
        let list = ids.map { set in all.filter { set.contains($0.id) } } ?? all
        categories = list
        selected = Set(list.filter { $0.selectedByDefault && ($0.bytes > 0 || $0.method == .tool) }.map(\.id))
        if mode == .leftovers {
            snapshots = await SystemLeftovers.snapshots()
            purgeable = SystemLeftovers.purgeableBytes()
        }
    }

    @MainActor private func clean() async {
        guard let categories else { return }
        let chosen = categories.filter { selected.contains($0.id) }
        let total = chosen.reduce(UInt64(0)) { $0 + $1.bytes }
        guard Confirm.ask(title: L.s("diag.clean.confirm", "Clean {0}?", Format.bytes(total)),
                          message: L.s("diag.clean.confirmX", "These items are removed. Caches are rebuilt by apps when needed; items moved to the Trash can still be restored."),
                          details: chosen.map { "\($0.title) – \(Format.bytes($0.bytes))" },
                          confirmTitle: L.s("diag.clean.go", "Clean"), destructive: true) else { return }
        running = true
        summary = await AutoClean.clean(chosen)
        running = false
        await analyse()
    }

    @MainActor private func thinSnapshots() async {
        let cmd = CommandRunner.shellCommand("/usr/bin/tmutil", ["thinlocalsnapshots", "/", "999999999999", "4"])
        guard Confirm.ask(title: L.s("diag.left.thin", "Remove local snapshots…"),
                          message: L.s("diag.left.thinX", "Local snapshots let Time Machine restore recent versions while the backup disk is away. Removing them frees their space now."),
                          details: [cmd], confirmTitle: L.s("diag.left.thinGo", "Remove"), destructive: true) else { return }
        let r = await CommandRunner.run("/usr/bin/tmutil", ["thinlocalsnapshots", "/", "999999999999", "4"], timeout: 300)
        ActivityLog.shared.add(tool: L.s("diag.left.thin", "Remove local snapshots…"), note: r.ok ? L.s("diag.done", "Done") : r.stderr, kind: r.ok ? .ok : .warn)
        snapshots = await SystemLeftovers.snapshots()
        purgeable = SystemLeftovers.purgeableBytes()
    }
}

/// Optimize: tweak list with current state; apply selected (originals saved first), revert all.
struct OptimizeSheet: View {
    var close: () -> Void
    /// Built off the main thread in `.task` (the list reads the High Power capability through pmset once).
    @State private var tweaks: [Tweak] = []
    @State private var applied: [String: Bool] = [:]
    @State private var selected: Set<String> = []
    @State private var busy = false
    @State private var message: String?
    @ObservedObject private var journal = ChangeJournal.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L.s("diag.opt.title", "Optimize")).font(.title2.weight(.semibold))
            Text(L.s("diag.opt.intro", "Each change saves the original value first and can be undone here or in History. Changes that need your password are applied together with one prompt."))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if tweaks.isEmpty { ProgressView().controlSize(.small).frame(maxWidth: .infinity) }
                    ForEach(TweakGroup.allCases, id: \.self) { g in
                        let list = tweaks.filter { $0.group == g }
                        if !list.isEmpty {
                            Text(g.title).font(.headline)
                            ForEach(list) { t in row(t) }
                        }
                    }
                }
            }
            DisclosureGroup(L.s("diag.opt.na", "Not applicable on macOS")) {
                Text(L.s("diag.opt.naX", "WAP Push, Xbox services and SysMain are Windows services with no macOS counterpart, so there is nothing to turn off. macOS manages its memory cache on its own."))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .font(.callout)
            if let message { Text(message).font(.callout) }
            HStack {
                Button(L.s("diag.opt.revertAll", "Undo all")) { Task { await revertAll() } }
                    .disabled(busy || !tweaks.contains { journal.record(forKey: OptimizeTweaks.journalKey($0.id)) != nil })
                Spacer()
                Button(L.s("diag.close", "Close"), action: close).keyboardShortcut(.cancelAction)
                Button(L.s("diag.opt.apply", "Apply selected")) { Task { await apply() } }.keyboardShortcut(.defaultAction).disabled(busy || selected.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 640, height: 600)
        .task {
            if tweaks.isEmpty { tweaks = await Task.detached(priority: .userInitiated) { OptimizeTweaks.all }.value }
            await refresh()
        }
    }

    private func row(_ t: Tweak) -> some View {
        let isOn = applied[t.id] ?? false
        return HStack(alignment: .top) {
            Toggle("", isOn: Binding(get: { selected.contains(t.id) }, set: { if $0 { selected.insert(t.id) } else { selected.remove(t.id) } }))
                .labelsHidden().toggleStyle(.checkbox).disabled(isOn || !t.available)
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(t.title).fontWeight(.medium)
                    if isOn { Chip(text: L.s("diag.opt.on", "applied"), severity: .ok) }
                    if t.needsAdmin { Chip(text: L.s("diag.clean.admin", "needs password"), severity: .info) }
                    if t.risk >= .warning { Chip(text: L.s("diag.clean.review", "check first"), severity: .warning) }
                }
                Text(t.explanation).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if journal.record(forKey: OptimizeTweaks.journalKey(t.id)) != nil {
                Button(L.s("diag.undo", "Undo")) { Task { await revert(t) } }.controlSize(.small).disabled(busy)
            }
        }
        .opacity(t.available ? 1 : 0.55)
    }

    private func refresh() async {
        var m: [String: Bool] = [:]
        for t in tweaks where t.available { m[t.id] = await t.isApplied() }
        applied = m
    }

    @MainActor private func apply() async {
        let chosen = tweaks.filter { selected.contains($0.id) }
        guard Confirm.ask(title: L.s("diag.opt.confirm", "Apply {0} changes?", chosen.count),
                          message: L.s("diag.opt.confirmX", "The original values are saved first, so every change can be undone."),
                          details: chosen.flatMap { t in t.changes.isEmpty ? [t.title] : t.changes }, confirmTitle: L.s("diag.opt.apply", "Apply selected")) else { return }
        busy = true
        let out = await Optimizer.apply(chosen)
        let agents = Set(chosen.filter { out.applied.contains($0.id) }.compactMap { $0.restartAgent }).sorted()
        if !agents.isEmpty, Confirm.ask(title: L.s("diag.opt.restartAgents", "Restart {0} now?", agents.joined(separator: ", ")),
                                        message: L.s("diag.opt.restartAgentsX", "Some changes show only after these parts of macOS restart. Open Finder windows close; nothing is lost."),
                                        confirmTitle: L.s("diag.opt.restart", "Restart")) {
            for id in agents { _ = await CommandRunner.run("/usr/bin/killall", [id], timeout: 10) }
        }
        message = out.cancelled ? L.s("diag.opt.cancelled", "Changes that need your password were not applied: the prompt was cancelled.")
                                : L.s("diag.opt.appliedNote", "{0} applied, {1} failed", out.applied.count, out.failed.count)
        selected = []
        busy = false
        await refresh()
    }

    @MainActor private func revert(_ t: Tweak) async {
        guard let rec = journal.record(forKey: OptimizeTweaks.journalKey(t.id)) else { return }
        busy = true
        let ok = await ChangeJournal.shared.revert(rec.id)
        if let a = t.restartAgent { _ = await CommandRunner.run("/usr/bin/killall", [a], timeout: 10) }
        message = ok ? L.s("diag.undone", "Undone: {0}", t.title) : L.s("diag.undoFailed", "Could not undo: {0}", t.title)
        busy = false
        await refresh()
    }

    @MainActor private func revertAll() async {
        guard Confirm.ask(title: L.s("diag.opt.revertAll", "Undo all"), message: L.s("diag.opt.revertAllX", "Every saved original value is put back."),
                          confirmTitle: L.s("diag.opt.revertAll", "Undo all")) else { return }
        busy = true
        let n = await Optimizer.revertAll(tweaks)
        for a in Set(tweaks.compactMap { $0.restartAgent }) { _ = await CommandRunner.run("/usr/bin/killall", [a], timeout: 10) }
        message = L.s("diag.opt.reverted", "{0} changes undone", n)
        busy = false
        await refresh()
    }
}
