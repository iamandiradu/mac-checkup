import SwiftUI
import AppKit
import CheckupCore

/// Unified table row for the three tabs.
struct ProcDisplay: Identifiable, Equatable {
    var id: String
    var pid: Int32
    var name: String
    var path: String
    var iconPath: String?
    var count: Int
    var cpu: Double
    var memory: Double
    var disk: Double
    var energy: Double
    var cpuKnown: Bool
    var limited: Bool
    var isNew: Bool
    var unsigned: Bool
    var system: Bool
    var paused: Bool
    var depth: Int = 0
}

/// Entry view of the "processes" page.
public struct ProcessesPage: View {
    @ObservedObject private var store = ProcessStore.shared
    @ObservedObject private var hub = SensorHub.shared
    @ObservedObject private var router = AppRouter.shared
    @State private var tab: ProcessTab = .apps
    @State private var search = ""
    @State private var selection: String?
    @State private var tree = false
    @State private var sortOrder: [KeyPathComparator<ProcDisplay>] = [KeyPathComparator(\ProcDisplay.cpu, order: .reverse)]
    @State private var message: ChangeOutcome?

    public init() {}

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            PageHeader(L.s("core.page.processes", "Processes"), subtitle: L.s("soft.proc.subtitle", "Live: what is using the Mac right now")) {
                HStack(spacing: 6) {
                    ForEach([1.0, 2.0, 5.0], id: \.self) { v in
                        SoftChip(title: L.s("soft.proc.every", "{0} s", Int(v)), selected: store.interval == v) { store.setInterval(v) }
                    }
                    Button(L.s("soft.bg.activityMonitor", "Activity Monitor")) { SoftOpen.activityMonitor() }
                }
            }
            cards
            OutcomeBanner(outcome: message)
            HStack {
                Picker("", selection: $tab) { ForEach(ProcessTab.allCases, id: \.self) { Text($0.title).tag($0) } }
                    .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 320)
                if tab == .all { Toggle(L.s("soft.proc.tree", "Tree"), isOn: $tree).toggleStyle(.checkbox) }
                Text(L.s("soft.proc.count", "{0} processes", store.processes.count)).font(.caption).foregroundStyle(.secondary)
                Spacer()
                SoftSearchField(prompt: L.s("soft.proc.search", "Search name, developer or PID"), text: $search)
            }
            if store.processes.isEmpty {
                StateView(.loading(L.s("soft.proc.loading", "Reading processes…")))
            } else {
                table
                selectedStrip
            }
            Text(L.s("soft.proc.footer", "Right-click for actions · double-click to analyze · GPU use per process is not reported by macOS, so Energy is shown instead."))
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(20)
        .onAppear { store.start(); consume() }
        .onDisappear { store.stop() }
        .onChange(of: router.targetToken) { _, _ in consume() }
        .onChange(of: router.refreshToken) { _, _ in store.sampleNow() }
    }

    private func consume() {
        guard let t = router.consumeTarget(for: .processes), let pid = Int32(t) else { return }
        tab = .all
        search = ""
        selection = "p\(pid)"
    }

    // MARK: Cards

    private var cards: some View {
        let s = hub.latest
        let topCPU = store.processes.max { ($0.cpu ?? 0) < ($1.cpu ?? 0) }
        let topMem = store.processes.max { ($0.footprint ?? 0) < ($1.footprint ?? 0) }
        let topDisk = store.processes.max { (($0.diskReadBps ?? 0) + ($0.diskWriteBps ?? 0)) < (($1.diskReadBps ?? 0) + ($1.diskWriteBps ?? 0)) }
        return HStack(spacing: 10) {
            card(L.s("soft.proc.card.cpu", "CPU"), s.map { Format.percent($0.cpuLoad) } ?? "", hub.history(.cpuLoad, last: 60), 0...100,
                 top: topCPU.map { "\(store.displayName($0)) · \(Format.percent($0.cpu ?? 0))" })
            card(L.s("soft.proc.card.mem", "Memory"), s.map { "\(Format.percent($0.memory.usedPercent)) · \(pressureText($0.memory.pressure))" } ?? "",
                 hub.history(.memoryUsedPercent, last: 60), 0...100, top: topMem.map { "\(store.displayName($0)) · \(Format.bytes($0.footprint ?? 0))" })
            card(L.s("soft.proc.card.disk", "Disk"), s.map { Format.rate($0.diskReadBps + $0.diskWriteBps) } ?? "",
                 zip(hub.history(.diskReadBps, last: 60), hub.history(.diskWriteBps, last: 60)).map { a, b in (a ?? 0) + (b ?? 0) }, nil,
                 top: topDisk.flatMap { r in ((r.diskReadBps ?? 0) + (r.diskWriteBps ?? 0)) > 0 ? "\(store.displayName(r)) · \(Format.rate((r.diskReadBps ?? 0) + (r.diskWriteBps ?? 0)))" : nil })
            VStack(alignment: .leading, spacing: 4) {
                Text(L.s("soft.proc.card.net", "Network")).font(.caption).foregroundStyle(.secondary)
                Text(s.map { Format.rate($0.netDownBps + $0.netUpBps) } ?? "").font(.title3.monospacedDigit())
                Sparkline(values: zip(hub.history(.netDownBps, last: 60), hub.history(.netUpBps, last: 60)).map { a, b in (a ?? 0) + (b ?? 0) }).frame(height: 28)
                Button(L.s("soft.proc.netApps", "Per app: Network > Apps")) { AppRouter.shared.navigate(to: .network, target: "apps") }
                    .buttonStyle(.accentLink).font(.caption)
            }
            .padding(10).frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.secondary.opacity(0.07)))
        }
    }

    private func pressureText(_ p: MemoryPressure) -> String {
        switch p {
        case .normal: return L.s("soft.proc.pressure.ok", "pressure normal")
        case .warning: return L.s("soft.proc.pressure.warn", "pressure high")
        case .critical: return L.s("soft.proc.pressure.crit", "pressure critical")
        }
    }

    private func card(_ title: String, _ value: String, _ hist: [Double?], _ range: ClosedRange<Double>?, top: String?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title3.monospacedDigit())
            Sparkline(values: hist, range: range).frame(height: 28)
            Text(top.map { L.s("soft.proc.biggest", "Most: {0}", $0) } ?? " ").font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.secondary.opacity(0.07)))
    }

    // MARK: Rows

    private func display(_ r: ProcRow, depth: Int = 0) -> ProcDisplay {
        ProcDisplay(id: "p\(r.pid)", pid: r.pid, name: store.displayName(r), path: r.path, iconPath: r.bundlePath, count: 1,
                    cpu: r.cpu ?? 0, memory: Double(r.footprint ?? 0), disk: (r.diskReadBps ?? 0) + (r.diskWriteBps ?? 0),
                    energy: r.energyWatts ?? 0, cpuKnown: r.cpu != nil, limited: r.limited, isNew: r.isNew,
                    unsigned: r.isUnsignedFlag, system: r.isSystem, paused: store.suspended.contains(r.pid), depth: depth)
    }

    private var rows: [ProcDisplay] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        func matches(_ name: String, _ path: String, _ pid: Int32) -> Bool {
            q.isEmpty || name.lowercased().contains(q) || path.lowercased().contains(q) || String(pid) == q
        }
        switch tab {
        case .apps:
            let byPID = Dictionary(store.processes.map { ($0.pid, $0) }, uniquingKeysWith: { a, _ in a })
            let list = store.groups.filter { matches($0.name, $0.bundlePath ?? "", $0.mainPID) }.map { g in
                ProcDisplay(id: g.id, pid: g.mainPID, name: g.name, path: byPID[g.mainPID]?.path ?? "", iconPath: g.bundlePath,
                            count: g.pids.count, cpu: g.cpu, memory: Double(g.footprint), disk: g.diskBps, energy: g.energyWatts,
                            cpuKnown: true, limited: false, isNew: g.pids.contains { byPID[$0]?.isNew ?? false },
                            unsigned: byPID[g.mainPID]?.isUnsignedFlag ?? false, system: false,
                            paused: g.pids.contains { store.suspended.contains($0) })
            }
            return list.sorted(using: sortOrder)
        case .background:
            let inApps = store.appPIDSet
            return store.processes.filter { !inApps.contains($0.pid) && matches($0.name, $0.path, $0.pid) }.map { display($0) }.sorted(using: sortOrder)
        case .all:
            let list = store.processes.filter { matches($0.name, $0.path, $0.pid) }
            if tree && q.isEmpty { return ProcessGrouping.flattenTree(list).map { display($0.row, depth: $0.depth) } }
            return list.map { display($0) }.sorted(using: sortOrder)
        }
    }

    private var table: some View {
        Table(rows, selection: $selection, sortOrder: $sortOrder) {
            TableColumn(L.s("soft.proc.col.process", "Process"), value: \.name) { r in
                HStack(spacing: 5) {
                    if r.depth > 0 { Spacer().frame(width: CGFloat(r.depth) * 12) }
                    if let icon = r.iconPath { Image(nsImage: IconCache.icon(icon)).resizable().frame(width: 16, height: 16) }
                    else { Image(systemName: r.system ? "gearshape" : "terminal").frame(width: 16).foregroundStyle(.secondary) }
                    Text(r.name).lineLimit(1)
                    if r.count > 1 { Text(L.s("soft.proc.nProc", "· {0} processes", r.count)).font(.caption).foregroundStyle(.secondary) }
                    if r.isNew { StatusPill(L.s("soft.proc.new", "NEW"), severity: .info).help(L.s("soft.proc.newHelp", "First time seen on this Mac")) }
                    if r.unsigned { Image(systemName: "exclamationmark.shield").foregroundStyle(.orange).help(L.s("soft.proc.unsigned", "Not signed by a known developer")) }
                    if r.paused { Image(systemName: "pause.circle").foregroundStyle(.orange).help(L.s("soft.proc.paused", "Paused from Mac Checkup")) }
                }
            }
            TableColumn(L.s("soft.proc.col.pid", "PID")) { r in Text(String(r.pid)).monospacedDigit().foregroundStyle(.secondary) }
                .width(min: 50, ideal: 60)
            TableColumn(L.s("soft.proc.col.cpu", "CPU %"), value: \.cpu) { r in
                Text(r.cpuKnown ? Format.number(r.cpu, decimals: 1) : "").monospacedDigit()
            }
            .width(min: 55, ideal: 65)
            TableColumn(L.s("soft.proc.col.mem", "Memory"), value: \.memory) { r in
                Text(r.memory > 0 ? Format.bytes(r.memory) : "").monospacedDigit()
            }
            .width(min: 70, ideal: 85)
            TableColumn(L.s("soft.proc.col.disk", "Disk"), value: \.disk) { r in
                Text(r.limited ? "" : (r.disk > 0 ? Format.rate(r.disk) : "0")).monospacedDigit().foregroundStyle(.secondary)
                    .help(r.limited ? L.s("soft.proc.needsAdmin", "Needs administrator: macOS does not share this for system processes.") : "")
            }
            .width(min: 60, ideal: 80)
            TableColumn(L.s("soft.proc.col.energy", "Energy"), value: \.energy) { r in
                Text(r.limited ? "" : Format.watts(r.energy)).monospacedDigit().foregroundStyle(.secondary)
            }
            .width(min: 55, ideal: 70)
        }
        .contextMenu(forSelectionType: String.self) { ids in
            if let id = ids.first, let r = rows.first(where: { $0.id == id }) { menu(r) }
        } primaryAction: { ids in
            if let id = ids.first, let r = rows.first(where: { $0.id == id }) { AppRouter.shared.openWindow(id: "process-analyzer", value: String(r.pid)) }
        }
    }

    @ViewBuilder
    private func menu(_ r: ProcDisplay) -> some View {
        Button(L.s("soft.proc.analyze", "Analyze")) { AppRouter.shared.openWindow(id: "process-analyzer", value: String(r.pid)) }
        Button(L.s("soft.proc.pin", "Pin as widget")) { PinnedRegistry.shared.pin(r.pid) }
        Divider()
        Button(L.s("soft.proc.quit", "Quit")) { message = ProcessUI.quit(pid: r.pid, name: r.name) }
        Button(L.s("soft.proc.forceQuit", "Force quit…")) { Task { message = await ProcessUI.forceQuit(pid: r.pid, name: r.name) } }
        if r.paused {
            Button(L.s("soft.proc.resume", "Resume")) { message = ProcessUI.resume(pid: r.pid) }
        } else {
            Button(L.s("soft.proc.pause", "Pause…")) { message = ProcessUI.pause(pid: r.pid, name: r.name) }
        }
        Divider()
        if !r.path.isEmpty { Button(L.s("soft.apps.reveal", "Reveal in Finder")) { SoftOpen.reveal(r.iconPath ?? r.path) } }
        Button(L.s("soft.proc.parent", "Select parent process")) { selectParent(r.pid) }
    }

    private func selectParent(_ pid: Int32) {
        guard let row = store.row(pid) else { return }
        if store.row(row.ppid) != nil {
            tab = .all; search = ""; selection = "p\(row.ppid)"
        } else {
            message = .refused(L.s("soft.proc.parentEnded", "Parent process PID {0} has ended.", row.ppid))
        }
    }

    @ViewBuilder
    private var selectedStrip: some View {
        if let sel = selection, let r = rows.first(where: { $0.id == sel }) {
            HStack(spacing: 12) {
                Text(r.name).font(.callout.weight(.medium))
                Sparkline(values: store.cpuHistory(r.pid), range: 0...max(100, (store.cpuHistory(r.pid).compactMap { $0 }.max() ?? 0)))
                    .frame(width: 220, height: 26)
                Text(L.s("soft.proc.cpuNow", "CPU {0}", Format.percent(r.cpu))).font(.caption.monospacedDigit())
                if let parent = store.row(r.pid)?.ppid {
                    Text(store.row(parent).map { L.s("soft.proc.parentIs", "Parent: {0} (PID {1})", $0.name, parent) } ?? L.s("soft.proc.parentGone", "Parent: PID {0} (ended)", parent))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button(L.s("soft.proc.analyze", "Analyze")) { AppRouter.shared.openWindow(id: "process-analyzer", value: String(r.pid)) }
            }
        }
    }
}

