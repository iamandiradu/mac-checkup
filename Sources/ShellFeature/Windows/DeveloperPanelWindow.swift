import SwiftUI
import AppKit
import CheckupCore

/// Developer panel state (survives tab switches).
final class DeveloperModel: ObservableObject {
    static let shared = DeveloperModel()
    @Published var channels: LoadState<[String]>?
    @Published var smc: LoadState<[String]>?
    @Published var selfTest: LoadState<[SelfTestItem]>?
    @Published var hardwareReport: String?
    @Published var pageRun: String?
    @Published var pageResult: URL?
    @Published var logTail: [String] = []

    func loadChannels() {
        channels = .loading
        Task.detached(priority: .utility) {
            let list = IOReportSampler.allChannelNames().map { "\($0.group) / \($0.subgroup) / \($0.channel)\($0.unit.isEmpty ? "" : " [\($0.unit)]")" }
            await MainActor.run { self.channels = list.isEmpty ? .empty("IOReport returned no channels on this Mac.") : .loaded(list) }
        }
    }

    func loadSMC() {
        smc = .loading
        Task.detached(priority: .utility) {
            let dump = SensorHub.shared.smcDump().map { "\($0.key)  \($0.type)  \($0.value.map { String(format: "%.3f", $0) } ?? "")" }
            await MainActor.run { self.smc = dump.isEmpty ? .empty("The SMC is not readable on this Mac.") : .loaded(dump) }
        }
    }

    func runSelfTest() {
        selfTest = .loading
        Task {
            let items = await SelfTest.run()
            await MainActor.run { self.selfTest = .loaded(items) }
        }
    }

    func buildHardwareReport() {
        hardwareReport = nil
        Task {
            let text = await UnknownHardwareReport.build()
            await MainActor.run { self.hardwareReport = text }
        }
    }

    @MainActor
    func runPages() {
        guard pageRun == nil else { return }
        pageRun = ""
        pageResult = nil
        Task { @MainActor in
            let url = await PageSnapshots.run { self.pageRun = $0 }
            self.pageRun = nil
            self.pageResult = url
        }
    }

    func refreshLog() { logTail = AppLog.recentLines(200) }
}

/// Auxiliary window "developer" (opened by Option-click or triple-click on the logo in About).
public struct DeveloperPanelWindow: View {
    let value: String?
    @State private var tab = "status"
    public init(value: String? = nil) { self.value = value }

    public var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $tab) {
                Text(L.s("shell.dev.status", "Status")).tag("status")
                Text(L.s("shell.dev.sensors", "Sensors")).tag("sensors")
                Text(L.s("shell.dev.selfTest", "Self-test")).tag("selftest")
                Text(L.s("shell.dev.registry", "Modules")).tag("registry")
                Text(L.s("shell.dev.languages", "Languages")).tag("languages")
                Text(L.s("shell.dev.tools", "Tools")).tag("tools")
                Text(L.s("shell.dev.design", "Design")).tag("design")
            }
            .pickerStyle(.segmented).labelsHidden().padding(12)
            Divider()
            ScrollView {
                Group {
                    switch tab {
                    case "sensors": DevSensorsTab()
                    case "selftest": DevSelfTestTab()
                    case "registry": DevRegistryTab()
                    case "languages": DevLanguagesTab()
                    case "tools": DevToolsTab()
                    case "design": DevDesignTab()
                    default: DevStatusTab()
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
            }
        }
        .frame(minWidth: 720, minHeight: 520)
        .onAppear { if let v = value { tab = v } }
    }
}

private struct Mono: View {
    let lines: [String]
    var body: some View {
        Text(lines.joined(separator: "\n")).font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private func copyButton(_ text: @escaping () -> String) -> some View {
    Button(L.s("shell.dev.copy", "Copy")) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text(), forType: .string)
    }
}

