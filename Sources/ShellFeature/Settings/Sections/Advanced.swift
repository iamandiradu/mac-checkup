import SwiftUI
import CheckupCore

/// Plain-language summary of which sensor sources answer (analog of SMD Win's sensor-driver row).
enum SensorAccess {
    struct Line: Identifiable, Equatable {
        var id: String
        var ok: Bool
        var title: String
        var detail: String
    }

    static func lines(_ s: SensorSources, hasBattery: Bool, hasFans: Bool) -> [Line] {
        var out: [Line] = [
            Line(id: "ioreport", ok: s.ioReport, title: L.s("shell.access.ioreport", "Power and frequency (IOReport)"),
                 detail: s.ioReport ? L.s("shell.access.ioreportOk", "CPU, GPU and Neural Engine power, cluster frequencies.") : L.s("shell.access.ioreportNo", "Not answering on this Mac: power and frequencies are hidden.")),
            Line(id: "hid", ok: s.hidTemperatureSensors > 0, title: L.s("shell.access.hid", "Temperature sensors"),
                 detail: s.hidTemperatureSensors > 0 ? L.s("shell.access.hidOk", "{0} sensors found.", s.hidTemperatureSensors) : L.s("shell.access.hidNo", "No temperature sensor answered.")),
            Line(id: "smc", ok: s.smc, title: L.s("shell.access.smc", "System Management Controller"),
                 detail: s.smc ? L.s("shell.access.smcOk", "Whole-system power and fan speeds.") : L.s("shell.access.smcNo", "Not readable: fan speeds and system power are hidden.")),
        ]
        if hasFans {
            out.append(Line(id: "fans", ok: s.fans > 0, title: L.s("shell.access.fans", "Fans"),
                            detail: s.fans > 0 ? L.s("shell.access.fansOk", "{0} fans.", s.fans) : L.s("shell.access.fansNo", "No fan answered.")))
        }
        if hasBattery {
            out.append(Line(id: "battery", ok: s.battery, title: L.s("shell.access.battery", "Battery"),
                            detail: s.battery ? L.s("shell.access.batteryOk", "Charge, health and power.") : L.s("shell.access.batteryNo", "Battery data could not be read.")))
        }
        return out
    }

    /// Overall LED: critical in safe mode, warning when a source that should exist is missing.
    static func severity(_ s: SensorSources, hasBattery: Bool, hasFans: Bool) -> Severity {
        if s.safeMode { return .warning }
        return lines(s, hasBattery: hasBattery, hasFans: hasFans).allSatisfy(\.ok) ? .ok : .info
    }

    static func summary(_ s: SensorSources, hasBattery: Bool, hasFans: Bool) -> String {
        if s.safeMode { return L.s("shell.access.safe", "Safe mode: only standard macOS readings are used after a crashed start.") }
        let l = lines(s, hasBattery: hasBattery, hasFans: hasFans)
        let ok = l.filter(\.ok).count
        return ok == l.count
            ? L.s("shell.access.allOk", "All sensors work. No driver is needed on a Mac.")
            : L.s("shell.access.some", "{0} of {1} sensor sources work. No driver is needed on a Mac; missing readings are hidden.", ok, l.count)
    }
}

struct AdvancedSection: View {
    @ObservedObject private var store = SettingsStore.shared
    @ObservedObject private var hub = SensorHub.shared
    @ObservedObject private var update = UpdateModel.shared
    @State private var showDetails = false
    @State private var fda = Permissions.hasFullDiskAccess