/// Confirmations + actions shared by the page, the analyzer and the widget.
@MainActor
enum ProcessUI {
    static func quit(pid: Int32, name: String) -> ChangeOutcome {
        if ProcessActions.isProtected(pid: pid, name: name, path: ProcInfo.path(pid) ?? "") {
            return .refused(L.s("soft.proc.protected", "{0} is needed by macOS and is not stopped from here.", name))
        }
        if ProcessActions.quit(pid: pid) {
            ActivityLog.shared.add(tool: L.s("soft.proc.tool", "Processes"), note: L.s("soft.proc.quitNote", "Asked {0} to quit", name))
            return .done
        }
        return .failed(ProcessActions.errorText())
    }

    static func forceQuit(pid: Int32, name: String) async -> ChangeOutcome {
        if ProcessActions.isProtected(pid: pid, name: name, path: ProcInfo.path(pid) ?? "") {
            return .refused(L.s("soft.proc.protected", "{0} is needed by macOS and is not stopped from here.", name))
        }
        guard Confirm.ask(title: L.s("soft.proc.forceQ", "Force quit {0}?", name),
                          message: L.s("soft.proc.forceM", "Unsaved work in it is lost. This cannot be undone."),
                          details: ["kill -9 \(pid)"], confirmTitle: L.s("soft.proc.forceQuitBtn", "Force quit"), destructive: true) else { return .cancelled }
        let owner = ProcInfo.bsdInfo(pid)?.pbi_uid
        let outcome: ChangeOutcome
        if let owner, owner != getuid() {
            outcome = await ProcessActions.adminKill(pid: pid, force: true)
        } else {
            outcome = ProcessActions.forceQuit(pid: pid) ? .done : .failed(ProcessActions.errorText())
        }
        if outcome == .done { ActivityLog.shared.add(tool: L.s("soft.proc.tool", "Processes"), note: L.s("soft.proc.forcedNote", "Force quit {0}", name), kind: .warn) }
        return outcome
    }

