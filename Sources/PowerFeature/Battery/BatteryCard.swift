import SwiftUI
import CheckupCore

/// Charge ring drawn from blocks (SMD Win's battery picture); the next block pulses while charging.
struct ChargeRing: View {
    let percent: Double
    let charging: Bool
    let severity: Severity
    @Environment(\.colorScheme) private var scheme
    @State private var pulse = false

    var body: some View {
        let p = Palette.current(scheme)
        let blocks = 20
        let lit = Int((percent / 100 * Double(blocks)).rounded(.down))
        let color = severity >= .warning ? p.color(for: severity) : p.ok
        ZStack {
            ForEach(0..<blocks, id: \.self) { i in
                let start = Double(i) / Double(blocks), end = start + 1 / Double(blocks) - 0.012
                Circle().trim(from: start, to: end)
                    .stroke(i < lit ? color : (i == lit && charging ? color.opacity(pulse ? 0.9 : 0.2) : p.muted.opacity(0.2)),
                            style: StrokeStyle(lineWidth: 12, lineCap: .butt))
                    .rotationEffect(.degrees(-90))
            }
            VStack(spacing: 0) {
                Text(Format.percent(percent)).font(.system(size: 26, weight: .semibold)).monospacedDigit()
                if charging { Image(systemName: "bolt.fill").foregroundStyle(color) }
            }
        }
        .frame(width: 120, height: 120)
        .onAppear { withAnimation(.easeInOut(duration: 0.9).repeatForever()) { pulse = true } }
    }
}

struct BatteryCard: View {
    @ObservedObject private var store = PowerStore.shared
    @ObservedObject private var hub = SensorHub.shared

    var body: some View {
        if let b = store.battery, let a = store.assessment {
            SectionCard(L.s("power.batt.title", "Battery"), alert: a.severity >= .warning ? a.severity : nil, accessory: {
                HStack(spacing: 8) {
                    Button(L.s("power.batt.history", "Battery history")) { AppRouter.shared.openWindow(id: "battery-history") }
                    Button { store.refreshBattery(force: true) } label: { Image(systemName: "arrow.clockwise") }
                        .help(L.s("core.app.refresh", "Refresh"))
                }
            }) {
                HStack(alignment: .top, spacing: 20) {
                    ChargeRing(percent: b.percent, charging: b.isCharging, severity: a.severity)
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(BatteryVerdict.headline(a.verdict)).font(.title3.weight(.semibold))
                            StatusPill(BatteryVerdict.headline(a.verdict), severity: a.severity).opacity(a.severity >= .warning ? 1 : 0)
                        }
                        if let why = BatteryVerdict.explanation(a, battery: b) {
                            Text(why).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                        figures(b)
                    }
                }
                estimates(b)
            }
            .onReceive(hub.$sampleCount) { _ in store.refreshBattery() }
        }
    }

    @ViewBuilder
    private func figures(_ b: BatteryInfo) -> some View {
        let grid = [GridItem(.adaptive(minimum: 200), alignment: .leading)]
        LazyVGrid(columns: grid, alignment: .leading, spacing: 4) {
            if let w = b.watts, abs(w) > 0.2 {
                if w > 0 { FactRow(L.s("power.batt.chargingAt", "Charging at"), Format.watts(w)) }
                else { FactRow(L.s("power.batt.usingNow", "Using now (whole Mac)"), Format.watts(-w)) }
            }
            if b.isCharging, let m = b.minutesToFull { FactRow(L.s("power.batt.toFull", "Time to full"), Format.duration(Double(m) * 60)) }
            if !b.externalConnected, let m = b.minutesToEmpty { FactRow(L.s("power.batt.left", "Time left at this rate"), Format.duration(Double(m) * 60)) }
            if let c = b.cycleCount {
                FactRow(L.s("power.batt.cycles", "Charge cycles"),
                        b.designCycleCount.map { L.s("power.batt.cyclesOf", "{0} of {1}", c, $0) } ?? "\(c)")
            }
            FactRow(L.s("power.batt.voltage", "Voltage"), b.voltage.map { Format.number($0, decimals: 2) + " V" })
            if !b.cellVoltages.isEmpty {
                FactRow(L.s("power.batt.cells", "Cells"), b.cellVoltages.map { Format.number($0, decimals: 3) }.joined(separator: " · ") + " V")
            }
            FactRow(L.s("power.batt.capacityNow", "Capacity now"), b.nowWh.map { Format.number($0, decimals: 1) + " Wh" })
            FactRow(L.s("power.batt.temperature", "Temperature"), b.temperatureC.map { Format.temperature($0) })
            if b.externalConnected, let w = b.adapterWatts, w > 0 {
                FactRow(L.s("power.batt.adapter", "Power adapter"), [b.adapterName, "\(w) W"].compactMap { $0 }.joined(separator: " · "))
            }
            if let mode = EnergyMode.read(store.settings[.battery]) {
                FactRow(L.s("power.batt.modeOnBattery", "Energy mode on battery"), mode.title)
            }
        }
    }

    /// Three runtime estimates: now, at full charge with today's capacity, when new.
    @ViewBuilder
    private func estimates(_ b: BatteryInfo) -> some View {
        let watts: Double? = {
            if let w = b.watts, w < -0.3 { return -w }
            return SessionPower.shared.average
        }()
        if let w = watts, let full = b.fullChargeWh {
            let now = BatteryVerdict.runtimeEstimate(percent: b.percent, watts: w, fullChargeWh: full)
            let atFull = BatteryVerdict.runtimeEstimate(percent: 100, watts: w, fullChargeWh: full)
            let asNew = b.designWh.flatMap { BatteryVerdict.runtimeEstimate(percent: 100, watts: w, fullChargeWh: $0) }
            Divider()
            VStack(alignment: .leading, spacing: 4) {
                Text(b.externalConnected ? L.s("power.est.titleAvg", "Runtime on battery at the average use of {0}", Format.watts(w))
                                         : L.s("power.est.titleNow", "Runtime at the current use of {0}", Format.watts(w)))
                    .font(.caption).foregroundStyle(.secondary)
                HStack(spacing: 24) {
                    if let now { estimate(L.s("power.est.now", "From the charge now"), now) }
                    if let atFull { estimate(L.s("power.est.full", "From a full charge"), atFull) }
                    if let asNew, let atFull {
                        estimate(L.s("power.est.new", "When the battery was new"), asNew,
                                 note: asNew - atFull > 300 ? L.s("power.est.lost", "{0} less today", Format.duration(asNew - atFull)) : nil)
                    }
                }
            }
        }
    }

    private func estimate(_ label: String, _ t: TimeInterval, note: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(Format.duration(t)).font(.headline).monospacedDigit()
            if let note { Text(note).font(.caption2).foregroundStyle(.secondary) }
        }
    }
}

/// Shown on desktop Macs instead of empty battery boxes.
struct NoBatteryPanel: View {
    var body: some View {
        SectionCard {
            HStack(spacing: 12) {
                Image(systemName: "powerplug").font(.title2).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L.s("power.nobatt.title", "No battery: this Mac runs on mains power")).font(.headline)
                    Text(L.s("power.nobatt.text", "Battery cards are not shown. Energy settings, sleep and power use are below."))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(L.s("power.openEnergySettings", "Open Energy settings")) {
                    SettingsPane.open("x-apple.systempreferences:com.apple.Energy-Settings.extension")
                }
            }
        }
    }
}
