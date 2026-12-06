import SwiftUI
import CheckupCore

/// Auxiliary window "fan-control": presets, per-fan target sliders between the fan's minimum and maximum,
/// thermal safety, and a clear read-only state when manual control is not possible.
public struct FanControlWindow: View {
    let value: String?
    @ObservedObject private var fans = FanController.shared
    @State private var fractions: [Int: Double] = [:]

    public init(value: String? = nil) { self.value = value }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            PageHeader(L.s("thermal.window.fan-control", "Fan Control"),
                       subtitle: L.s("thermal.fan.subtitle", "Advanced: macOS normally manages the fans well. Use this to test the fans or to cool down faster."))
            content
            Spacer(minLength: 0)
            Text(L.s("thermal.fan.footer", "Manual control lasts only while Mac Checkup runs. The fans return to automatic when you close this window, choose Automatic, when a test ends, when the Mac wakes from sleep, when Mac Checkup quits, and at the next start if Mac Checkup stopped unexpectedly. Each change asks for an administrator password."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(20)
        .frame(minWidth: 520, minHeight: 420)
        .onDisappear {
            if fans.manual { Task { _ = await fans.restoreAutomatic() } }
        }
    }

    @ViewBuilder private var content: some View {
        if !MachineInfo.current.hasFans && fans.fans.isEmpty {
            SectionCard {
                Text(L.s("thermal.fans.fanless", "This Mac has no fan; it cools passively and slows down when hot.")).foregroundStyle(.secondary)
            }
        } else if fans.fans.isEmpty {
            SectionCard { StateView(.loading(L.s("thermal.fan.reading", "Reading the fans…"))).frame(maxWidth: .infinity) }
        } else {
            if fans.writeRejected || !fans.fans.contains(where: { $0.maxRPM != nil }) {
                SectionCard(alert: .info) {
                    Text(fans.writeRejected ? L.s("thermal.fan.rejected", "This Mac's firmware did not accept manual fan control. The fans stay automatic.")
                                            : L.s("thermal.fan.readonly", "Read-only: this Mac does not report the fan limits, so the fans cannot be controlled by software."))
                }
            }
            SectionCard(L.s("thermal.fan.presets", "Presets")) {
                HStack {
                    ForEach([FanPreset.automatic, .quiet, .balanced, .maximum], id: \.name) { p in
                        Button(p.label) { apply(p) }
                            .disabled(fans.busy || (!fans.canControl && p != .automatic))
                    }
                    if fans.busy { ProgressView().controlSize(.small) }
                }
                Text(L.s("thermal.fan.current", "Now: {0}", fans.manual ? L.s("thermal.fans.manual", "Manual control active") : L.s("thermal.fan.preset.auto", "Automatic")))
                    .font(.caption).foregroundStyle(.secondary)
            }
            SectionCard(L.s("thermal.fan.perfan", "Each fan")) {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(fans.fans) { f in
                        if let lo = f.minRPM, let hi = f.maxRPM, hi > lo {
                            let frac = fractions[f.index] ?? 0.5
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text(L.s("thermal.row.fan", "Fan {0}", f.index + 1))
                                    Spacer()
                                    Text(L.s("thermal.fan.nowtarget", "now {0} · target {1}", SensorUnit.rpm.format(f.rpm),
                                             SensorUnit.rpm.format(FanController.rpm(for: frac, min: lo, max: hi))))
                                        .monospacedDigit().foregroundStyle(.secondary)
                                }
                                Slider(value: Binding(get: { frac }, set: { fractions[f.index] = $0 }), in: 0...1)
                                    .disabled(!fans.canControl || fans.busy)
                            }
                        } else {
                            Text(L.s("thermal.fan.notcontrollable", "Fan {0}: read-only, this fan cannot be controlled by software.", f.index + 1)).foregroundStyle(.secondary)
                        }
                    }
                    Button(L.s("thermal.fan.applycustom", "Apply these speeds")) { apply(.custom(fractions.isEmpty ? Dictionary(uniqueKeysWithValues: fans.fans.map { ($0.index, 0.5) }) : fractions)) }
                        .disabled(!fans.canControl || fans.busy)
                }
            }
            SectionCard(L.s("thermal.fan.safety", "Thermal safety")) {
                HStack {
                    Toggle(L.s("thermal.fan.safety.toggle", "Return to automatic above"), isOn: $fans.safetyEnabled)
                    Stepper(Format.temperature(fans.safetyLimit), value: $fans.safetyLimit, in: 70...105, step: 5).disabled(!fans.safetyEnabled)
                }
                Text(L.s("thermal.fan.safety.text", "When the processor or graphics reaches this temperature, the fans go back to automatic so macOS can cool at full speed. At the critical limit this always happens."))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let m = fans.lastMessage { Text(m).font(.callout).foregroundStyle(.secondary) }
        }
    }

    private func apply(_ preset: FanPreset) {
        if preset != .automatic {
            let details = FanController.helperCalls(for: preset, fans: fans.fans).map { $0.joined(separator: " ") }
            guard Confirm.ask(title: L.s("thermal.fan.confirm.title", "Set the fans to {0}?", preset.label),
                              message: L.s("thermal.fan.confirm.text", "A fan never goes below its minimum speed. Low speeds under heavy load make the Mac hotter; macOS will still protect the chip by slowing it down. macOS asks for an administrator password."),
                              details: details, confirmTitle: L.s("thermal.fan.confirm.apply", "Apply")) else { return }
        }
        Task { _ = await fans.apply(preset: preset) }
    }
}
