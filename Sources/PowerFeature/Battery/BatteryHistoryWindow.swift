import SwiftUI
import Charts
import CheckupCore

/// Lifetime figures from AppleSmartBattery BatteryData.LifetimeData (when the battery reports them).
struct BatteryLifetime: Equatable, Sendable {
    var operatingHours: Double?
    var minTemp: Double?
    var maxTemp: Double?

    static func parse(_ p: [String: Any]) -> BatteryLifetime? {
        let data = p["BatteryData"] as? [String: Any] ?? [:]
        guard let l = (data["LifetimeData"] ?? p["LifetimeData"]) as? [String: Any] else { return nil }
        func n(_ k: String) -> Double? { (l[k] as? NSNumber)?.doubleValue }
        let r = BatteryLifetime(operatingHours: n("TotalOperatingTime"), minTemp: n("MinimumTemperature").map { $0 / 10 },
                                maxTemp: n("MaximumTemperature").map { $0 / 10 })
        return r.operatingHours == nil && r.maxTemp == nil ? nil : r
    }
}

struct BatteryHistoryView: View {
    @ObservedObject private var store = PowerStore.shared
    @State private var samples: [BatteryHistorySample] = []
    @State private var lifetime: BatteryLifetime?
    @State private var range = 7

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if !store.hasBattery {
                    StateView(.empty(L.s("power.bh.noBattery", "This Mac has no battery.")))
                } else {
                    topRow
                    chargeChart
                    capacityChart
                    usage
                    if let l = lifetime {
                        SectionCard(L.s("power.bh.lifetime", "Lifetime")) {
                            FactRow(L.s("power.bh.operating", "Operating time"), l.operatingHours.map { Format.duration($0 * 3600) })
                            FactRow(L.s("power.bh.tempRange", "Temperature range seen"), l.minTemp.flatMap { lo in l.maxTemp.map { "\(Format.temperature(lo)) – \(Format.temperature($0))" } })
                        }
                    }
                }
            }
            .padding(16)
        }
        .task {
            samples = BatteryHistoryStore.shared.all
            lifetime = IORegistry.properties(className: "AppleSmartBattery").flatMap(BatteryLifetime.parse)
            store.refreshBattery(force: true)
            await store.loadHistory()
        }
    }

    private var topRow: some View {
        HStack(spacing: 30) {
            if let b = store.battery {
                big(L.s("power.bh.design", "Design"), b.designWh.map { Format.number($0, decimals: 1) + " Wh" } ?? b.designCapacity.map { "\(Int($0)) mAh" })
                big(L.s("power.bh.full", "Full"), b.fullChargeWh.map { Format.number($0, decimals: 1) + " Wh" } ?? b.fullChargeCapacity.map { "\(Int($0)) mAh" })
                big(L.s("power.bh.health", "Health"), (store.profile?.maximumCapacityPercent ?? b.healthPercent).map { Format.percent($0) })
                big(L.s("power.bh.cycles", "Cycles"), b.cycleCount.map { "\($0)" })
            }
        }
    }

    @ViewBuilder
    private func big(_ label: String, _ value: String?) -> some View {
        if let value {
            VStack(alignment: .leading) {
                Text(label).font(.caption).foregroundStyle(.secondary)
                Text(value).font(.title2.weight(.semibold)).monospacedDigit()
            }
        }
    }

    private struct Point: Identifiable { var id: Int; var date: Date; var percent: Double; var source: String }

    private var chargePoints: [Point] {
        let since = Date().addingTimeInterval(-Double(range) * 86400)
        let own = samples.filter { $0.date >= since }.map { ($0.date, $0.percent) }
        let log = store.charges.filter { $0.date >= since }.map { ($0.date, Double($0.percent)) }
        return (own + log).sorted { $0.0 < $1.0 }.enumerated().map { Point(id: $0.offset, date: $0.element.0, percent: $0.element.1, source: "") }
    }

    private var chargeChart: some View {
        SectionCard(L.s("power.bh.chargeTitle", "Charge level"), subtitle: L.s("power.bh.chargeSub", "From the macOS power log and Mac Checkup's own readings"), accessory: {
            Picker("", selection: $range) {
                Text(L.s("power.bh.1d", "1 day")).tag(1); Text(L.s("power.bh.7d", "7 days")).tag(7); Text(L.s("power.bh.30d", "30 days")).tag(30)
            }.pickerStyle(.segmented).labelsHidden().frame(width: 220)
        }) {
            let pts = chargePoints
            if pts.isEmpty {
                StateView(.empty(L.s("power.bh.noCharge", "No charge readings for this period yet.")))
            } else {
                Chart(pts) { LineMark(x: .value("t", $0.date), y: .value("%", $0.percent)).interpolationMethod(.stepEnd) }
                    .chartYScale(domain: 0...100).frame(height: 160)
            }
        }
    }

    private var capacityChart: some View {
        SectionCard(L.s("power.bh.capTitle", "Battery health over time"),
                    subtitle: BatteryHistoryStore.shared.firstDate.map { L.s("power.bh.since", "Recorded by Mac Checkup since {0}", Format.date($0)) }) {
            let pts = samples.compactMap { s in s.healthPercent.map { (s.date, $0) } }
            if pts.count < 2 {
                StateView(.empty(L.s("power.bh.collecting", "Still collecting: Mac Checkup records the battery every 5 minutes while it runs. Capacity from before the first run cannot be reconstructed on macOS.")))
            } else {
                Chart(Array(pts.enumerated()), id: \.offset) { _, p in LineMark(x: .value("t", p.0), y: .value("%", p.1)) }
                    .chartYScale(domain: max(0, (pts.map(\.1).min() ?? 80) - 5)...100).frame(height: 140)
            }
        }
    }

    private var usage: some View {
        let stretches = BatteryUsage.dischargeStretches(store.charges)
        return SectionCard(L.s("power.bh.usageTitle", "Recent use on battery"), subtitle: L.s("power.bh.usageSub", "From the macOS power log")) {
            if store.historyLoading && stretches.isEmpty {
                StateView(.loading(nil))
            } else if stretches.isEmpty {
                StateView(.empty(L.s("power.bh.noUsage", "No longer use on battery was found in the power log.")))
            } else {
                if let avg = BatteryUsage.averageRate(stretches), avg > 0 {
                    Text(L.s("power.bh.avgRate", "On average {0} % per hour: about {1} from a full charge with this kind of use.", Format.number(avg, decimals: 1), Format.duration(100 / avg * 3600)))
                        .font(.headline)
                }
                ForEach(Array(stretches.suffix(10).reversed().enumerated()), id: \.offset) { _, s in
                    HStack {
                        Text(Format.date(s.start, time: true)).monospacedDigit()
                        Text("\(s.fromPercent) % → \(s.toPercent) %").foregroundStyle(.secondary)
                        Spacer()
                        Text(L.s("power.bh.rate", "{0} %/h over {1}", Format.number(s.percentPerHour, decimals: 1), Format.duration(s.end.timeIntervalSince(s.start))))
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}
