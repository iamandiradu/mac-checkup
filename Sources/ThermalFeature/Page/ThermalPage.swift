import SwiftUI
import CheckupCore

/// Entry view of the "thermal" page: Temperatures & Stress.
public struct ThermalPage: View {
    @ObservedObject private var hub = SensorHub.shared
    @ObservedObject private var store = ThermalStore.shared
    @ObservedObject private var stress = StressController.shared
    @ObservedObject private var fans = FanController.shared
    @ObservedObject private var router = AppRouter.shared
    @ObservedObject private var settings = SettingsStore.shared
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var scheme
    @State private var exporting = false

    public init() {}

    public var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    PageHeader(L.s("thermal.title", "Temperatures & Stress"),
                               subtitle: L.s("thermal.subtitle", "Live temperatures, speeds, power and fans, and stress tests that check the Mac computes correctly under full load.")) {
                        headerButtons
                    }
                    if let t = stress.toast { toastView(t) }
                    let access = SensorAccessCard.status(hub.sources, sampled: hub.sampleCount > 1)
                    if access == .unavailable || access == .safeMode { SensorAccessCard(sources: hub.sources, sampled: hub.sampleCount > 1) }
                    if stress.isRunning { StressBanner(stress: stress) }
                    PlanBar(stress: stress).id("stress")
                    if hub.latest == nil {
                        SectionCard { StateView(.loading(L.s("thermal.loading", "Reading the sensors…"))).frame(maxWidth: .infinity, minHeight: 200) }
                    } else if store.showingMyCharts {
                        MyChartsView(store: store)
                    } else {
                        cards
                    }
                    if !stress.isRunning, let r = stress.lastResult { ResultCard(result: r, export: export) }
                    if let f = store.finding { throttleCard(f) }
                    HStack(alignment: .top, spacing: 12) {
                        FanCard(fans: hub.latest?.fans ?? [], hasFans: MachineInfo.current.hasFans || !(hub.latest?.fans.isEmpty ?? true), manual: fans.manual)
                            .frame(maxWidth: .infinity)
                        TopProcessesCard(store: store, testRunning: stress.isRunning).frame(maxWidth: .infinity)
                    }
                    EnergyModeCard(store: EnergyModeStore.shared)
                    SensorTable(store: store, snapshot: hub.latest, badges: cpuBadges).id("sensors")
                    if access != .unavailable && access != .safeMode { SensorAccessCard(sources: hub.sources, sampled: hub.sampleCount > 1) }
                }
                .padding(20)
            }
            .onAppear {
                ThermalStore.shared.start()
                honourTarget(proxy)
            }
            .onChange(of: router.targetToken) { honourTarget(proxy) }
            .onChange(of: router.cancelToken) { if stress.isRunning { stress.stop() } }
            .onChange(of: router.refreshToken) { Task { await EnergyModeStore.shared.load() } }
        }
    }

    private func honourTarget(_ proxy: ScrollViewProxy) {
        guard let t = router.consumeTarget(for: .thermal) else { return }
        if t == "stress" || t == "sensors" { withAnimation { proxy.scrollTo(t, anchor: .top) } }
    }

    // MARK: Header

    @ViewBuilder private var headerButtons: some View {
        Menu {
            ForEach(ChartRange.allCases, id: \.self) { r in
                Button { store.range = r } label: { if store.range == r { Label(r.label, systemImage: "checkmark") } else { Text(r.label) } }
            }
        } label: { Label(store.range.label, systemImage: "clock") }
        .menuStyle(.borderlessButton).fixedSize()
        .help(L.s("thermal.range.tip", "How much time the charts show. Also available with a right-click on the cards."))

        Button {
            settings.update { $0.sensorLogging.toggle() }
        } label: {
            Label(settings.settings.sensorLogging ? L.s("thermal.log.on", "Logging on") : L.s("thermal.log.off", "Log sensors"),
                  systemImage: settings.settings.sensorLogging ? "record.circle.fill" : "record.circle")
        }
        .help(L.s("thermal.log.tip", "Writes the sensor readings to a CSV file in {0}. It also starts by itself while a stress test runs.", AppPaths.logs.path))

        Menu {
            Button(L.s("thermal.more.reset", "Reset Min/Max")) { store.resetMinMax() }
            Button(L.s("thermal.more.pdf", "Export PDF report")) { export(.pdf) }.disabled(exporting)
            Button(L.s("thermal.more.html", "Export HTML report")) { export(.html) }.disabled(exporting)
            Divider()
            chartOptions
            Divider()
            Button(L.s("thermal.log.reveal", "Show sensor logs in Finder")) { NSWorkspace.shared.open(AppPaths.logs) }
            Button(L.s("thermal.fans.control", "Fan control…")) { AppRouter.shared.openWindow(id: "fan-control") }
        } label: { Image(systemName: "ellipsis.circle") }
        .menuStyle(.borderlessButton).fixedSize()
        .help(L.s("thermal.more.tip", "Reset Min/Max · Export report · Chart options"))
    }

    @ViewBuilder private var chartOptions: some View {
        Toggle(L.s("thermal.marks.tests", "Line under the chart: stress test running"), isOn: $store.markTests)
        Toggle(L.s("thermal.marks.throttle", "Line under the chart: throttling"), isOn: $store.markThrottling)
        Picker(L.s("thermal.marks.header", "Stress test on the chart"), selection: $store.marking) {
            ForEach(StressMarking.allCases, id: \.self) { Text($0.label).tag($0) }
        }
        Picker(L.s("thermal.chart.color", "Chart colour"), selection: Binding(get: { settings.settings.chartColorMode },
                                                                               set: { v in settings.update { $0.chartColorMode = v } })) {
            Text(L.s("thermal.chart.color.accent", "Accent")).tag(ChartColorMode.accent)
            Text(L.s("thermal.chart.color.lightblue", "Light blue")).tag(ChartColorMode.lightBlue)
            Text(L.s("thermal.chart.color.gray", "Gray")).tag(ChartColorMode.gray)
        }
        Toggle(L.s("thermal.chart.grid", "Gridlines"), isOn: Binding(get: { settings.settings.chartGridlines },
                                                                    set: { v in settings.update { $0.chartGridlines = v } }))
        Picker(L.s("thermal.range.menu", "Chart range"), selection: $store.range) {
            ForEach(ChartRange.allCases, id: \.self) { Text($0.label).tag($0) }
        }
    }

    private func export(_ kind: ReportExporter.Kind) {
        guard !exporting, let url = ReportExporter.askDestination(name: "StressTest", kind: kind) else { return }
        exporting = true
        let doc = StressReport.document(result: stress.lastResult, session: store.session, periods: stress.testPeriods)
        do {
            try ReportExporter.write(doc, kind: kind, to: url)
            ReportExporter.reveal(url)
        } catch {
            Confirm.inform(title: L.s("thermal.export.failed", "The report could not be saved"), message: error.localizedDescription)
        }
        exporting = false
    }

    // MARK: Cards

    private var cpuBadges: [(String, Severity)] {
        var b: [(String, Severity)] = []
        if let f = store.finding, f.kind == .thermal || f.kind == .fanless { b.append((L.s("thermal.badge.throttle", "THROTTLE"), .warning)) }
        if let p = stress.running, p.kind.usesCPU {
            b.append((p.intensity == .endurance ? L.s("thermal.badge.endurance", "ENDURANCE") : L.s("thermal.badge.stress", "STRESS"), .critical))
        }
        if hub.latest?.lowPowerMode == true { b.append((L.s("thermal.badge.lowpower", "LOW POWER"), .info)) }
        return b
    }

    private var gpuBadges: [(String, Severity)] {
        guard let p = stress.running, p.kind.usesGPU else { return [] }
        return [(p.intensity == .endurance ? L.s("thermal.badge.endurance", "ENDURANCE") : L.s("thermal.badge.stress", "STRESS"), .critical)]
    }

    private func periods(testedBy uses: (StressKind) -> Bool) -> [(DateInterval, Color)] {
        let pal = Palette.current(scheme)
        var out: [(DateInterval, Color)] = []
        if store.markTests && store.marking == .line {
            out += zip(stress.testPeriods, stress.testKinds).filter { uses($0.1) }.map { ($0.0, pal.critical) }
        }
        if store.markThrottling { out += store.throttlePeriods.map { ($0, pal.warning) } }
        return out
    }

    private func chartColor(tested: Bool) -> Color { theme.chart }

    /// Red overlay over the test segments of the curve ("Red curve while the test runs").
    private func tint(tested: (StressKind) -> Bool) -> (periods: [DateInterval], color: Color)? {
        guard store.marking == .tint else { return nil }
        let ps = zip(stress.testPeriods, stress.testKinds).filter { tested($0.1) }.map(\.0)
        return ps.isEmpty ? nil : (ps, Palette.current(scheme).critical)
    }

    private var timeText: String? {
        guard let p = stress.running else { return nil }
        if let left = StressTiming.remaining(elapsed: stress.elapsed, stop: p.stop) {
            return L.s("thermal.run.left", "{0} left", Format.clock(left))
        }
        return L.s("thermal.run.elapsed", "running · {0}", Format.clock(stress.elapsed))
    }

    @ViewBuilder private var cards: some View {
        let n = store.range.rawValue
        let s = hub.latest
        let window = TimeInterval(n)
        let cpuTested = stress.running?.kind.usesCPU ?? false
        let gpuTested = stress.running?.kind.usesGPU ?? false
        let cpuTemps = hub.history(.cpuTemp, last: n)
        let gpuTemps = hub.history(.gpuTemp, last: n)
        let tempFmt: (Double) -> String = { Format.temperature($0) }
        let pctFmt: (Double) -> String = { Format.percent($0) }
        let mhzFmt: (Double) -> String = { Format.frequency(mhz: $0) }
        let hottest = s?.temperatures.filter { [.cpu, .cpuPerformance, .cpuEfficiency].contains($0.group) }.max { $0.celsius < $1.celsius }
        let throttleText = store.finding.map { $0.chip } ?? L.s("thermal.card.nothrottle", "None")
        HStack(alignment: .top, spacing: 12) {
            ComponentCard(title: L.s("thermal.card.cpu", "Processor"), temp: s?.cpuTemp, limits: ThermalLimits.cpu,
                          minMax: SeriesStats(cpuTemps), rangeLabel: store.range.label,
                          charts: [
                            LiveChart(title: L.s("thermal.chart.temp", "Temperature"), value: s?.cpuTemp.map(tempFmt), values: cpuTemps, range: nil,
                                      color: chartColor(tested: cpuTested), hover: tempFmt, periods: periods(testedBy: \.usesCPU), window: window, tint: tint(tested: \.usesCPU)),
                            LiveChart(title: L.s("thermal.chart.load", "Load"), value: s.map { pctFmt($0.cpuLoad) }, values: hub.history(.cpuLoad, last: n),
                                      range: 0...100, color: chartColor(tested: cpuTested), hover: pctFmt, periods: [], window: window, tint: tint(tested: \.usesCPU)),
                            LiveChart(title: L.s("thermal.chart.freq", "Speed (P cores, E cores in gray)"),
                                      value: s?.cluster(.performance).flatMap { $0.activeRatio > 0 ? mhzFmt($0.mhz) : nil },
                                      values: hub.history(.pClusterMHz, last: n), secondary: hub.history(.eClusterMHz, last: n), range: nil,
                                      color: chartColor(tested: cpuTested), hover: mhzFmt, periods: [], window: window, tint: tint(tested: \.usesCPU)),
                          ],
                          progress: cpuTested ? StressTiming.progress(elapsed: stress.elapsed, stop: stress.running!.stop) : nil,
                          timeText: cpuTested ? timeText : nil, badges: cpuBadges) {
                HStack(alignment: .top) {
                    FooterFact(label: L.s("thermal.fact.hottest", "Hottest sensor"), value: hottest.map { "\(Format.temperature($0.celsius)) · \($0.name)" })
                    FooterFact(label: L.s("thermal.fact.power", "Power"), value: s?.cpuPower.map { Format.watts($0) })
                    FooterFact(label: L.s("thermal.fact.throttling", "Throttling"), value: throttleText, severity: store.finding?.severity)
                    FooterFact(label: L.s("thermal.fact.pressure", "Thermal pressure"), value: s.map { ThrottleDetector.pressureName($0.thermalPressure) }, severity: s?.thermalPressure.severity)
                }
            }
            .contextMenu { chartOptions }
            .help(store.finding.map { "\($0.title)\n\($0.explanation)" } ?? "")

            ComponentCard(title: L.s("thermal.card.gpu", "Graphics"), temp: s?.gpuTemp, limits: ThermalLimits.gpu,
                          minMax: SeriesStats(gpuTemps), rangeLabel: store.range.label,
                          charts: [
                            LiveChart(title: L.s("thermal.chart.temp", "Temperature"), value: s?.gpuTemp.map(tempFmt), values: gpuTemps, range: nil,
                                      color: chartColor(tested: gpuTested), hover: tempFmt, periods: periods(testedBy: \.usesGPU), window: window, tint: tint(tested: \.usesGPU)),
                            LiveChart(title: L.s("thermal.chart.load", "Load"), value: s?.gpuLoad.map(pctFmt), values: hub.history(.gpuLoad, last: n),
                                      range: 0...100, color: chartColor(tested: gpuTested), hover: pctFmt, periods: [], window: window, tint: tint(tested: \.usesGPU)),
                            LiveChart(title: L.s("thermal.chart.gpufreq", "Speed"), value: s?.gpuMHz.flatMap { $0 > 0 ? mhzFmt($0) : nil },
                                      values: hub.history(.gpuMHz, last: n), range: nil,
                                      color: chartColor(tested: gpuTested), hover: mhzFmt, periods: [], window: window, tint: tint(tested: \.usesGPU)),
                          ],
                          progress: gpuTested ? StressTiming.progress(elapsed: stress.elapsed, stop: stress.running!.stop) : nil,
                          timeText: gpuTested ? timeText : nil, badges: gpuBadges) {
                HStack(alignment: .top) {
                    FooterFact(label: L.s("thermal.fact.power", "Power"), value: s?.gpuPower.map { Format.watts($0) })
                    FooterFact(label: L.s("thermal.fact.gpumem", "Memory in use by GPU"), value: s?.gpuMemoryBytes.map { Format.bytes($0) })
                    FooterFact(label: L.s("thermal.fact.passes", "Test passes/s"), value: gpuTested ? stress.live.gpuPassesPerSecond.map { Format.number($0, decimals: 1) } : nil)
                    FooterFact(label: L.s("thermal.fact.pressure", "Thermal pressure"), value: s.map { ThrottleDetector.pressureName($0.thermalPressure) }, severity: s?.thermalPressure.severity)
                }
            }
            .contextMenu { chartOptions }
        }
        if s?.cpuTemp == nil && s?.gpuTemp == nil && hub.sampleCount > 2 {
            Text(L.s("thermal.card.notemps", "This Mac does not report chip temperatures to Mac Checkup right now. Load, speed and stress tests still work."))
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    private func throttleCard(_ f: ThrottleFinding) -> some View {
        SectionCard(f.title, alert: f.severity >= .warning ? f.severity : nil) {
            VStack(alignment: .leading, spacing: 4) {
                Text(f.explanation).fixedSize(horizontal: false, vertical: true)
                Text(f.advice).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if let lim = store.pmsetTherm.speedLimit, lim < 100 {
                    Text(L.s("thermal.throttle.pmset", "macOS speed limit: {0} %", lim)).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func toastView(_ t: StressController.Toast) -> some View {
        HStack(alignment: .top) {
            StatusDot(t.severity, size: 10).padding(.top, 4)
            Text(t.text).fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button { stress.toast = nil } label: { Image(systemName: "xmark") }.buttonStyle(.plain)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Palette.current(scheme).color(for: t.severity).opacity(0.12)))
        .task(id: t.id) {
            try? await Task.sleep(nanoseconds: 12_000_000_000)
            if stress.toast?.id == t.id { stress.toast = nil }
        }
    }
}

/// Plan bar: what / intensity / stop after / Start-Stop, plus the sentence that says what the test does.
struct PlanBar: View {
    @ObservedObject var stress: StressController
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shown = stress.running ?? stress.plan
        let locked = stress.isRunning
        SectionCard(L.s("thermal.plan.title", "Stress test")) {
            VStack(alignment: .leading, spacing: 8) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 14) { controls(shown, locked: locked, labels: true) }
                    VStack(alignment: .leading, spacing: 8) { controls(shown, locked: locked, labels: false) }
                }
                Text(shown.sentence).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if locked {
                    Text(L.s("thermal.plan.runninghint", "Test running: the stop time can still be changed.")).font(.caption).foregroundStyle(.tertiary)
                }
            }
        }
    }

    @ViewBuilder private func controls(_ shown: StressPlan, locked: Bool, labels: Bool) -> some View {
        HStack(spacing: 6) {
            if labels { Text(L.s("thermal.plan.what", "Test:")).foregroundStyle(.secondary) }
            Picker("", selection: Binding(get: { shown.kind }, set: { stress.plan.kind = $0 })) {
                ForEach(StressKind.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
        }
        .disabled(locked).help(locked ? L.s("thermal.plan.locked", "Stop the test to change what is tested or the intensity.") : "")
        HStack(spacing: 6) {
            if labels { Text(L.s("thermal.plan.intensity", "Intensity:")).foregroundStyle(.secondary) }
            Picker("", selection: Binding(get: { shown.intensity }, set: { stress.plan.intensity = $0 })) {
                Text(L.s("thermal.plan.intensity.standard", "Standard")).tag(StressIntensity.standard)
                Text(L.s("thermal.plan.intensity.endurance", "Endurance (80 %)")).tag(StressIntensity.endurance)
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
        }
        .disabled(locked).help(locked ? L.s("thermal.plan.locked", "Stop the test to change what is tested or the intensity.") : "")
        HStack(spacing: 6) {
            if labels { Text(L.s("thermal.plan.stopafter", "Stop after:")).foregroundStyle(.secondary) }
            Picker("", selection: Binding(get: { shown.stop }, set: { stress.changeStop($0) })) {
                ForEach(StressStop.choices, id: \.self) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
        }
        Spacer(minLength: 0)
        if locked {
            Button(role: .destructive) { stress.stop() } label: {
                Text(stopLabel).monospacedDigit().frame(minWidth: 120)
            }
            .buttonStyle(.borderedProminent).tint(Palette.current(scheme).critical)
            .keyboardShortcut(".", modifiers: .command)
        } else {
            Button { startConfirmed() } label: { Text(L.s("thermal.plan.start", "Start test")).frame(minWidth: 120) }
                .buttonStyle(.borderedProminent)
        }
    }

    private var stopLabel: String {
        let e = Format.clock(stress.elapsed)
        if let t = stress.total { return L.s("thermal.plan.stopwith", "Stop · {0} / {1}", e, Format.clock(t)) }
        return L.s("thermal.plan.stopelapsed", "Stop · {0}", e)
    }

    private func startConfirmed() {
        let p = stress.plan
        var notes: [String] = []
        if MachineInfo.current.isLaptop && SensorHub.isOnBattery() {
            notes.append(L.s("thermal.start.battery", "The Mac is on battery: the test drains it quickly and macOS may hold the speed back. Connecting the charger gives a more meaningful result."))
        }
        if p.intensity == .endurance || (p.stop.seconds ?? 3600) >= 1800 {
            notes.append(L.s("thermal.start.long", "A long test keeps the Mac hot and the fans loud for a while. You can stop it at any time, and it stops by itself if the chip gets too hot."))
        }
        if !notes.isEmpty {
            guard Confirm.ask(title: L.s("thermal.start.confirm", "Start the {0} stress test?", p.kind.label), message: notes.joined(separator: "\n\n"),
                              confirmTitle: L.s("thermal.plan.start", "Start test")) else { return }
        }
        stress.start(p)
    }
}

/// Running banner with live statistics.
struct StressBanner: View {
    @ObservedObject var stress: StressController

    var body: some View {
        if let p = stress.running {
            let l = stress.live
            SectionCard(title(p), alert: .warning) {
                VStack(alignment: .leading, spacing: 6) {
                    if p.kind == .system || p.kind == .cpuGpu {
                        Text(L.s("thermal.banner.maxload", "Processor and graphics at full load. Watch the temperatures.")).font(.callout)
                    }
                    HStack(alignment: .top) {
                        FooterFact(label: L.s("thermal.banner.elapsed", "Running for"), value: Format.clock(stress.elapsed))
                        FooterFact(label: L.s("thermal.banner.maxcpu", "Max CPU"), value: l.maxCPU.map { Format.temperature($0) }, severity: l.maxCPU.map { ThermalLimits.cpu.severity(for: $0) })
                        FooterFact(label: L.s("thermal.banner.maxgpu", "Max GPU"), value: p.kind.usesGPU ? l.maxGPU.map { Format.temperature($0) } : nil, severity: l.maxGPU.map { ThermalLimits.gpu.severity(for: $0) })
                        FooterFact(label: L.s("thermal.banner.errors", "Calculation errors"), value: String(l.totalErrors), severity: l.totalErrors > 0 ? .critical : nil)
                        FooterFact(label: L.s("thermal.banner.throttled", "Throttled"), value: p.kind.usesCPU ? Format.percent(l.throttledPercent) : nil)
                    }
                    HStack(alignment: .top) {
                        FooterFact(label: L.s("thermal.banner.threads", "CPU test threads"), value: l.cpuThreads > 0 ? "\(l.cpuThreads)" : nil)
                        FooterFact(label: L.s("thermal.banner.passes", "GPU passes/s"), value: l.gpuPassesPerSecond.map { Format.number($0, decimals: 1) })
                        FooterFact(label: L.s("thermal.banner.memory", "Memory under test"), value: l.memoryMB.map { Format.bytes(UInt64($0) << 20) }
                                   ?? (l.memorySkipped ? L.s("thermal.banner.memskipped", "skipped (memory is busy)") : nil))
                        FooterFact(label: L.s("thermal.banner.disk", "Disk reads"), value: l.diskSkipped ? L.s("thermal.banner.diskskipped", "skipped (not enough free space)")
                                   : l.diskReadMBps.map { Format.rate($0 * 1_048_576) })
                        FooterFact(label: L.s("thermal.banner.diskfaults", "Disk problems"), value: p.kind == .system && l.diskFaults > 0 ? "\(l.diskFaults)" : nil, severity: .warning)
                    }
                }
            }
        }
    }

    private func title(_ p: StressPlan) -> String {
        L.s("thermal.banner.title", "{0} stress test running ({1})", p.kind.label, p.intensity.label)
    }
}

/// Result card after a test: verdict, figures, Save PDF.
struct ResultCard: View {
    var result: StressResult
    var export: (ReportExporter.Kind) -> Void

    var body: some View {
        SectionCard(L.s("thermal.result.title", "Last stress test"), subtitle: Format.date(result.started, time: true),
                    alert: result.severity >= .warning ? result.severity : nil, accessory: {
            HStack {
                Button(L.s("thermal.result.pdf", "Save PDF")) { export(.pdf) }
                Button(L.s("thermal.result.html", "Save HTML")) { export(.html) }
            }
        }) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .top) {
                    StatusDot(result.severity, size: 10).padding(.top, 4)
                    Text(result.verdict).fixedSize(horizontal: false, vertical: true)
                }
                HStack(alignment: .top) {
                    FooterFact(label: L.s("thermal.report.test", "Test"), value: "\(result.plan.kind.label) · \(result.plan.intensity.label)")
                    FooterFact(label: L.s("thermal.report.duration", "Duration"), value: Format.duration(result.duration))
                    FooterFact(label: L.s("thermal.banner.maxcpu", "Max CPU"), value: result.maxCPU.map { Format.temperature($0) })
                    FooterFact(label: L.s("thermal.report.avgcpu", "Average CPU"), value: result.avgCPU.map { Format.temperature($0) })
                    FooterFact(label: L.s("thermal.banner.maxgpu", "Max GPU"), value: result.plan.kind.usesGPU ? result.maxGPU.map { Format.temperature($0) } : nil)
                    FooterFact(label: L.s("thermal.banner.errors", "Calculation errors"), value: String(result.integrityErrors), severity: result.integrityErrors > 0 ? .critical : nil)
                    FooterFact(label: L.s("thermal.report.throttling", "Throttling"), value: result.throttleText)
                }
                if let d = result.detail {
                    DisclosureGroup(L.s("thermal.result.detail", "Technical detail")) { Text(d).font(.caption).textSelection(.enabled) }.font(.caption)
                }
            }
        }
    }
}
