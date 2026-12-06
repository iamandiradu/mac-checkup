import SwiftUI
import AppKit
import CheckupCore

/// Entry view of the "log" page: unified-log scan grouped into plain-language problems.
public struct LogPage: View {
    @ObservedObject private var scanner = LogScanner.shared
    @ObservedObject private var crashes = CrashStore.shared
    @ObservedObject private var router = AppRouter.shared
    @State private var search = ""
    @State private var groupRepeats = SettingsStore.shared.value("diagnostics-tools.groupRepeats", default: true)
    @State private var hideHarmless = SettingsStore.shared.value("diagnostics-tools.hideHarmless", default: true)
    @State private var expanded: Set<String> = []
    @State private var retention: Date?
    public init() {}

    private static let ranges: [(String, LogRange)] = [("1h", .hour1), ("6h", .hours6), ("24h", .hours24), ("7d", .days7), ("30d", .days30)]

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                PageHeader(L.s("core.page.log", "Log"), subtitle: subtitle) {
                    SourceMenu()
                    Button(L.s("diag.log.console", "Open Console")) { LogExport.openConsole() }
                    Button(L.s("diag.log.powerHistory", "Power history")) { AppRouter.shared.openWindow(id: "power-history") }
                    Menu(L.s("diag.log.export", "Export")) {
                        Button(L.s("diag.log.exportCSV", "All occurrences as CSV…")) { if let r = scanner.result { LogExport.exportCSV(r.events) } }
                        Button(L.s("diag.log.exportHTML", "Grouped list as HTML…")) { if let r = scanner.result { LogExport.exportHTML(r, hideHarmless: hideHarmless) } }
                    }
                    .fixedSize()
                    .disabled(scanner.result == nil)
                }
                toolbar
                YearHeatMapCard()
                if let r = scanner.result, !scanner.running {
                    flags(r)
                    OverTimeChart(result: r, hideHarmless: hideHarmless) { start, end in
                        scanner.scan(range: .custom(start, end), filter: scanner.filter, search: search)
                    }
                }
                if scanner.running {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(L.s("diag.log.reading", "Reading the log… {0} messages so far", scanner.scanned)).foregroundStyle(.secondary)
                    }
                } else {
                    scanner.state.view(loadingText: L.s("diag.log.loading", "Reading the system log…")) { groups in
                        list(groups)
                    }
                    if case .noPermission = scanner.state, !CommandRunner.isAdminUser || crashes.source.isThisMac {
                        Button(L.s("diag.log.runAsAdmin", "Scan once as administrator…")) {
                            scanner.scanAsAdmin(range: scanner.range, filter: scanner.filter, search: search)
                        }
                    }
                }
            }
            .padding(20)
        }
        .onAppear {
            scanner.source = crashes.source
            retention = Self.retention(for: crashes.source)
            crashes.loadIfNeeded()
            takeTarget()
        }
        .onChange(of: router.targetToken) { _, _ in takeTarget() }
        .onChange(of: router.refreshToken) { _, _ in if scanner.result != nil { rescan() } }
        .onChange(of: router.cancelToken) { _, _ in scanner.cancel() }
        .onChange(of: crashes.source) { _, s in scanner.source = s; retention = Self.retention(for: s) }
        .onChange(of: groupRepeats) { _, v in SettingsStore.shared.setValue("diagnostics-tools.groupRepeats", v) }
        .onChange(of: hideHarmless) { _, v in SettingsStore.shared.setValue("diagnostics-tools.hideHarmless", v) }
    }

    private func takeTarget() {
        guard let t = router.consumeTarget(for: .log) else { return }
        if t.hasPrefix("search:") { search = String(t.dropFirst(7)); rescan() }
        else if t.hasPrefix("day:"), let d = Self.dayFormatter.date(from: String(t.dropFirst(4))) { scanner.scan(range: .day(d), filter: scanner.filter, search: search) }
    }

    static let dayFormatter: DateFormatter = { let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"; return f }()

    /// Oldest entry of the log being read: this Mac's store, or the archive's own start time.
    static func retention(for source: AnalysisSource) -> Date? {
        if let a = source.logArchive { return LogArchiveInfo.startDate(of: a) }
        return source.isThisMac ? LogScanner.retentionStart() : nil
    }

    private func rescan() { scanner.scan(range: scanner.range, filter: scanner.filter, search: search) }

    private var subtitle: String {
        var parts = [L.s("diag.source.reading", "Reading: {0}", crashes.source.displayName)]
        if let retention { parts.append(L.s("diag.log.retention", "The log goes back to {0}", Format.date(retention))) }
        return parts.joined(separator: " · ")
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            Picker(L.s("diag.log.range", "Range"), selection: Binding(
                get: { Self.ranges.first { $0.1 == scanner.range }?.0 ?? "custom" },
                set: { v in if let r = Self.ranges.first(where: { $0.0 == v })?.1 { scanner.range = r } })) {
                ForEach(Self.ranges, id: \.0) { Text($0.1.label).tag($0.0) }
                if !Self.ranges.contains(where: { $0.1 == scanner.range }) { Text(scanner.range.label).tag("custom") }
            }
            .fixedSize()
            Picker(L.s("diag.log.show", "Show"), selection: $scanner.filter) {
                ForEach(LogFilter.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .fixedSize()
            TextField(L.s("diag.log.search", "Search messages"), text: $search).textFieldStyle(.roundedBorder).frame(maxWidth: 240)
                .onSubmit { rescan() }
            if scanner.running {
                Button(L.s("diag.log.stop", "Stop")) { scanner.cancel() }
            } else {
                Button(L.s("diag.log.scan", "Scan")) { rescan() }.keyboardShortcut(.defaultAction)
            }
            Spacer()
            Toggle(L.s("diag.log.group", "Group repeats"), isOn: $groupRepeats).toggleStyle(.checkbox)
            Toggle(L.s("diag.log.hideHarmless", "Hide harmless"), isOn: $hideHarmless).toggleStyle(.checkbox)
        }
    }

    @ViewBuilder
    private func flags(_ r: LogScanResult) -> some View {
        let hidden = r.groups.filter(KnowledgeBase.isHarmless).count
        VStack(alignment: .leading, spacing: 4) {
            Text(L.s("diag.log.summaryLine", "{0} messages in {1} groups", r.total, r.groups.count)
                 + (hideHarmless && hidden > 0 ? " · " + L.s("diag.log.hiddenCount", "{0} harmless groups hidden", hidden) : ""))
                .font(.callout).foregroundStyle(.secondary)
            if r.tooMany { Label(L.s("diag.log.tooMany", "More than {0} messages: only the newest are shown. Narrow the range or the filter.", LogScanner.eventCap), systemImage: "exclamationmark.circle").font(.callout) }
            if r.timeRanOut { Label(L.s("diag.log.timeRanOut", "Reading took too long, so older messages were skipped. Choose a shorter range to see them."), systemImage: "clock").font(.callout) }
            if r.cancelled { Label(L.s("diag.log.cancelledPartial", "The scan was stopped: the list is incomplete."), systemImage: "stop.circle").font(.callout) }
        }
    }

    @ViewBuilder
    private func list(_ all: [EventGroup]) -> some View {
        let groups = all.filter { !(hideHarmless && KnowledgeBase.isHarmless($0)) }
            .sorted { a, b in
                let sa = KnowledgeBase.severity(of: a), sb = KnowledgeBase.severity(of: b)
                return sa != sb ? sa > sb : a.last > b.last
            }
        if groups.isEmpty {
            StateView(.empty(L.s("diag.log.allHarmless", "Only routine messages were found. Untick Hide harmless to see them.")))
        } else if groupRepeats {
            LazyVStack(alignment: .leading, spacing: 8) {
                ForEach(groups.prefix(400)) { g in
                    EventCard(group: g, expanded: expanded.contains(g.id), occurrences: occurrences(of: g)) {
                        if expanded.contains(g.id) { expanded.remove(g.id) } else { expanded.insert(g.id) }
                    }
                }
                if groups.count > 400 { Text(L.s("core.more", "+{0} more", groups.count - 400)).font(.caption).foregroundStyle(.secondary) }
            }
        } else {
            let keys = Set(groups.map(\.id))
            let events = (scanner.result?.events ?? []).filter { keys.contains(Grouping.key($0)) }.sorted { $0.date > $1.date }
            LazyVStack(alignment: .leading, spacing: 2) {
                ForEach(events.prefix(2000)) { e in
                    HStack(alignment: .top, spacing: 8) {
                        Text(Format.date(e.date, time: true)).font(.caption.monospacedDigit()).frame(width: 140, alignment: .leading)
                        Text(e.level.label).font(.caption).frame(width: 60, alignment: .leading).foregroundStyle(e.level >= .error ? .primary : .secondary)
                        Text(e.process).font(.caption.weight(.medium)).frame(width: 130, alignment: .leading).lineLimit(1)
                        Text(Headline.collapsePrivate(e.message)).font(.caption).lineLimit(2).textSelection(.enabled)
                    }
                }
                if events.count > 2000 { Text(L.s("core.more", "+{0} more", events.count - 2000)).font(.caption).foregroundStyle(.secondary) }
            }
        }
    }

    private func occurrences(of g: EventGroup) -> [LogEvent] {
        guard expanded.contains(g.id), let r = scanner.result else { return [] }
        return Array(r.events.filter { Grouping.key($0) == g.id }.sorted { $0.date > $1.date }.prefix(20))
    }
}
