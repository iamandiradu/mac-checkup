import Foundation
import AppKit
import CheckupCore

enum AppFilter: String, CaseIterable, Sendable {
    case all, large, recent, unwanted, unused, updates, intel, system

    var title: String {
        switch self {
        case .all: return L.s("soft.apps.f.all", "All")
        case .large: return L.s("soft.apps.f.large", "Large (1 GB+)")
        case .recent: return L.s("soft.apps.f.recent", "Recent (30 days)")
        case .unwanted: return L.s("soft.apps.f.unwanted", "Possibly unwanted")
        case .unused: return L.s("soft.apps.f.unused", "Unused (90+ days)")
        case .updates: return L.s("soft.apps.f.updates", "Updates")
        case .intel: return L.s("soft.apps.f.intel", "Intel-only")
        case .system: return L.s("soft.apps.f.system", "Part of macOS")
        }
    }
}

/// Facts about the selected app that need slow reads (signature validation, data folders, running processes).
struct AppDetail: Equatable {
    var appID: String
    var signature: SignatureKind?
    var gatekeeper: String?
    var dataBytes: UInt64?
    var dataUnreadable = false
    var runningPIDs: [Int32] = []
    var loginItems: [String] = []
    var receipts: [String] = []
}

enum UpdatesState: Equatable { case idle, checking, done(Date), unavailable }

@MainActor
final class AppsStore: ObservableObject {
    static let shared = AppsStore()

    @Published private(set) var state: LoadState<[InstalledApp]> = .loading
    @Published private(set) var apps: [InstalledApp] = []
    @Published private(set) var updates: [String: AppUpdate] = [:]
    @Published private(set) var updatesState: UpdatesState = .idle
    @Published private(set) var sizing = false
    @Published private(set) var detail: AppDetail?
    @Published var upgrading: Set<String> = []
    @Published var filter: AppFilter = .all
    @Published var search = ""
    @Published var selectedID: String?
    private var loadTask: Task<Void, Never>?
    private var loadedAt: Date?

    var hasUpdateSource: Bool { BrewParser.brewPath != nil || apps.contains { $0.sparkleFeedURL != nil } }

    func loadIfNeeded() {
        if loadedAt == nil { load() }
    }

    func load() {
        loadTask?.cancel()
        if apps.isEmpty { state = .loading }
        loadTask = Task { [weak self] in
            let scanned = await Task.detached(priority: .userInitiated) { AppScanner.scan() }.value
            guard let self, !Task.isCancelled else { return }
            self.apps = scanned
            self.loadedAt = Date()
            self.state = scanned.isEmpty ? .empty(L.s("soft.apps.empty", "No applications found.")) : .loaded(scanned)
            self.measureSizes()
        }
    }

    /// Measures bundle sizes in the background, cached per bundle and modification date.
    private func measureSizes() {
        let missing = apps.filter { $0.sizeBytes == nil }
        guard !missing.isEmpty else { return }
        sizing = true
        Task { [weak self] in
            var cache = AppScanner.SizeCache.load()
            for chunk in stride(from: 0, to: missing.count, by: 12).map({ Array(missing[$0..<min($0 + 12, missing.count)]) }) {
                let results: [(String, UInt64, Bool, Date?)] = await Task.detached(priority: .utility) {
                    chunk.map { app in
                        let (b, complete) = AppScanner.folderSize(app.url, budget: 20)
                        return (app.id, b, complete, app.updated)
                    }
                }.value
                guard let self else { return }
                for (id, bytes, complete, stamp) in results {
                    if let i = self.apps.firstIndex(where: { $0.id == id }) {
                        self.apps[i].sizeBytes = bytes
                        self.apps[i].sizeIsEstimate = !complete
                    }
                    if complete, let stamp { cache.set(path: id, stamp: stamp, bytes: bytes) }
                }
                self.state = .loaded(self.apps)
            }
            cache.save()
            self?.sizing = false
        }
    }

    func checkUpdates() {
        guard updatesState != .checking else { return }
        guard hasUpdateSource else { updatesState = .unavailable; return }
        updatesState = .checking
        let snapshot = apps
        Task { [weak self] in
            let found = await UpdateChecker.check(apps: snapshot)
            guard let self else { return }
            self.updates = Dictionary(found.map { ($0.appPath, $0) }, uniquingKeysWith: { a, _ in a })
            self.updatesState = .done(Date())
        }
    }