struct DevStatusTab: View {
    @ObservedObject private var hub = SensorHub.shared
    @ObservedObject private var store = SettingsStore.shared
    @ObservedObject private var model = DeveloperModel.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionCard(L.s("shell.dev.app", "App")) {
                Mono(lines: [
                    "Version \(AppVersion.display)  bundled: \(AppVersion.isBundled)",
                    "Data: \(AppPaths.dataRoot.path)\(AppPaths.isPortable ? "  (portable)" : "")",
                    "Model: \(MachineInfo.current.modelIdentifier)  \(MachineInfo.current.chipName)  P\(MachineInfo.current.performanceCores)+E\(MachineInfo.current.efficiencyCores)",
                    "Sensor logger: \(SensorLogger.shared.isRunning)  sharing: \(SensorSharing.shared.isRunning)  widget: \(ShellRuntime.shared.widget.isVisible)  menu bar metrics: \(ShellRuntime.shared.menuBar.isShowingMetrics)",
                    "Main-thread stalls: \(StallWatchdog.shared.stallCount), longest \(Int(StallWatchdog.shared.longest * 1000)) ms",
                    "Swallowed errors: " + AppLog.swallowedSummary.map { "\($0.key)×\($0.value)" }.sorted().joined(separator: ", "),
                ])
            }
            SectionCard(L.s("shell.dev.sources", "Sensor sources")) {
                let s = hub.sources
                Mono(lines: ["IOReport \(s.ioReport)  HID sensors \(s.hidTemperatureSensors)  SMC \(s.smc)  fans \(s.fans)  battery \(s.battery)  safe mode \(s.safeMode)",
                             "Samples taken: \(hub.sampleCount)"])
            }
            SectionCard(L.s("shell.dev.snapshot", "Latest snapshot")) {
                if let s = hub.latest { Mono(lines: DevDump.snapshot(s)) } else { StateView(.loading(nil)) }
            }
            SectionCard(L.s("shell.dev.settings", "Settings"), accessory: { copyButton { DevDump.settingsJSON(store.settings) } }) {
                Mono(lines: [DevDump.settingsJSON(store.settings)])
            }
            SectionCard(L.s("shell.dev.logTail", "Log (last lines)"), accessory: {
                HStack { Button(L.s("shell.dev.refresh", "Refresh")) { model.refreshLog() }; Button(L.s("shell.log.open", "Open log")) { NSWorkspace.shared.open(AppLog.currentLogURL) } }
            }) {
                Mono(lines: model.logTail.suffix(80))
            }
        }
        .onAppear { model.refreshLog() }
    }
}

enum DevDump {
    static func snapshot(_ s: SensorSnapshot) -> [String] {
        var l = ["time \(s.time)  cpu \(String(format: "%.1f", s.cpuLoad))%  E \(s.eClusterLoad.map { String(format: "%.1f", $0) } ?? "-")  P \(s.pClusterLoad.map { String(format: "%.1f", $0) } ?? "-")",
                 "cpuTemp \(s.cpuTemp.map { String(format: "%.1f", $0) } ?? "-")  gpuTemp \(s.gpuTemp.map { String(format: "%.1f", $0) } ?? "-")  ssdTemp \(s.ssdTemp.map { String(format: "%.1f", $0) } ?? "-")",
                 "power cpu \(s.cpuPower.map { String(format: "%.2f", $0) } ?? "-")  gpu \(s.gpuPower.map { String(format: "%.2f", $0) } ?? "-")  ane \(s.anePower.map { String(format: "%.2f", $0) } ?? "-")  system \(s.systemPower.map { String(format: "%.2f", $0) } ?? "-")",
                 "gpu \(s.gpuLoad.map { String(format: "%.0f", $0) } ?? "-")% \(s.gpuMHz.map { String(format: "%.0f", $0) } ?? "-") MHz  memory \(String(format: "%.1f", s.memory.usedPercent))% pressure \(s.memory.pressure)  thermal \(s.thermalPressure)  lowPower \(s.lowPowerMode)  onBattery \(s.onBattery)"]
        for c in s.clusters { l.append("cluster \(c.kind.rawValue) \(Int(c.mhz)) MHz active \(String(format: "%.2f", c.activeRatio)) max \(Int(c.maxMHz))") }
        for f in s.fans { l.append("fan \(f.index) \(Int(f.rpm)) rpm (\(f.minRPM.map { "\(Int($0))" } ?? "-")…\(f.maxRPM.map { "\(Int($0))" } ?? "-"))") }
        if let b = s.battery { l.append("battery \(b.percent)% \(b.watts.map { String(format: "%.2f W", $0) } ?? "") cycles \(b.cycleCount.map(String.init) ?? "-") health \(b.healthPercent.map { String(format: "%.1f", $0) } ?? "-")") }
        for t in s.temperatures.sorted(by: { $0.name < $1.name }) { l.append("temp \(t.group.rawValue) \(t.name) \(String(format: "%.1f", t.celsius))") }
        return l
    }

