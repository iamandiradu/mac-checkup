import SwiftUI
import AppKit
import UniformTypeIdentifiers
import CheckupCore

/// Colours of the machine states.
private func stateColor(_ s: MachineState, _ p: Palette) -> Color {
    switch s {
    case .running: return p.ok
    case .sleep: return p.chartLightBlue.opacity(0.55)
    case .off: return p.muted.opacity(0.25)
    case .crash: return p.critical
    case .unknown: return p.muted.opacity(0.08)
    }
}

/// 24-hour bar of one day (Running / Sleep / Off / Crash) with event markers and a "now" marker.
struct DayBar: View {
    let day: Date
    let events: [PowerEvent]
    var showMarkers = true
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let p = Palette.current(scheme)
        let start = Calendar.current.startOfDay(for: day)
        let end = start.addingTimeInterval(86400)
        let segs = PowerTimeline.segments(events: events, from: start, to: end)
        Canvas { ctx, size in
            func x(_ d: Date) -> CGFloat { CGFloat(d.timeIntervalSince(start) / 86400) * size.width }
            ctx.fill(Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 3), with: .color(p.muted.opacity(0.08)))
            for s in segs {
                let r = CGRect(x: x(s.start), y: 0, width: max(1, x(s.end) - x(s.start)), height: size.height)
                ctx.fill(Path(r), with: .color(stateColor(s.state, p)))
            }
            if showMarkers {
                for e in events where e.date >= start && e.date < end && (e.kind == .start || e.kind == .shutdown || e.unexpected || e.kind == .warning) {
                    let r = CGRect(x: x(e.date) - 1, y: 0, width: 2, height: size.height)
                    ctx.fill(Path(r), with: .color(e.unexpected ? p.critical : e.kind == .warning ? p.warning : .primary.opacity(0.6)))
                }
            }
            let now = Date()
            if now >= start && now < end {
                ctx.fill(Path(CGRect(x: x(now) - 1, y: -2, width: 2, height: size.height + 4)), with: .color(p.warning))
            }
        }
    }
}

