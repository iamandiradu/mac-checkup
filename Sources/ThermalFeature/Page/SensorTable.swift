import SwiftUI
import CheckupCore

/// All sensors: Now / Min / Max / Avg per row, collapsible groups, two columns when wide.
/// Clicking a row pins it into "My charts".
struct SensorTable: View {
    @ObservedObject var store: ThermalStore
    var snapshot: SensorSnapshot?
    var badges: [(String, Severity)]

    var body: some View {
        let groups = SensorTableModel.grouped(store.rows)
        SectionCard(L.s("thermal.table.title", "All sensors"),
                    subtitle: L.s("thermal.table.subtitle", "Click a sensor to chart it. Min, max and average since {0}.", sinceText),
                    accessory: {
            HStack(spacing: 4) { ForEach(badges, id: \.0) { StatusPill($0.0, severity: $0.1) } }
        }) {
            if groups.isEmpty {
                StateView(.loading(L.s("thermal.table.loading", "Reading sensors…"))).frame(maxWidth: .infinity)
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 16) {
                        column(groups.filter { $0.group.isLeftColumn }).frame(minWidth: 420)
                        column(groups.filter { !$0.group.isLeftColumn }).frame(minWidth: 420)
                    }
                    column(groups)
                }
                notOnThisMac
            }
        }
    }

    private var sinceText: String {
        store.tracker.resetDate.map { Format.date($0, time: true) } ?? L.s("thermal.table.sincestart", "the app started")
    }

    private func column(_ groups: [(group: SensorGroup, rows: [SensorRow])]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            header
            ForEach(groups, id: \.group) { g in
                let open = !store.collapsed.contains(g.group.rawValue)
                Button { store.toggleGroup(g.group) } label: {
                    HStack(spacing: 4) {
                        Image(systemName: open ? "chevron.down" : "chevron.right").font(.caption2).frame(width: 10)
                        Text(g.group.title).font(.callout.weight(.semibold))
                        Text("\(g.rows.count)").font(.caption).foregroundStyle(.tertiary)
                        Spacer()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if open {
                    if g.group == .cpuFrequency, let s = snapshot {
                        FrequencyBars(cores: s.cores, clusters: s.clusters)
                    }
                    ForEach(g.rows) { r in row(r) }
                }
            }
        }
    }

    private var header: some View {
        HStack {
            Text(L.s("thermal.table.sensor", "Sensor")).frame(maxWidth: .infinity, alignment: .leading)
            Text(L.s("thermal.table.now", "Now")).frame(width: 74, alignment: .trailing)
            Text(L.s("thermal.table.min", "Min")).frame(width: 74, alignment: .trailing)
            Text(L.s("thermal.table.max", "Max")).frame(width: 74, alignment: .trailing)
            Text(L.s("thermal.table.avg", "Avg")).frame(width: 74, alignment: .trailing)
        }
        .font(.caption).foregroundStyle(.secondary)
    }

    private func row(_ r: SensorRow) -> some View {
        let stats = store.tracker.stats(r.id)
        let charted = store.myCharts.contains(r.id)
        return Button { store.toggleChart(r.id) } label: {
            HStack {
                Image(systemName: charted ? "checkmark.square.fill" : "square").foregroundStyle(charted ? Color.accentColor : Color.secondary.opacity(0.5))
                Text(r.name).lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
                Text(r.unit.format(r.value)).frame(width: 74, alignment: .trailing)
                Text(stats.map { r.unit.format($0.min) } ?? "").frame(width: 74, alignment: .trailing).foregroundStyle(.secondary)
                Text(stats.map { r.unit.format($0.max) } ?? "").frame(width: 74, alignment: .trailing).foregroundStyle(.secondary)
                Text(stats.map { r.unit.format($0.average) } ?? "").frame(width: 74, alignment: .trailing).foregroundStyle(.secondary)
            }
            .font(.callout).monospacedDigit()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(charted ? L.s("thermal.table.uncharttip", "Click to remove from My charts") : L.s("thermal.table.charttip", "Click to add to My charts"))
    }

    /// TP-37: voltage rails, VCore, BD PROCHOT and discrete-GPU rows do not exist on Apple silicon.
    @ViewBuilder private var notOnThisMac: some View {
        DisclosureGroup(L.s("thermal.table.notmac", "Not on this Mac")) {
            Text(L.s("thermal.table.notmac.text", "Apple silicon has no separate voltage rails, core voltage (VCore), BD PROCHOT signal, graphics memory clock or discrete graphics card, so those readings from PC tools do not exist here. The Electrical group shows the power adapter and battery readings that the chip does report."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .font(.caption)
        .padding(.top, 6)
    }
}