    static func settingsJSON(_ s: AppSettings) -> String {
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]; enc.dateEncodingStrategy = .iso8601
        return (try? enc.encode(s)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
    }
}

struct DevSensorsTab: View {
    @ObservedObject private var model = DeveloperModel.shared
    @ObservedObject private var hub = SensorHub.shared
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionCard(L.s("shell.dev.hid", "HID temperature sensors")) {
                Mono(lines: (hub.latest?.temperatures ?? []).sorted { $0.name < $1.name }.map { "\($0.name)  →  \($0.group.rawValue)  \(String(format: "%.1f", $0.celsius)) °C" })
            }
            SectionCard(L.s("shell.dev.channels", "IOReport channels"), accessory: {
                HStack {
                    Button(L.s("shell.dev.load", "Load")) { model.loadChannels() }
                    if case .loaded(let l)? = model.channels { copyButton { l.joined(separator: "\n") } }
                }
            }) {
                if let st = model.channels { LoadStateBody(state: st) { Mono(lines: $0) } }
            }
            SectionCard(L.s("shell.dev.smc", "SMC keys"), accessory: {
                HStack {
                    Button(L.s("shell.dev.load", "Load")) { model.loadSMC() }
                    if case .loaded(let l)? = model.smc { copyButton { l.joined(separator: "\n") } }
                }
            }) {
                if let st = model.smc { LoadStateBody(state: st) { Mono(lines: $0) } }
            }
            SectionCard(L.s("shell.dev.unknownHw", "Unknown-hardware report"), subtitle: L.s("shell.dev.unknownHwHint", "Sensor names and tables that help support new chips. No serial number is included."), accessory: {
                HStack {
                    Button(L.s("shell.dev.build", "Build")) { model.buildHardwareReport() }
                    if let t = model.hardwareReport {
                        copyButton { t }
                        Button(L.s("shell.dev.save", "Save")) {
                            if let url = try? UnknownHardwareReport.save(t) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                        }
                    }
                }
            }) {
                if let t = model.hardwareReport { Mono(lines: [t]) }
            }
        }
    }
}

struct DevSelfTestTab: View {
    @ObservedObject private var model = DeveloperModel.shared
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionCard(L.s("shell.dev.quick", "Quick self-test"), accessory: {
                HStack {
                    Button(L.s("shell.dev.run", "Run")) { model.runSelfTest() }
                    if case .loaded(let items)? = model.selfTest { copyButton { SelfTest.text(items) } }
                }
            }) {
                if let st = model.selfTest {
                    LoadStateBody(state: st) { items in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack { StatusPill(SelfTest.label(SelfTest.summary(items)), severity: SelfTest.summary(items)) }
                            ForEach(items) { i in
                                HStack(alignment: .top) {
                                    StatusDot(i.severity).padding(.top, 5)
                                    Text(i.title).frame(width: 200, alignment: .leading)
                                    Text(i.detail).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                                }
                            }
                        }
                    }
                } else {
                    Text(L.s("shell.dev.quickHint", "Checks the data folder, settings, sensors, modules, language packs and the command runner.")).font(.caption).foregroundStyle(.secondary)
                }
            }
            SectionCard(L.s("shell.dev.pages", "Page snapshots"), subtitle: L.s("shell.dev.pagesHint", "Renders every page to an image, measures render time and saves a ZIP with report.html."), accessory: {
                Button(L.s("shell.dev.run", "Run")) { model.runPages() }.disabled(model.pageRun != nil)
            }) {
                if let p = model.pageRun {
                    HStack { ProgressView().controlSize(.small); Text(p.isEmpty ? L.s("shell.dev.starting", "Starting…") : p) }
                } else if let url = model.pageResult {
                    HStack {
                        Text(url.lastPathComponent).font(.caption.monospaced())
                        Button(L.s("shell.common.showInFinder", "Show in Finder")) { NSWorkspace.shared.activateFileViewerSelecting([url]) }.buttonStyle(.accentLink)
                    }
                }
            }
        }
    }
}