struct PowerHistoryView: View {
    enum Tab: String, CaseIterable { case day, week, month, list }
    @ObservedObject private var store = PowerStore.shared
    @Environment(\.colorScheme) private var scheme
    @State private var tab: Tab = .week
    @State private var day = Date()
    @State private var filter: PowerEventFilter = .all
    @State private var sortNewest = true

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Picker("", selection: $tab) {
                    Text(L.s("power.hist.day", "Day")).tag(Tab.day)
                    Text(L.s("power.hist.week", "Week")).tag(Tab.week)
                    Text(L.s("power.hist.month", "Month")).tag(Tab.month)
                    Text(L.s("power.hist.list", "List")).tag(Tab.list)
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 320)
                Spacer()
                statsBadge
                Button { Task { await store.loadHistory(force: true) } } label: { Image(systemName: "arrow.clockwise") }
                    .help(L.s("core.app.refresh", "Refresh"))
                Button(L.s("power.hist.export", "Export CSV")) { exportCSV() }
            }
            if store.historyLoading && store.events.isEmpty {
                StateView(.loading(L.s("power.hist.reading", "Reading the power log…")))
            } else if store.events.isEmpty {
                StateView(.empty(L.s("power.hist.empty", "No starts, stops or sleeps were found yet. The history fills as the Mac is used.")))
            } else {
                switch tab {
                case .day: dayView
                case .week: weekView
                case .month: monthView
                case .list: listView
                }
            }
            ForEach(store.historyNotes, id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary) }
            legend
        }
        .padding(16)
        .task { await store.loadHistory() }
    }

    private var statsBadge: some View {
        let n = PowerTimeline.unexpectedCount(store.events, since: Date().addingTimeInterval(-30 * 86400))
        return StatusPill(n == 0 ? L.s("power.hist.noCrash", "No unexpected shut-downs in 30 days") : L.s("power.hist.crashes", "{0} unexpected shut-downs in 30 days", n),
                          severity: n == 0 ? .ok : n >= 3 ? .critical : .warning)
    }

    private var legend: some View {
        let p = Palette.current(scheme)
        return HStack(spacing: 14) {
            ForEach([(MachineState.running, L.s("power.state.running", "Running")), (.sleep, L.s("power.state.sleep", "Sleep")),
                     (.off, L.s("power.state.off", "Off")), (.crash, L.s("power.state.crash", "Crash"))], id: \.0.rawValue) { s, t in
                HStack(spacing: 4) { RoundedRectangle(cornerRadius: 2).fill(stateColor(s, p)).frame(width: 12, height: 8); Text(t) }
            }
        }
        .font(.caption).foregroundStyle(.secondary)
    }

    // MARK: Day

    private var dayView: some View {
        let start = Calendar.current.startOfDay(for: day)
        let dayEvents = store.events.filter { $0.date >= start && $0.date < start.addingTimeInterval(86400) }
        let running = PowerTimeline.runningSeconds(events: store.events, from: start, to: start.addingTimeInterval(86400))
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button { day = Calendar.current.date(byAdding: .day, value: -1, to: day)! } label: { Image(systemName: "chevron.left") }
                Text(Format.date(day)).font(.headline).frame(minWidth: 120)
                Button { day = Calendar.current.date(byAdding: .day, value: 1, to: day)! } label: { Image(systemName: "chevron.right") }
                    .disabled(Calendar.current.isDateInToday(day))
                Spacer()
                Text(L.s("power.hist.uptime", "On for {0}", Format.duration(running))).foregroundStyle(.secondary)
            }
            DayBar(day: day, events: store.events).frame(height: 28)
            HStack { ForEach([0, 6, 12, 18, 24], id: \.self) { h in Text(String(format: "%02d:00", h)).font(.caption2).foregroundStyle(.secondary); if h < 24 { Spacer() } } }
            eventTable(dayEvents.sorted { $0.date > $1.date })
        }
    }

    // MARK: Week

    private var weekView: some View {
        let cal = Calendar.current
        let weekStart = cal.dateInterval(of: .weekOfYear, for: day)?.start ?? cal.startOfDay(for: day)
        let f = DateFormatter(); f.locale = LanguageStore.shared.locale; f.setLocalizedDateFormatFromTemplate("EEE d MMM")
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Button { day = cal.date(byAdding: .day, value: -7, to: day)! } label: { Image(systemName: "chevron.left") }
                Text(L.s("power.hist.weekOf", "Week of {0}", Format.date(weekStart))).font(.headline)
                Button { day = cal.date(byAdding: .day, value: 7, to: day)! } label: { Image(systemName: "chevron.right") }
                    .disabled(weekStart.addingTimeInterval(7 * 86400) > Date())
            }
            ForEach(0..<7, id: \.self) { i in
                let d = cal.date(byAdding: .day, value: i, to: weekStart)!
                HStack {
                    Text(f.string(from: d)).font(.caption).frame(width: 90, alignment: .leading)
                    DayBar(day: d, events: store.events).frame(height: 18)
                        .onTapGesture { day = d; tab = .day }
                    Text(Format.duration(PowerTimeline.runningSeconds(events: store.events, from: d, to: d.addingTimeInterval(86400))))
                        .font(.caption).monospacedDigit().foregroundStyle(.secondary).frame(width: 80, alignment: .trailing)
                }
            }
        }
    }

    // MARK: Month

    private var monthView: some View {
        let cal = Calendar.current
        let p = Palette.current(scheme)
        let month = cal.dateInterval(of: .month, for: day)!
        let firstWeekday = (cal.component(.weekday, from: month.start) - cal.firstWeekday + 7) % 7
        let days = cal.range(of: .day, in: .month, for: month.start)!.count
        let f = DateFormatter(); f.locale = LanguageStore.shared.locale; f.setLocalizedDateFormatFromTemplate("MMMM yyyy")
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button { day = cal.date(byAdding: .month, value: -1, to: day)! } label: { Image(systemName: "chevron.left") }
                Text(f.string(from: month.start)).font(.headline).frame(minWidth: 140)
                Button { day = cal.date(byAdding: .month, value: 1, to: day)! } label: { Image(systemName: "chevron.right") }
                    .disabled(month.end > Date())
            }
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(44), spacing: 4), count: 7), spacing: 4) {
                ForEach(0..<(firstWeekday + days), id: \.self) { i in
                    if i < firstWeekday { Color.clear.frame(width: 44, height: 36) }
                    else {
                        let d = cal.date(byAdding: .day, value: i - firstWeekday, to: month.start)!
                        let secs = d > Date() ? 0 : PowerTimeline.runningSeconds(events: store.events, from: d, to: d.addingTimeInterval(86400))
                        let crash = PowerTimeline.unexpectedCount(store.events.filter { $0.date < d.addingTimeInterval(86400) }, since: d) > 0
                        let level = secs <= 0 ? 0.0 : secs < 2 * 3600 ? 0.25 : secs < 6 * 3600 ? 0.5 : secs < 12 * 3600 ? 0.75 : 1.0
                        ZStack {
                            RoundedRectangle(cornerRadius: 4).fill(crash ? p.critical.opacity(0.75) : level == 0 ? p.muted.opacity(0.08) : p.ok.opacity(level))
                            Text("\(i - firstWeekday + 1)").font(.caption)
                            if !crash, store.events.contains(where: { $0.kind == .warning && $0.date >= d && $0.date < d.addingTimeInterval(86400) }) {
                                Circle().fill(p.warning).frame(width: 6, height: 6)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing).padding(3)
                            }
                        }
                        .frame(width: 44, height: 36)
                        .onTapGesture { day = d; tab = .day }
                        .help(Format.duration(secs))
                    }
                }
            }
        }
    }

    // MARK: List

    private var listView: some View {
        let rows = store.events.filter { filter.matches($0) }.sorted { sortNewest ? $0.date > $1.date : $0.date < $1.date }
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                ForEach(PowerEventFilter.allCases, id: \.rawValue) { f in
                    Button(f.title) { filter = f }
                        .buttonStyle(.bordered).tint(filter == f ? .accentColor : .secondary)
                }
                if filter != .all { Button(L.s("power.hist.clearFilter", "Clear filter")) { filter = .all }.buttonStyle(.accentLink) }
                Spacer()
                Button(sortNewest ? L.s("power.hist.newest", "Newest first") : L.s("power.hist.oldest", "Oldest first")) { sortNewest.toggle() }.buttonStyle(.accentLink)
            }
            if rows.isEmpty { StateView(.empty(L.s("power.hist.noneFiltered", "No events match this filter."))) }
            else { eventTable(Array(rows.prefix(1000))) }
        }
    }

    private func eventTable(_ rows: [PowerEvent]) -> some View {
        let p = Palette.current(scheme)
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 4) {
                ForEach(rows) { e in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: e.kind.symbol).foregroundStyle(e.unexpected ? p.critical : e.kind == .warning ? p.warning : .secondary).frame(width: 18)
                        Text(Format.date(e.date, time: true)).monospacedDigit().frame(width: 140, alignment: .leading)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(PowerEventText.title(e)).foregroundStyle(e.unexpected ? p.critical : .primary)
                            let d = PowerEventText.detail(e)
                            if !d.isEmpty { Text(d).font(.caption).foregroundStyle(.secondary) }
                        }
                        Spacer()
                        if let c = e.charge { Text("\(c) %").font(.caption).foregroundStyle(.secondary) }
                    }
                }
            }
        }
    }

    @MainActor
    private func exportCSV() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = "MacCheckup_PowerHistory_\(AppPaths.fileStamp()).csv"
        panel.directoryURL = AppPaths.reportsEffective
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try PowerHistoryLoader.csv(store.events.filter { filter.matches($0) }).write(to: url, atomically: true, encoding: .utf8)
            ReportExporter.reveal(url)
        } catch {
            Confirm.inform(title: L.s("power.hist.exportFailed", "The file could not be saved"), message: error.localizedDescription)
        }
    }
}