    var body: some View {
        let s = store.settings
        let src = hub.sources
        let m = MachineInfo.current
        SettingsSectionCard(.advanced, subtitle: L.s("shell.advanced.subtitle", "For technicians. The defaults suit most Macs.")) {
            SettingRow("sensorAccess", symbol: "sensor.tag.radiowaves.forward",
                       subtitle: SensorAccess.summary(src, hasBattery: m.hasBattery, hasFans: m.hasFans)) {
                HStack(spacing: 8) {
                    StatusDot(SensorAccess.severity(src, hasBattery: m.hasBattery, hasFans: m.hasFans), size: 10)
                    Button(L.s("shell.access.details", "Details")) { showDetails.toggle() }
                        .popover(isPresented: $showDetails, arrowEdge: .bottom) {
                            VStack(alignment: .leading, spacing: 8) {
                                ForEach(SensorAccess.lines(src, hasBattery: m.hasBattery, hasFans: m.hasFans)) { l in
                                    HStack(alignment: .top, spacing: 8) {
                                        StatusDot(l.ok ? .ok : .info).padding(.top, 5)
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(l.title).font(.callout.weight(.medium))
                                            Text(l.detail).font(.caption).foregroundStyle(.secondary)
                                        }
                                    }
                                }
                                Text(L.s("shell.access.note", "macOS needs no extra driver for these readings. Mac Checkup reads them without administrator rights."))
                                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(14).frame(width: 340)
                        }
                }
            } below: {
                if src.safeMode {
                    Button(L.s("shell.safe.retry", "Try sensors again")) { StartupNotices.shared.showSafeModeNotice() }
                        .buttonStyle(.accentLink).font(.caption).padding(.leading, 38)
                }
            }

            SettingRow("readRate", symbol: "speedometer",
                       subtitle: rateHint(s.updateSpeed),
                       changed: !SettingsIndex.isDefault(\.updateSpeed, in: s), recommended: s.updateSpeed == .normal,
                       onReset: { store.reset(\.updateSpeed); SensorHub.shared.reschedule() }) {
                ChoiceChips(options: UpdateSpeed.allCases, selection: s.updateSpeed, label: rateLabel) { v in
                    store.update { $0.updateSpeed = v }; SensorHub.shared.reschedule()
                }
            }

            if m.hasBattery {
                SettingRow("reduceOnBattery", symbol: "battery.50percent",
                           subtitle: L.s("shell.advanced.batteryHint", "Uses the Saver rate on battery power and in Low Power Mode."),
                           changed: !SettingsIndex.isDefault(\.reduceOnBattery, in: s),
                           onReset: { store.reset(\.reduceOnBattery); SensorHub.shared.reschedule() }) {
                    Toggle("", isOn: Binding(get: { s.reduceOnBattery }, set: { v in store.update { $0.reduceOnBattery = v }; SensorHub.shared.reschedule() }))
                        .toggleStyle(.switch).labelsHidden()
                }
            }

            SettingRow("searchProvider", symbol: "magnifyingglass",
                       subtitle: L.s("shell.advanced.searchHint", "Used by \"Search online\" buttons. User names, home folders and serial numbers are removed first."),
                       changed: !SettingsIndex.isDefault(\.searchProvider, in: s), onReset: { store.reset(\.searchProvider) }) {
                Picker("", selection: store.binding(\.searchProvider)) {
                    Text("Google").tag(SearchProvider.google)
                    Text("DuckDuckGo").tag(SearchProvider.duckDuckGo)
                }
                .labelsHidden().frame(width: 150)
            }

            SettingRow("privileges", symbol: "lock.shield",
                       subtitle: L.s("shell.advanced.adminHint", "Mac Checkup runs without administrator rights. A few actions ask for your password when needed, and only for that action.")) {
                EmptyView()
            } below: {
                HStack(spacing: 8) {
                    StatusDot(fda ? .ok : .info)
                    Text(fda ? L.s("shell.advanced.fdaOn", "Full Disk Access: allowed")
                             : L.s("shell.advanced.fdaOff", "Full Disk Access: not allowed. Some logs and Time Machine details stay hidden; everything else works."))
                        .font(.caption).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button(L.s("shell.advanced.fdaOpen", "Privacy settings…")) { SettingsPane.open(SettingsPane.fullDiskAccess) }
                        .controlSize(.small)
                }
                .padding(.leading, 38)
            }

            SettingRow("updates", symbol: "arrow.down.circle",
                       subtitle: L.s("shell.update.hint", "Asks GitHub whether a newer version exists. Nothing is downloaded by itself."),
                       changed: !ShellPrefs.autoUpdateCheck.isDefault, onReset: { ShellPrefs.autoUpdateCheck.reset() }) {
                Button(L.s("shell.update.check", "Check for updates")) { update.check() }
                    .disabled(update.checking)
            } below: {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle(L.s("shell.update.auto", "Check automatically once a day"), isOn: ShellPrefs.autoUpdateCheck.binding)
                        .disabled(!UpdateCheck.isConfigured(UpdateCheck.repository))
                    UpdateStatusLine()
                }
                .font(.caption).padding(.leading, 38)
            }
        }
        .onAppear { fda = Permissions.hasFullDiskAccess }
    }

    private func rateLabel(_ u: UpdateSpeed) -> String {
        switch u {
        case .saver: L.s("shell.rate.saver", "3 s · Saver")
        case .normal: L.s("shell.rate.normal", "1 s · Normal")
        case .fast: L.s("shell.rate.fast", "0.5 s · Fast")
        }
    }

    private func rateHint(_ u: UpdateSpeed) -> String {
        switch u {
        case .saver: L.s("shell.rate.saverHint", "Sensors every 3 s, network every 5 s, power every 30 s. Least energy.")
        case .normal: L.s("shell.rate.normalHint", "Sensors every second, network every 2 s, power every 10 s.")
        case .fast: L.s("shell.rate.fastHint", "Sensors every half second. Smoother charts, a little more energy.")
        }
    }
}
