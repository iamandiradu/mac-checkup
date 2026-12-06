import SwiftUI
import CheckupCore

/// Whole-Mac power split into measured parts.
struct PowerBreakdown: Equatable, Sendable {
    enum WholeSource: Equatable, Sendable { case smc, battery, sum }
    var whole: Double?
    var wholeSource: WholeSource?
    var cpu: Double?
    var gpu: Double?
    var ane: Double?
    var dram: Double?
    var adapter: Double?
    /// Measured remainder: whole minus the measured parts (display, SSD, Wi-Fi, ports…).
    var rest: Double? {
        guard let w = whole, wholeSource != .sum else { return nil }
        let parts = [cpu, gpu, ane, dram].compactMap { $0 }.reduce(0, +)
        return parts > 0 ? max(0, w - parts) : nil
    }
}

enum PowerNowModel {
    /// Whole-Mac power: SMC PSTR, else battery discharge power, else the sum of measured parts.
    static func breakdown(_ s: SensorSnapshot) -> PowerBreakdown {
        var b = PowerBreakdown(cpu: s.cpuPower, gpu: s.gpuPower, ane: s.anePower, dram: s.dramPower, adapter: s.adapterPower)
        if let w = s.systemPower { b.whole = w; b.wholeSource = .smc }
        else if let bat = s.battery, !bat.externalConnected, let w = bat.watts, w < -0.3 { b.whole = -w; b.wholeSource = .battery }
        else {
            let parts = [s.cpuPower, s.gpuPower, s.anePower, s.dramPower].compactMap { $0 }
            if !parts.isEmpty { b.whole = parts.reduce(0, +); b.wholeSource = .sum }
        }
        return b
    }

    static func wholeMacWatts(_ s: SensorSnapshot) -> Double? { breakdown(s).whole }

    /// History used for the 10-minute chart: system power when measured, else CPU power.
    static func chartKey(_ s: SensorSnapshot?) -> MetricKey { s?.systemPower != nil ? .systemPower : .cpuPower }

    static let assumedHoursPerDay = 8.0
}

struct PowerNowCard: View {
    @ObservedObject private var hub = SensorHub.shared
    @ObservedObject private var store = PowerStore.shared
    @ObservedObject private var settingsStore = SettingsStore.shared
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        SectionCard(L.s("power.now.title", "Power use now"), subtitle: subtitle) {
            if let s = hub.latest {
                let b = PowerNowModel.breakdown(s)
                if let whole = b.whole {
                    content(s, b, whole)
                } else {
                    Text(L.s("power.now.unreadable", "Power use cannot be read on this Mac right now.")).foregroundStyle(.secondary)
                }
            } else {
                StateView(.loading(L.s("core.app.readingSensors", "Reading sensors…")))
            }
        }
    }

    private var subtitle: String? {
        guard let s = hub.latest else { return nil }
        switch PowerNowModel.breakdown(s).wholeSource {
        case .smc: return L.s("power.now.measuredWhole", "Measured for the whole Mac")
        case .battery: return L.s("power.now.measuredBattery", "Measured by the battery: the whole Mac")
        case .sum: return L.s("power.now.measuredParts", "Processor and graphics measured; the rest is not included")
        case nil: return nil
        }
    }

    @ViewBuilder
    private func content(_ s: SensorSnapshot, _ b: PowerBreakdown, _ whole: Double) -> some View {
        let p = Palette.current(scheme)
        VStack(alignment: .leading, spacing: 10) {
            Text(L.s("power.now.headline", "Using now about {0}", Format.watts(whole))).font(.title3.weight(.semibold))
            HStack(alignment: .top, spacing: 24) {
                VStack(alignment: .leading, spacing: 4) {
                    FactRow(L.s("power.now.whole", "Whole Mac"), Format.watts(whole))
                    FactRow(L.s("power.now.cpu", "Processor (CPU)"), b.cpu.map(Format.watts))
                    FactRow(L.s("power.now.gpu", "Graphics (GPU)"), b.gpu.map(Format.watts))
                    FactRow(L.s("power.now.ane", "Neural Engine"), b.ane.flatMap { $0 > 0.01 ? Format.watts($0) : nil })
                    FactRow(L.s("power.now.dram", "Memory"), b.dram.map(Format.watts))
                    FactRow(L.s("power.now.rest", "Rest of the Mac (display, storage, ports)"), b.rest.map(Format.watts))
                    FactRow(L.s("power.now.adapter", "From the power adapter"), b.adapter.flatMap { $0 > 0.5 ? Format.watts($0) : nil })
                }
                .frame(maxWidth: 360)
                VStack(alignment: .leading, spacing: 4) {
                    let key = PowerNowModel.chartKey(s)
                    let hist = hub.history(key, last: 600)
                    Text(key == .systemPower ? L.s("power.now.chart", "Power draw · last 10 min") : L.s("power.now.chartCPU", "Processor power · last 10 min"))
                        .font(.caption).foregroundStyle(.secondary)
                    Sparkline(values: hist, color: p.chartBlue, fill: true, gridlines: false, hoverFormat: { Format.watts($0) })
                        .frame(height: 70)
                    if let st = SeriesStats(hist) {
                        Text(L.s("power.now.minAvgMax", "min {0} · avg {1} · max {2}", Format.watts(st.min), Format.watts(st.average), Format.watts(st.max)))
                            .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    }
                }
            }
            costLine()
        }
    }

    @ViewBuilder
    private func costLine() -> some View {
        let settings = settingsStore.settings
        if let avg = SessionPower.shared.average {
            let measuredHours = PowerTimeline.awakeHoursPerDay(events: store.events)
            let hours = measuredHours ?? PowerNowModel.assumedHoursPerDay
            let kwh = EnergyCost.kWhPerMonth(watts: avg, hoursPerDay: hours)
            let cost = EnergyCost.monthly(watts: avg, hoursPerDay: hours, pricePerKWh: settings.electricityPrice)
            let hoursText = measuredHours != nil
                ? L.s("power.now.hoursMeasured", "{0} h/day", Format.number(hours, decimals: 1))
                : L.s("power.now.hoursAssumed", "{0} h/day (assumed)", Format.number(hours, decimals: 0))
            VStack(alignment: .leading, spacing: 2) {
                Text(L.s("power.now.session", "Average since Mac Checkup started: {0}", Format.watts(avg)))
                Text(L.s("power.now.monthly", "About {0} kWh a month, {1} {2} at {3} {2}/kWh ({4})",
                         Format.number(kwh, decimals: 1), Format.number(cost, decimals: 2), settings.currency,
                         Format.number(settings.electricityPrice, decimals: 2), hoursText))
            }
            .font(.callout).foregroundStyle(.secondary)
            .help(L.s("power.now.formula", "Average power × hours on per day × 30 days × electricity price. Change the price and currency in Settings."))
        }
    }
}
