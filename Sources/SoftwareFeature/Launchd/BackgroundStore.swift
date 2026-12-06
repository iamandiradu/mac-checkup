import Foundation
import AppKit
import CheckupCore

enum ServiceView: String, CaseIterable, Sendable {
    case key, nonApple, all
    var title: String {
        switch self {
        case .key: return L.s("soft.bg.view.key", "Key services")
        case .nonApple: return L.s("soft.bg.view.nonApple", "Non-Apple")
        case .all: return L.s("soft.bg.view.all", "All")
        }
    }
}

enum IncidentsState: Equatable {
    case idle, loading, loaded([ServiceIncident]), noPermission, failed(String)
}

@MainActor
final class BackgroundStore: ObservableObject {
    static let shared = BackgroundStore()

    @Published private(set) var state: LoadState<[LaunchItem]> = .loading
    @Published private(set) var items: [LaunchItem] = []
    @Published private(set) var incidents: IncidentsState = .idle
    @Published private(set) var crashCounts: [String: (count: Int, last: Date)] = [:]
    @Published var view: ServiceView = .nonApple
    @Published var showSystem = false
    @Published var search = ""
    @Published var selectedID: String?
    @Published var busy = false
    @Published var lastOutcome: ChangeOutcome?

    // Quick switches / updates
    @Published private(set) var spotlightOn: Bool?
    @Published private(set) var analytics: (apple: Bool?, developers: Bool?) = (nil, nil)
    @Published private(set) var updateState: UpdateSettingsState?
    @Published var includeSecurity = false
    private var loadedAt: Date?

    func loadIfNeeded() {
        if loadedAt == nil || Date().timeIntervalSince(loadedAt!) > 60 { load() }
    }

    func load() {
        if items.isEmpty { state = .loading }
        Task {
            let list = await LaunchdCollector.collect(includeSystem: true)
            self.items = list
            self.loadedAt = Date()
            self.state = list.isEmpty ? .empty(L.s("soft.bg.empty", "No background services found.")) : .loaded(list)
            self.loadIncidents()
            self.loadSwitches()
        }
    }

    func loadIncidents(force: Bool = false) {
        if case .loading = incidents { return }
        if !force, case .loaded = incidents { return }
        let names = Set(items.compactMap { $0.executable.map { ($0 as NSString).lastPathComponent } })
        incidents = .loading
        Task {
            let crashes = await Task.detached { ServiceIncidents.crashReports(programNames: names) }.value
            self.crashCounts = crashes
            guard CommandRunner.isAdminUser else { self.incidents = .noPermission; return }
            let r = await CommandRunner.run("/usr/bin/log", ["show", "--last", "7d", "--style", "ndjson", "--predicate", ServiceIncidents.logPredicate], timeout: 240)
            if r.timedOut && r.stdout.isEmpty { self.incidents = .failed(L.s("soft.bg.logTimeout", "Reading the system log took too long.")); return }
            if !r.ok && r.stdout.isEmpty { self.incidents = .failed(ServiceController.errorText(r)); return }
            self.incidents = .loaded(ServiceIncidents.parse(r.stdout))
        }
    }

    func loadSwitches() {
        Task {
            async let s = SpotlightSwitch.read()
            async let u = UpdateControl.read()
            let (sp, up) = await (s, u)
            self.spotlightOn = sp
            self.updateState = up
            self.analytics = AnalyticsState.read()
        }
    }

    // MARK: Lists

