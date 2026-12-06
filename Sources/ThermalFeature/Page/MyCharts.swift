import SwiftUI
import CheckupCore

/// Up to 4 user-picked sensor charts (persisted). Replaces the CPU/GPU cards while shown.
struct MyChartsView: View {
    @ObservedObject var store: ThermalStore
    @Environment(\.theme) private var theme

    var body: some View {
        SectionCard(L.s("thermal.mycharts.title", "My charts"),
                    subtitle: L.s("thermal.mycharts.subtitle", "Click a sensor in the table to add or remove it"), accessory: {
            Button(L.s("thermal.mycharts.back", "Back to cards")) { store.showingMyCharts = false }
        }) {
            if store.myCharts.isEmpty {
                Text(L.s("thermal.mycharts.empty", "No sensor chosen yet. Click any row of All sensors below.")).foregroundStyle(.secondary)
            } else {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)], spacing: 14) {
                    ForEach(store.myCharts, id: \.self) { id in chart(id) }
                }
            }
        }
    }

    @ViewBuilder private func chart(_ id: String) -> some View {
        let unit = store.rowUnit(id) ?? .count
        let values = store.tracker.history(id, last: store.range.rawValue)
        let stats = SeriesStats(values)
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(store.rowName(id) ?? L.s("thermal.mycharts.gone", "Sensor not reporting")).font(.callout.weight(.semibold)).lineLimit(1)
                Spacer()
                Button { store.toggleChart(id) } label: { Image(systemName: "xmark.circle") }.buttonStyle(.plain)
                    .help(L.s("thermal.mycharts.remove", "Remove"))
            }
            if let s = stats {
                Text(L.s("thermal.mycharts.stats", "now {0} · min {1} · max {2}", unit.format(s.last), unit.format(s.min), unit.format(s.max)))
                    .font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
            Sparkline(values: values, color: theme.chart, fill: true, gridlines: SettingsStore.shared.settings.chartGridlines,
                      hoverFormat: { unit.format($0) })
                .frame(height: 80)
        }
    }
}
