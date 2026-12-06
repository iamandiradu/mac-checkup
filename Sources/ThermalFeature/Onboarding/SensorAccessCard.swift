import SwiftUI
import CheckupCore

/// Sensor source status (IOReport / HID / SMC), "sensors unavailable — retry" and the safe-start explanation.
/// macOS needs no sensor driver, so SMD Win's PawnIO install flow becomes this status card.
struct SensorAccessCard: View {
    var sources: SensorSources
    var sampled: Bool
    @State private var retried = false

    enum Status: Equatable { case active, safeMode, unavailable, partial }

    /// Pure classification.
    static func status(_ s: SensorSources, sampled: Bool) -> Status {
        status(safeMode: s.safeMode, hidSensors: s.hidTemperatureSensors, ioReport: s.ioReport, smc: s.smc, sampled: sampled)
    }

    static func status(safeMode: Bool, hidSensors: Int, ioReport: Bool, smc: Bool, sampled: Bool) -> Status {
        if safeMode { return .safeMode }
        guard sampled else { return .active }
        if hidSensors == 0 && !ioReport && !smc { return .unavailable }
        if hidSensors == 0 || !ioReport || !smc { return .partial }
        return .active
    }

    var body: some View {
        let st = Self.status(sources, sampled: sampled)
        SectionCard(L.s("thermal.access.title", "Sensor access"), alert: st == .unavailable || st == .safeMode ? .warning : nil) {
            VStack(alignment: .leading, spacing: 6) {
                switch st {
                case .safeMode:
                    Text(L.s("thermal.access.safe", "Sensors started in safe mode: the previous start stopped while reading the chip's sensors, so only standard macOS readings (load, memory, battery) are used. Temperatures, frequencies and fans are hidden.")).fixedSize(horizontal: false, vertical: true)
                    retryButton
                case .unavailable:
                    Text(L.s("thermal.access.unavailable", "Sensors unavailable: macOS did not answer the temperature, power and fan requests. Stress tests still work; their results then show load only.")).fixedSize(horizontal: false, vertical: true)
                    retryButton
                case .active, .partial:
                    Text(L.s("thermal.access.active", "Sensors active: {0} temperature sensors, {1} fans.", sources.hidTemperatureSensors, sources.fans))
                    HStack(spacing: 14) {
                        source(L.s("thermal.access.hid", "Temperatures"), sources.hidTemperatureSensors > 0)
                        source(L.s("thermal.access.ioreport", "Power and frequency"), sources.ioReport)
                        source(L.s("thermal.access.smc", "Fans and SMC"), sources.smc)
                    }
                    .font(.caption)
                    if st == .partial {
                        Text(L.s("thermal.access.partial", "Some readings are not available on this Mac; their rows are hidden.")).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Text(L.s("thermal.access.helper", "No driver is needed on macOS. Fan control and energy mode changes ask for an administrator password each time; nothing stays installed."))
                    .font(.caption).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func source(_ name: String, _ ok: Bool) -> some View {
        HStack(spacing: 4) { StatusDot(ok ? .ok : .notTested); Text(name) }
    }

    @ViewBuilder private var retryButton: some View {
        if retried {
            Text(L.s("thermal.access.retried", "Sensors will be tried again at the next start. Quit and reopen Mac Checkup.")).font(.callout).foregroundStyle(.secondary)
        } else {
            Button(L.s("thermal.access.retry", "Try sensors again")) {
                SensorStartGuard.reset()
                retried = true
            }
        }
    }
}