    func upgrade(_ u: AppUpdate) async -> Bool {
        guard let token = u.token else { return false }
        upgrading.insert(u.appPath)
        defer { upgrading.remove(u.appPath) }
        let r = await UpdateChecker.upgrade(token: token)
        ActivityLog.shared.add(tool: L.s("soft.apps.upd.tool", "App updates"), note: "brew upgrade --cask \(token)", kind: r.ok ? .ok : .warn)
        if r.ok {
            updates.removeValue(forKey: u.appPath)
            if let i = apps.firstIndex(where: { $0.id == u.appPath }), let fresh = AppScanner.read(path: u.appPath, system: false) {
                apps[i] = fresh
                state = .loaded(apps)
            }
        }
        return r.ok
    }

    func removeFromList(_ app: InstalledApp) {
        apps.removeAll { $0.id == app.id }
        if selectedID == app.id { selectedID = nil }
        state = apps.isEmpty ? .empty(L.s("soft.apps.empty", "No applications found.")) : .loaded(apps)
    }

    // MARK: Derived lists (pure on the stored apps)

    var userApps: [InstalledApp] { apps.filter { !$0.isSystem } }

    func count(_ f: AppFilter, now: Date = Date()) -> Int { apps.filter { matches($0, f, now: now) }.count }

    func matches(_ a: InstalledApp, _ f: AppFilter, now: Date) -> Bool {
        switch f {
        case .all: return !a.isSystem
        case .large: return !a.isSystem && (a.sizeBytes ?? 0) >= AppInsight.largeBytes
        case .recent: return AppInsight.isRecent(a, now: now)
        case .unwanted: return AppInsight.looksUnwanted(a)
        case .unused: return AppInsight.isUnused(a, now: now)
        case .updates: return updates[a.id] != nil
        case .intel: return !a.isSystem && (a.arch == .intel || a.arch == .intel32)
        case .system: return a.isSystem
        }
    }

    func visible(now: Date = Date()) -> [InstalledApp] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        var list = apps.filter { matches($0, filter, now: now) }
        if !q.isEmpty {
            list = list.filter { $0.name.lowercased().contains(q) || ($0.developer ?? "").lowercased().contains(q) || ($0.bundleID ?? "").lowercased().contains(q) }
        }
        switch filter {
        case .recent: list.sort { ($0.installed ?? .distantPast) > ($1.installed ?? .distantPast) }
        case .unused: list.sort { ($0.lastUsed ?? .distantFuture) < ($1.lastUsed ?? .distantFuture) }
        default: list.sort { ($0.sizeBytes ?? 0) > ($1.sizeBytes ?? 0) }
        }
        return list
    }

    var selected: InstalledApp? { apps.first { $0.id == selectedID } }

    func select(bundleIDOrName target: String) {
        if let a = apps.first(where: { $0.bundleID == target || $0.name == target || $0.id == target }) {
            if a.isSystem { filter = .system } else if !matches(a, filter, now: Date()) { filter = .all }
            selectedID = a.id
        }
    }

    // MARK: Detail

    func loadDetail(for app: InstalledApp) {
        detail = AppDetail(appID: app.id)
        let otherApps = apps
        Task { [weak self] in
            let d = await Task.detached(priority: .userInitiated) { () -> AppDetail in
                var d = AppDetail(appID: app.id)
                d.signature = CodeSigning.validate(path: app.path)
                d.runningPIDs = AppsStore.runningPIDs(appPath: app.path)
                let home = FileManager.default.homeDirectoryForCurrentUser
                let teams = Set(otherApps.filter { $0.id != app.id }.compactMap(\.teamID))
                let items = Leftovers.find(app: app, otherTeams: teams, home: home).filter { !$0.systemWide }
                d.dataBytes = items.compactMap(\.sizeBytes).reduce(0, +)
                if app.bundleID != nil, !Permissions.hasFullDiskAccess,
                   FileManager.default.fileExists(atPath: home.appendingPathComponent("Library/Containers/\(app.bundleID ?? "")").path) {
                    d.dataUnreadable = true
                }
                d.loginItems = LaunchdCollector.readPlists(includeSystem: false)
                    .filter { item in item.owningApp == app.path || (app.bundleID.map { item.associatedBundleIDs.contains($0) } ?? false) }
                    .map(\.label)
                return d
            }.value
            var full = d
            full.gatekeeper = await CodeSigning.gatekeeperSource(path: app.path)
            full.receipts = await Uninstaller.receipts(for: app)
            guard let self, self.selectedID == app.id else { return }   // stale result: discarded
            self.detail = full
        }
    }

    /// PIDs whose executable lives inside the app bundle (helpers included).
    nonisolated static func runningPIDs(appPath: String) -> [Int32] {
        let n = Int(proc_listallpids(nil, 0))
        guard n > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: n + 32)
        let got = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.stride)))
        return pids.prefix(max(0, got)).filter { $0 > 0 && (ProcInfo.path($0)?.hasPrefix(appPath + "/") ?? false) }
    }
}