    func visible() -> [LaunchItem] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        var list = items.filter { item in
            switch view {
            case .key: return ServiceKnowledge.lookup(item.label)?.isKey == true
            case .nonApple: return !item.isApple && !item.domain.isSystem
            case .all: return showSystem || !item.domain.isSystem
            }
        }
        if !q.isEmpty {
            list = list.filter { $0.label.lowercased().contains(q) || ServiceKnowledge.friendlyName(for: $0).lowercased().contains(q) || ($0.vendor ?? "").lowercased().contains(q) }
        }
        // Problems first, then running, then name.
        let fm = FileManager.default
        return list.sorted { a, b in
            let pa = ServiceProblems.evaluate(a, fileExists: fm.fileExists(atPath:)).count
            let pb = ServiceProblems.evaluate(b, fileExists: fm.fileExists(atPath:)).count
            if (pa > 0) != (pb > 0) { return pa > 0 }
            if a.isRunning != b.isRunning { return a.isRunning }
            return ServiceKnowledge.friendlyName(for: a).localizedCaseInsensitiveCompare(ServiceKnowledge.friendlyName(for: b)) == .orderedAscending
        }
    }

    var selected: LaunchItem? { items.first { $0.id == selectedID } }

    var problems: [Problem] {
        let fm = FileManager.default
        return items.filter { !$0.domain.isSystem }.flatMap { ServiceProblems.evaluate($0, fileExists: fm.fileExists(atPath:)) }
    }

    func select(label: String) {
        guard let item = items.first(where: { $0.label == label }) else { return }
        if item.domain.isSystem { view = .all; showSystem = true }
        else if item.isApple && view == .nonApple { view = .all }
        selectedID = item.id
    }

    // MARK: Actions

    func setEnabled(_ item: LaunchItem, _ enabled: Bool) async {
        busy = true; defer { busy = false }
        lastOutcome = await ServiceController().setEnabled(item, enabled: enabled)
        await refresh(item)
    }

    func start(_ item: LaunchItem) async {
        busy = true; defer { busy = false }
        lastOutcome = await ServiceController().start(item)
        try? await Task.sleep(nanoseconds: 500_000_000)
        await refresh(item)
    }

    func stop(_ item: LaunchItem) async {
        busy = true; defer { busy = false }
        lastOutcome = await ServiceController().stop(item)
        try? await Task.sleep(nanoseconds: 800_000_000)
        await refresh(item)
    }

    func remove(_ item: LaunchItem) async {
        busy = true; defer { busy = false }
        lastOutcome = await ServiceController().remove(item)
        if lastOutcome == .done { items.removeAll { $0.id == item.id }; selectedID = nil; state = .loaded(items) }
    }

    func undo(_ record: ChangeRecord) async {
        busy = true; defer { busy = false }
        let ok = await ChangeJournal.shared.revert(record.id)
        lastOutcome = ok ? .done : .failed(L.s("soft.bg.undoFailed", "The change could not be undone."))
        load()
    }

    /// Re-reads one job's runtime state.
    func refresh(_ item: LaunchItem) async {
        let uid = getuid()
        let target = "\(item.domain.launchctlDomain(uid: uid))/\(item.label)"
        async let p = CommandRunner.run("/bin/launchctl", ["print", target], timeout: 10)
        async let d = CommandRunner.run("/bin/launchctl", ["print-disabled", item.domain.launchctlDomain(uid: uid)], timeout: 10)
        let (pr, dr) = await (p, d)
        guard let i = items.firstIndex(where: { $0.id == item.id }) else { return }
        if pr.ok {
            let rt = LaunchctlParser.printService(pr.stdout)
            items[i].loaded = true
            items[i].pid = rt.pid
            items[i].runs = rt.runs
            if let c = rt.lastExitCode { items[i].lastExitStatus = c }
        } else {
            items[i].loaded = false
            items[i].pid = nil
        }
        if let dis = LaunchctlParser.printDisabled(dr.stdout)[item.label] { items[i].disabled = dis }
        state = .loaded(items)
    }

    /// Loads `runs` / last exit code of the selected job.
    func loadRuntime(_ item: LaunchItem) {
        Task { await refresh(item) }
    }

    // MARK: Switches

    func setSpotlight(_ on: Bool) async {
        guard let cur = spotlightOn else { return }
        busy = true; defer { busy = false }
        lastOutcome = await SpotlightSwitch.set(on, current: cur)
        spotlightOn = await SpotlightSwitch.read()
    }

    func setAutomaticUpdates(_ on: Bool) async {
        guard let cur = updateState else { return }
        busy = true; defer { busy = false }
        lastOutcome = on ? await UpdateControl.turnOn() : await UpdateControl.turnOff(current: cur, includeSecurity: includeSecurity)
        updateState = await UpdateControl.read()
    }
}