/// "Recent starts and stops" card (last two weeks).
struct RecentEventsCard: View {
    @ObservedObject private var store = PowerStore.shared

    var body: some View {
        SectionCard(L.s("power.recent.title", "Recent starts and stops"), subtitle: L.s("power.recent.subtitle", "Last two weeks"), accessory: {
            Button(L.s("power.recent.open", "Power History")) { AppRouter.shared.openWindow(id: "power-history") }
        }) {
            let since = Date().addingTimeInterval(-14 * 86400)
            let rows = store.events.filter { $0.date >= since && [.start, .shutdown, .restart, .unexpectedShutdown, .crash, .sleep, .wake].contains($0.kind) }
                .sorted { $0.date > $1.date }
            if store.historyLoading && rows.isEmpty {
                StateView(.loading(L.s("power.hist.reading", "Reading the power log…")))
            } else if rows.isEmpty {
                Text(L.s("power.recent.none", "No starts or stops recorded in the last two weeks.")).foregroundStyle(.secondary)
            } else {
                let n = PowerTimeline.unexpectedCount(store.events, since: Date().addingTimeInterval(-30 * 86400))
                if n > 0 {
                    ProblemList([Problem(id: "power.unexpected", severity: n >= 3 ? .critical : .warning,
                                         title: L.s("power.recent.unexpected", "{0} unexpected shut-downs in the last 30 days", n),
                                         explanation: L.s("power.recent.unexpectedText", "The Mac stopped without shutting down properly: power loss, a forced power-off or a crash. Repeated cases point to a hardware, battery or heat problem."),
                                         actionTitle: L.s("power.recent.open", "Power History"), action: .window("power-history"))],
                                allGoodText: "")
                }
                ForEach(rows.prefix(8)) { e in
                    HStack {
                        Image(systemName: e.kind.symbol).foregroundStyle(e.unexpected ? Color.red : .secondary).frame(width: 18)
                        Text(PowerEventText.title(e))
                        Spacer()
                        Text(PowerTimeline.relativeStamp(e.date)).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
            }
        }
        .task { await store.loadHistory() }
    }
}
