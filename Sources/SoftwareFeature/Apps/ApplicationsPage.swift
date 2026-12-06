import SwiftUI
import AppKit
import CheckupCore

/// Entry view of the "applications" page.
public struct ApplicationsPage: View {
    @ObservedObject private var store = AppsStore.shared
    @ObservedObject private var notes = AppNotesStore.shared
    @ObservedObject private var router = AppRouter.shared
    @State private var uninstallTarget: InstalledApp?

    public init() {}

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            switch store.state {
            case .loaded:
                content
            default:
                store.state.view(loadingText: L.s("soft.apps.loading", "Reading installed applications…")) { _ in EmptyView() }
            }
        }
        .padding(20)
        .onAppear {
            store.loadIfNeeded()
            consumeTarget()
        }
        .onChange(of: router.targetToken) { _, _ in consumeTarget() }
        .onChange(of: router.refreshToken) { _, _ in store.load() }
        .onChange(of: store.selectedID) { _, id in
            if let app = store.apps.first(where: { $0.id == id }) { store.loadDetail(for: app) }
        }
        .sheet(item: $uninstallTarget) { app in
            UninstallSheet(app: app) { uninstallTarget = nil }
        }
    }

    private func consumeTarget() {
        guard let t = router.consumeTarget(for: .applications) else { return }
        if store.apps.isEmpty {
            Task { @MainActor in
                for _ in 0..<40 where store.apps.isEmpty { try? await Task.sleep(nanoseconds: 250_000_000) }
                store.select(bundleIDOrName: t)
            }
        } else {
            store.select(bundleIDOrName: t)
        }
    }

    private var header: some View {
        let user = store.userApps
        let total = user.compactMap(\.sizeBytes).reduce(0, +)
        return PageHeader(L.s("core.page.applications", "Applications"),
                          subtitle: store.apps.isEmpty ? nil : L.s("soft.apps.subtitle", "{0} apps · {1}", user.count, Format.bytes(total))) {
            HStack {
                if store.sizing { ProgressView().controlSize(.small).help(L.s("soft.apps.sizing", "Measuring sizes…")) }
                Button(L.s("soft.apps.reload", "Reload")) { store.load() }
                Button(L.s("soft.apps.openFolder", "Open Applications folder")) { NSWorkspace.shared.open(URL(fileURLWithPath: "/Applications")) }
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        let now = Date()
        let user = store.userApps
        let unwanted = store.count(.unwanted, now: now)
        HStack(spacing: 10) {
            StatTile(value: "\(user.count)", caption: L.s("soft.apps.stat.count", "Installed apps"))
            StatTile(value: Format.bytes(user.compactMap(\.sizeBytes).reduce(0, +)), caption: L.s("soft.apps.stat.size", "Used by apps"))
            StatTile(value: "\(store.count(.recent, now: now))", caption: L.s("soft.apps.stat.recent", "Installed in the last 30 days")) { store.filter = .recent }
            StatTile(value: "\(store.count(.intel, now: now))", caption: L.s("soft.apps.stat.intel", "Intel-only (Rosetta)"),
                     severity: store.count(.intel, now: now) > 0 ? .info : nil) { store.filter = .intel }
            StatTile(value: "\(unwanted)", caption: L.s("soft.apps.stat.unwanted", "Possibly unwanted"),
                     severity: unwanted > 0 ? .warning : nil) { store.filter = .unwanted }
        }
        filterBar
        HSplitView {
            AppsTable(store: store, notes: notes)
                .frame(minWidth: 420)
            ScrollView {
                if let app = store.selected {
                    AppCard(app: app, detail: store.detail?.appID == app.id ? store.detail : nil,
                            update: store.updates[app.id], onUninstall: { uninstallTarget = app })
                } else {
                    AppsSummaryCard(store: store)
                }
            }
            .frame(minWidth: 300, idealWidth: 360, maxWidth: 460)
        }
    }

    private var filterBar: some View {
        let now = Date()
        return HStack(spacing: 6) {
            ForEach(AppFilter.allCases, id: \.self) { f in
                let n = store.count(f, now: now)
                if f == .all || f == .large || f == .recent || f == .unused || f == .system
                    || (f == .unwanted && n > 0) || (f == .intel && n > 0) || (f == .updates && store.hasUpdateSource) {
                    SoftChip(title: f.title, count: f == .all ? nil : n,
                             severity: f == .unwanted && n > 0 ? .warning : nil,
                             selected: store.filter == f) {
                        store.filter = f
                        if f == .updates, store.updatesState == .idle { store.checkUpdates() }
                    }
                }
            }
            Spacer()
            if store.filter == .updates {
                updatesControls
            }
            SoftSearchField(prompt: L.s("soft.apps.search", "Search name or developer"), text: $store.search)
        }
    }

    @ViewBuilder
    private var updatesControls: some View {
        switch store.updatesState {
        case .checking:
            ProgressView().controlSize(.small)
            Text(L.s("soft.apps.upd.checking", "Checking for updates…")).font(.caption).foregroundStyle(.secondary)
        case .done(let d):
            Text(L.s("soft.apps.upd.checked", "Checked {0}", SoftText.ago(d))).font(.caption).foregroundStyle(.secondary)
            let brew = store.updates.values.filter { $0.source == .homebrew }
            if !brew.isEmpty && store.upgrading.isEmpty {
                Button(L.s("soft.apps.upd.all", "Update all (Homebrew)")) {
                    Task { for u in brew { _ = await store.upgrade(u) } }
                }
            }
            Button(L.s("soft.apps.upd.again", "Check again")) { store.checkUpdates() }
        case .unavailable:
            Text(L.s("soft.apps.upd.none", "No update source on this Mac")).font(.caption).foregroundStyle(.secondary)
        case .idle:
            Button(L.s("soft.apps.upd.check", "Check for updates")) { store.checkUpdates() }
        }
        Button(L.s("soft.apps.upd.store", "Open App Store updates")) {
            NSWorkspace.shared.open(URL(string: "macappstore://showUpdatesPage")!)
        }
    }
}

/// Sortable table of apps with size bars and note markers.
struct AppsTable: View {
    @ObservedObject var store: AppsStore
    @ObservedObject var notes: AppNotesStore
    @State private var sortOrder: [KeyPathComparator<InstalledApp>] = []

    var body: some View {
        let rows = sorted(store.visible())
        let maxSize = Double(rows.compactMap(\.sizeBytes).max() ?? 1)
        if rows.isEmpty {
            StateView(.empty(emptyText))
        } else {
            Table(rows, selection: $store.selectedID, sortOrder: $sortOrder) {
                TableColumn(L.s("soft.apps.col.app", "Application"), value: \.name) { app in
                    HStack(spacing: 6) {
                        Image(nsImage: IconCache.icon(app.path)).resizable().frame(width: 18, height: 18)
                        Text(app.name).lineLimit(1)
                        if notes.hasNote(app) {
                            Image(systemName: "note.text").font(.caption2).foregroundStyle(.secondary).help(L.s("soft.apps.hasNote", "Has a note"))
                        }
                        if store.updates[app.id] != nil {
                            Image(systemName: "arrow.down.circle").font(.caption).foregroundStyle(Color.accentColor).help(L.s("soft.apps.hasUpdate", "Update available"))
                        }
                        if app.arch == .intel || app.arch == .intel32 {
                            Text(L.s("soft.app.pill.intel", "Intel only")).font(.caption2).foregroundStyle(.orange)
                        }
                    }
                }
                TableColumn(L.s("soft.apps.col.version", "Version")) { app in
                    Text(app.version ?? "").foregroundStyle(.secondary).lineLimit(1)
                }
                .width(min: 60, ideal: 80)
                TableColumn(L.s("soft.apps.col.installed", "Installed")) { app in
                    Text(app.installed.map { Format.date($0) } ?? "").foregroundStyle(.secondary)
                }
                .width(min: 70, ideal: 90)
                TableColumn(L.s("soft.apps.col.size", "Size")) { app in
                    HStack(spacing: 6) {
                        if let s = app.sizeBytes {
                            Text((app.sizeIsEstimate ? "≥ " : "") + Format.bytes(s)).monospacedDigit().frame(width: 70, alignment: .trailing)
                            BlockBar(fraction: Double(s) / max(maxSize, 1), blocks: 8).frame(width: 60)
                        } else {
                            ProgressView().controlSize(.mini)
                        }
                    }
                }
                .width(min: 120, ideal: 140)
            }
            .contextMenu(forSelectionType: String.self) { ids in
                if let id = ids.first, let app = store.apps.first(where: { $0.id == id }) {
                    Button(L.s("soft.apps.open", "Open")) { NSWorkspace.shared.open(app.url) }
                    Button(L.s("soft.apps.reveal", "Reveal in Finder")) { SoftOpen.reveal(app.path) }
                    if let u = store.updates[app.id], u.source == .homebrew {
                        Button(L.s("soft.apps.upd.brew", "Update with Homebrew")) { Task { _ = await store.upgrade(u) } }
                    }
                }
            } primaryAction: { ids in
                if let id = ids.first { NSWorkspace.shared.open(URL(fileURLWithPath: id)) }
            }
        }
    }

    private var emptyText: String {
        if !store.search.isEmpty { return L.s("soft.apps.noMatch", "No app matches the search.") }
        switch store.filter {
        case .unused: return L.s("soft.apps.noUnused", "Every app was used in the last 90 days (or macOS has no record of it).")
        case .unwanted: return L.s("soft.apps.noUnwanted", "No possibly unwanted apps found.")
        case .updates:
            if store.updatesState == .checking { return L.s("soft.apps.upd.checking", "Checking for updates…") }
            return L.s("soft.apps.noUpdates", "No updates found. App Store apps are checked in the App Store itself.")
        case .recent: return L.s("soft.apps.noRecent", "No apps were installed in the last 30 days.")
        case .large: return L.s("soft.apps.noLarge", "No app is larger than 1 GB.")
        default: return L.s("soft.apps.empty", "No applications found.")
        }
    }

    private func sorted(_ list: [InstalledApp]) -> [InstalledApp] {
        sortOrder.isEmpty ? list : list.sorted(using: sortOrder)
    }
}

/// Shown when no app is selected: largest, installed recently, possibly unwanted.
struct AppsSummaryCard: View {
    @ObservedObject var store: AppsStore

    var body: some View {
        let now = Date()
        let user = store.userApps
        let largest = user.sorted { ($0.sizeBytes ?? 0) > ($1.sizeBytes ?? 0) }.prefix(5)
        let recent = user.filter { AppInsight.isRecent($0, now: now) }.sorted { ($0.installed ?? .distantPast) > ($1.installed ?? .distantPast) }.prefix(5)
        let unwanted = user.filter(AppInsight.looksUnwanted)
        let problems = user.flatMap { app in AppInsight.evaluate(app, now: now).filter { $0.severity >= .warning || app.arch == .intel } }
        VStack(alignment: .leading, spacing: 12) {
            if !problems.isEmpty {
                SectionCard(L.s("soft.apps.attention", "Needs attention")) {
                    ProblemList(problems, allGoodText: "", limit: 5)
                }
            }
            SectionCard(L.s("soft.apps.largest", "Largest")) {
                ForEach(Array(largest)) { a in row(a, trailing: a.sizeBytes.map { Format.bytes($0) } ?? "") }
            }
            SectionCard(L.s("soft.apps.recentTitle", "Installed recently")) {
                if recent.isEmpty {
                    Text(L.s("soft.apps.noRecent", "No apps were installed in the last 30 days.")).font(.callout).foregroundStyle(.secondary)
                }
                ForEach(Array(recent)) { a in row(a, trailing: a.installed.map { Format.date($0) } ?? "", pill: L.s("soft.apps.new", "New")) }
            }
            SectionCard(L.s("soft.apps.unwantedTitle", "Possibly unwanted · {0}", unwanted.count)) {
                if unwanted.isEmpty {
                    Text(L.s("soft.apps.noUnwanted", "No possibly unwanted apps found.")).font(.callout).foregroundStyle(.secondary)
                } else {
                    Text(L.s("soft.apps.unwantedHint", "Names often seen with cleaner scareware, adware or trials. A hint, not a verdict.")).font(.caption).foregroundStyle(.secondary)
                    ForEach(unwanted) { a in row(a, trailing: "", pill: L.s("soft.apps.checkIt", "Check it"), severity: .warning) }
                }
            }
        }
        .padding(.leading, 4)
    }

    private func row(_ a: InstalledApp, trailing: String, pill: String? = nil, severity: Severity = .info) -> some View {
        Button { store.selectedID = a.id } label: {
            HStack {
                Image(nsImage: IconCache.icon(a.path)).resizable().frame(width: 16, height: 16)
                Text(a.name).lineLimit(1)
                if let pill { StatusPill(pill, severity: severity) }
                Spacer()
                Text(trailing).foregroundStyle(.secondary).font(.callout.monospacedDigit())
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