struct DevRegistryTab: View {
    var body: some View {
        let reg = ModuleRegistry.shared
        VStack(alignment: .leading, spacing: 14) {
            ForEach(reg.modules) { m in
                SectionCard(m.id) {
                    Mono(lines: [
                        "pages: " + m.pages.map { "\($0.id.rawValue)(\($0.group), \($0.order))" }.joined(separator: ", "),
                        "windows: " + m.windows.map(\.id).joined(separator: ", "),
                        "toolbar: " + m.toolbar.map { "\($0.id)(\($0.order))" }.joined(separator: ", "),
                        "health checks: " + m.healthChecks.map(\.id).joined(separator: ", "),
                        "diagnostics: " + m.diagnostics.map(\.id).joined(separator: ", "),
                        "report sections: \(m.reportSections != nil)  onLaunch: \(m.onLaunch != nil)  helper: \(m.helperMain != nil)",
                    ])
                }
            }
        }
    }
}

struct DevLanguagesTab: View {
    @ObservedObject private var language = LanguageStore.shared
    var body: some View {
        let en = language.keys(for: "en")
        VStack(alignment: .leading, spacing: 14) {
            ForEach(language.available, id: \.code) { l in
                let keys = language.keys(for: l.code)
                let missing = en.subtracting(keys).sorted()
                let mismatched = en.filter { k in
                    guard let a = language.rawText(k, language: "en"), let b = language.rawText(k, language: l.code) else { return false }
                    return L.placeholders(in: a) != L.placeholders(in: b)
                }.sorted()
                SectionCard("\(l.name) (\(l.code))", subtitle: L.s("shell.dev.langSummary", "{0} texts, {1} missing, {2} placeholder mismatches", keys.count, missing.count, mismatched.count)) {
                    if !missing.isEmpty || !mismatched.isEmpty {
                        Mono(lines: missing.prefix(60).map { "missing: \($0)" } + mismatched.prefix(30).map { "placeholders: \($0)" })
                    }
                }
            }
        }
    }
}

struct DevToolsTab: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionCard(L.s("shell.dev.alerts", "Alerts"), subtitle: L.s("shell.dev.alertsHint", "For testing only: these post notifications without any real problem.")) {
                HStack {
                    Button(L.s("shell.alerts.test", "Send a test notification")) {
                        NotificationHub.shared.post(AppNotification(kind: .general, severity: .info, title: L.s("shell.alerts.testTitle", "Mac Checkup notifications work"),
                                                                    body: L.s("shell.alerts.testBody", "This is how an alert will look.")), force: true)
                    }
                    Button(L.s("shell.dev.simTemp", "Simulate CPU temperature alert")) {
                        NotificationHub.shared.post(AppNotification(kind: .cpuTemperature, severity: .warning, title: "[Test] CPU temperature high",
                                                                    body: "Simulated from the Developer panel: \(Format.temperature(ThermalLimits.cpu.critical + 1)).", page: .thermal), force: true)
                    }
                    Button(L.s("shell.dev.simThrottle", "Simulate slowdown alert")) {
                        NotificationHub.shared.post(AppNotification(kind: .thermalThrottling, severity: .critical, title: "[Test] Mac is slowing down to cool",
                                                                    body: "Simulated thermal pressure: critical.", page: .thermal), force: true)
                    }
                }
            }
            SectionCard(L.s("shell.dev.folders", "Folders")) {
                HStack {
                    Button(L.s("shell.dev.dataFolder", "Data folder")) { NSWorkspace.shared.open(AppPaths.dataRoot) }
                    Button(L.s("shell.dev.logFolder", "Logs")) { NSWorkspace.shared.open(AppPaths.logs) }
                    Button(L.s("shell.dev.welcome", "Show first-start notice")) { AppRouter.shared.openWindow(id: "welcome") }
                    Button(L.s("shell.dev.safeNotice", "Show safe-mode notice")) { StartupNotices.shared.showSafeModeNotice() }
                }
            }
        }
    }
}

