import SwiftUI
import CheckupCore

/// Year calendar of problem days from stored daily summaries, reports and shutdown causes.
struct YearHeatMapCard: View {
    @ObservedObject private var crashes = CrashStore.shared
    @Environment(\.colorScheme) private var scheme
    @State private var expanded = SettingsStore.shared.value("diagnostics-tools.heatMapOpen", default: false)

    var body: some View {
        SectionCard(L.s("diag.heat.title", "Problem days – last 12 months")) {
            Button(expanded ? L.s("diag.hide", "Hide") : L.s("diag.show", "Show")) {
                expanded.toggle(); SettingsStore.shared.setValue("diagnostics-tools.heatMapOpen", expanded)
            }.controlSize(.small)
        } content: {
            if expanded { grid } else {
                Text(L.s("diag.heat.collapsed", "Shows which days had panics, unexpected stops or serious log messages.")).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var days: [HeatMap.Day] {
        var counts = DailyHistory.shared.all()
        if let d = crashes.data {
            for (k, v) in DailyHistory.counts(reports: d.reports, shutdowns: crashes.shutdowns.map(\.date)) {
                var cur = counts[k] ?? DayCounts(); cur.mergeMax(v); counts[k] = cur
            }
        }
        let oldestReport = crashes.data?.reports.map(\.date).min()
        let covered = [oldestReport, LogScanner.retentionStart()].compactMap { $0 }.min()
        return HeatMap.build(now: Date(), counts: counts, coveredFrom: covered)
    }

    private func color(_ l: HeatMap.Level) -> Color {
        let p = Palette.current(scheme)
        switch l {
        case .noData: return Color.primary.opacity(0.04)
        case .none: return p.ok.opacity(0.35)
        case .minor: return p.warning.opacity(0.5)
        case .serious: return p.warning
        case .panic: return p.critical
        }
    }

    private var grid: some View {
        let all = days
        let columns = (all.map(\.column).max() ?? 0) + 1
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 2) {
                ForEach(0..<columns, id: \.self) { c in
                    VStack(spacing: 2) {
                        ForEach(all.filter { $0.column == c }) { d in
                            RoundedRectangle(cornerRadius: 2).fill(color(d.level)).frame(width: 10, height: 10)
                                .help(help(d))
                                .onTapGesture { open(d) }
                        }
                    }
                }
            }
            HStack(spacing: 10) {
                legend(.none, L.s("diag.heat.none", "No problems"))
                legend(.minor, L.s("diag.heat.minor", "Minor"))
                legend(.serious, L.s("diag.heat.serious", "Serious"))
                legend(.panic, L.s("diag.heat.panic", "Panic"))
                legend(.noData, L.s("diag.heat.noData", "No data"))
            }.font(.caption)
        }
    }

    private func legend(_ l: HeatMap.Level, _ t: String) -> some View {
        HStack(spacing: 4) { RoundedRectangle(cornerRadius: 2).fill(color(l)).frame(width: 10, height: 10); Text(t).foregroundStyle(.secondary) }
    }

    private func help(_ d: HeatMap.Day) -> String {
        let c = d.counts
        if d.level == .noData { return Format.date(d.date) + ": " + L.s("diag.heat.noData", "No data") }
        return Format.date(d.date) + ": " + L.s("diag.heat.dayHelp", "{0} panics, {1} unexpected stops, {2} crashes, {3} serious log problems", c.panics, c.shutdowns, c.crashes, c.seriousLog)
    }

    private func open(_ d: HeatMap.Day) {
        if d.counts.panics > 0 || d.counts.crashes > 0 {
            if let r = crashes.data?.reports.first(where: { DailyHistory.key($0.date) == DailyHistory.key(d.date) }) {
                AppRouter.shared.navigate(to: .crashes, target: r.id); return
            }
        }
        if d.date >= (LogScanner.retentionStart() ?? .distantFuture) || d.level != .noData {
            LogScanner.shared.scan(range: .day(d.date), filter: LogScanner.shared.filter, search: nil)
        }
    }
}