    static func pause(pid: Int32, name: String) -> ChangeOutcome {
        if ProcessActions.isProtected(pid: pid, name: name, path: ProcInfo.path(pid) ?? "") {
            return .refused(L.s("soft.proc.pauseProtected", "{0} is needed by macOS and cannot be paused.", name))
        }
        guard Confirm.ask(title: L.s("soft.proc.pauseQ", "Pause {0}?", name),
                          message: L.s("soft.proc.pauseM", "It stops using the processor until you resume it. A paused app shows as \"Not Responding\". Mac Checkup resumes it when it quits."),
                          details: ["kill -STOP \(pid)"], confirmTitle: L.s("soft.proc.pauseBtn", "Pause")) else { return .cancelled }
        if ProcessActions.suspend(pid: pid) {
            ActivityLog.shared.add(tool: L.s("soft.proc.tool", "Processes"), note: L.s("soft.proc.pausedNote", "Paused {0}", name), kind: .info)
            ProcessStore.shared.sampleNow()
            return .done
        }
        return .failed(ProcessActions.errorText())
    }

    static func resume(pid: Int32) -> ChangeOutcome {
        let ok = ProcessActions.resume(pid: pid)
        ProcessStore.shared.sampleNow()
        return ok ? .done : .failed(ProcessActions.errorText())
    }
}