/// Design gallery (SMD Win's "Design" tab): every shared visual building block in each state, in the current
/// theme, so changes to colours, gauges and state views can be checked at a glance.
struct DevDesignTab: View {
    @Environment(\.colorScheme) private var scheme
    private let severities: [Severity] = [.notTested, .ok, .info, .warning, .critical]
    private static let wave: [Double?] = (0..<90).map { (i: Int) -> Double? in
        if i % 37 == 20 { return nil }
        let x: Double = Double(i) / 9
        return 50 + 30 * sin(x)
    }

    var body: some View {
        let p = Palette.current(scheme)
        VStack(alignment: .leading, spacing: 14) {
            SectionCard(L.s("shell.dev.designColours", "Colours")) {
                HStack(spacing: 10) {
                    ForEach(Array(DevDesignTab.swatches(p).enumerated()), id: \.offset) { _, sw in
                        VStack(spacing: 4) {
                            RoundedRectangle(cornerRadius: 6).fill(sw.1).frame(width: 54, height: 34)
                                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(p.cardBorder))
                            Text(sw.0).font(.caption2.monospaced()).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            SectionCard(L.s("shell.dev.designStatus", "Status marks")) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 10) { ForEach(severities, id: \.self) { StatusPill(DevDesignTab.name($0), severity: $0) } }
                    HStack(spacing: 14) { ForEach(severities, id: \.self) { StatusDot($0, size: 10) } }
                }
            }
            SectionCard(L.s("shell.dev.designGauges", "Gauges and bars")) {
                HStack(alignment: .top, spacing: 14) {
                    ForEach([0.0, 0.35, 0.7, 0.92, 1.0], id: \.self) { f in
                        DialGauge(fraction: f, label: "\(Int(f * 100))%", severity: f >= 0.9 ? (f >= 1 ? .critical : .warning) : nil)
                            .frame(width: 70, height: 70)
                    }
                }
                VStack(alignment: .leading, spacing: 6) {
                    BlockBar(fraction: 0.3)
                    BlockBar(fraction: 0.75, color: p.warning)
                    BlockBar(fraction: 1, blocks: 20, color: p.critical)
                }
                .frame(width: 300)
            }
            SectionCard(L.s("shell.dev.designCharts", "Charts")) {
                HStack(spacing: 14) {
                    Sparkline(values: DevDesignTab.wave, fill: true).frame(width: 220, height: 40)
                    Sparkline(values: DevDesignTab.wave, color: p.warning, fill: false, gridlines: true).frame(width: 220, height: 40)
                }
            }
            SectionCard(L.s("shell.dev.designStates", "Page states")) {
                HStack(alignment: .top, spacing: 10) {
                    StateView(.loading(L.s("shell.common.readingSensors", "Reading sensors…"))).frame(maxWidth: .infinity)
                    StateView(.empty("No kernel panics in the last 30 days.")).frame(maxWidth: .infinity)
                    StateView(.failed("The command did not answer in time.")).frame(maxWidth: .infinity)
                    StateView(.noPermission(hint: "Full Disk Access is needed to read this log.", action: .url(SettingsPane.fullDiskAccess))).frame(maxWidth: .infinity)
                }
                ProblemList([
                    Problem(id: "a", severity: .critical, title: "Example critical finding", explanation: "What it means and what to do."),
                    Problem(id: "b", severity: .warning, title: "Example warning", explanation: "A plain-language explanation."),
                ], allGoodText: "Everything looks good.")
                ProblemList([], allGoodText: "Everything looks good.")
            }
            SectionCard(L.s("shell.dev.designSymbols", "Menu bar and widget symbols")) {
                HStack(spacing: 14) {
                    ForEach(MenuBarMetric.allCases, id: \.self) { m in
                        VStack(spacing: 4) {
                            Image(systemName: m.symbol).font(.title3)
                            Text(m.shortTitle).font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }

    static func swatches(_ p: Palette) -> [(String, Color)] {
        [("ok", p.ok), ("info", p.info), ("warning", p.warning), ("critical", p.critical), ("muted", p.muted),
         ("card", p.cardBackground), ("chart", p.chartBlue), ("chart 2", p.chartLightBlue), ("gray", p.chartGray)]
    }

    static func name(_ s: Severity) -> String {
        switch s { case .notTested: "notTested"; case .ok: "ok"; case .info: "info"; case .warning: "warning"; case .critical: "critical" }
    }
}
