import SwiftUI
import AppKit
import CheckupCore

/// Choices of the Benchmark page that survive navigation and restarts.
@MainActor
final class BenchSelection: ObservableObject {
    static let shared = BenchSelection()
    @Published var tests: Set<BenchTest> {
        didSet { SettingsStore.shared.setValue("benchmark-memory.tests", tests.map(\.rawValue).sorted()) }
    }
    @Published var volumePath: String? {
        didSet { SettingsStore.shared.setValue("benchmark-memory.volume", volumePath) }
    }
    @Published var fullPower: Bool {
        didSet { SettingsStore.shared.setValue("benchmark-memory.fullPower", fullPower) }
    }
    @Published var volumes: [BenchVolume] = []
    @Published var energyPlan: EnergyMode.Plan?
    @Published var energyChecked = false
    /// GPU name and core count (Metal device + IORegistry), read off the main thread.
    @Published var gpu: GraphicsBench.GPUInfo?
    @Published var gpuChecked = false

    private init() {
        let saved: [String] = SettingsStore.shared.value("benchmark-memory.tests", default: BenchTest.allCases.map(\.rawValue))
        let set = Set(saved.compactMap(BenchTest.init(rawValue:)))
        tests = set.isEmpty ? Set(BenchTest.allCases) : set
        volumePath = SettingsStore.shared.value("benchmark-memory.volume", default: String?.none)
        fullPower = SettingsStore.shared.value("benchmark-memory.fullPower", default: false)
    }

    var volume: BenchVolume? { volumes.first { $0.url.path == volumePath } ?? volumes.first }

    func load() {
        Task.detached(priority: .utility) {
            let v = VolumeInfo.benchVolumes()
            let gpu = GraphicsBenchInfoCache.info
            let plan = await EnergyMode.readPlan()
            await MainActor.run {
                let s = BenchSelection.shared
                s.gpu = gpu
                s.gpuChecked = true
                s.volumes = v
                s.energyPlan = plan
                s.energyChecked = true
                PreCheckMonitor.shared.volumeURL = s.volume?.url
            }
        }
    }
}

/// Entry view of the "benchmark" page.
public struct BenchmarkPage: View {
    public init() {}

    @ObservedObject private var runner = BenchmarkRunner.shared
    @ObservedObject private var monitor = PreCheckMonitor.shared
    @ObservedObject private var sel = BenchSelection.shared
    @ObservedObject private var router = AppRouter.shared
    @State private var hovered: BenchTest?
    @State private var copied = false

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                PageHeader(L.s("core.page.benchmark", "Benchmark"),
                           subtitle: L.s("bench.subtitle", "Marks from 1 to 10 for processor, memory, graphics and storage · about 2 minutes")) {
                    startStopButton
                }
                banner
                hero
                if !runner.running { preChecks }
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)], spacing: 14) {
                    ForEach(BenchTest.runOrder, id: \.self) { t in componentCard(t) }
                }
                historyCard
                Text(L.s("bench.estimates", "Marks are first estimates for Apple silicon and are not comparable with SMD Win marks."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(20)
        }
        .onAppear {
            sel.load()
            monitor.refresh()
            _ = router.consumeTarget(for: .benchmark)
        }
        .onChange(of: router.targetToken) { _ = router.consumeTarget(for: .benchmark) }
        .onChange(of: router.cancelToken) { runner.cancel() }
        .onChange(of: router.refreshToken) { sel.load(); monitor.refreshSpace() }
        .onChange(of: sel.volumePath) { monitor.volumeURL = sel.volume?.url }
    }

    // MARK: Start / stop

    @ViewBuilder
    private var startStopButton: some View {
        if runner.running {
            Button(role: .cancel) { runner.cancel() } label: { Label(L.s("bench.stop", "Stop"), systemImage: "stop.fill") }
                .keyboardShortcut(.cancelAction)
                .help(L.s("bench.stop.help", "Esc or Cmd-. stops the test"))
        } else {
            Button { start() } label: { Label(runner.lastRun == nil ? L.s("bench.start", "Start benchmark") : L.s("bench.runAgain", "Run again"), systemImage: "play.fill") }
                .buttonStyle(.borderedProminent)
                .disabled(sel.tests.isEmpty)
        }
    }

    private func start() {
        if monitor.state.onBattery {
            guard Confirm.ask(title: L.s("bench.battery.title", "Run on battery?"),
                              message: L.s("bench.battery.message", "The Mac is on battery: the marks may come out lower and the test uses a lot of power. Plug in the charger for the real marks."),
                              confirmTitle: L.s("bench.battery.run", "Run anyway")) else { return }
        }
        runner.start(tests: sel.tests, volume: sel.volume?.url, highPowerForTest: sel.fullPower && sel.energyPlan != nil)
    }

    // MARK: Banner

    @ViewBuilder
    private var banner: some View {
        if runner.running {
            RunBanner()
        } else if let run = runner.lastRun {
            resultBanner(run)
        } else {
            SectionCard {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "speedometer").font(.title).foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L.s("bench.intro.title", "No benchmark on this Mac yet")).font(.headline)
                        Text(L.s("bench.intro.text", "The test measures how fast this Mac is and gives each part a mark from 1 to 10. Close other apps first: anything running in the background lowers the marks. You can stop it any time with Esc."))
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func resultBanner(_ run: BenchRun) -> some View {
        SectionCard(alert: run.cancelled ? .warning : nil) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    if run.cancelled {
                        Label(L.s("bench.run.stopped", "Test stopped"), systemImage: "stop.circle").font(.headline)
                    } else {
                        Label(L.s("bench.run.finished", "Test finished in {0}", Format.clock(run.duration)), systemImage: "checkmark.circle.fill")
                            .font(.headline).foregroundStyle(.green)
                    }
                    Text(Format.date(run.date, time: true)).font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Button { BenchmarkRunner.copy(run); copied = true; DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copied = false } } label: {
                        Label(copied ? L.s("bench.copied", "Copied") : L.s("bench.copy", "Copy results"), systemImage: copied ? "checkmark" : "doc.on.doc")
                    }
                    if let f = run.recordFile, FileManager.default.fileExists(atPath: f) {
                        Button(L.s("bench.showInFinder", "Show in Finder")) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: f)]) }
                    }
                }
                chips(run)
                if !run.notes.isEmpty {
                    HStack(spacing: 6) {
                        Text(L.s("bench.result.conditions", "Tested in conditions that lower the marks")).font(.callout).foregroundStyle(.orange)
                        ForEach(run.notes, id: \.self) { n in StatusPill(BenchmarkRunner.noteText(n), severity: .warning) }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func chips(_ run: BenchRun) -> some View {
        let items = chipItems(run)
        if !items.isEmpty {
            FlowRow(items: items)
        }
    }

    private func chipItems(_ run: BenchRun) -> [(String, Severity)] {
        var out: [(String, Severity)] = []
        if let t = run.maxCPUTemp { out.append((L.s("bench.chip.cpuTemp", "Processor max {0}", Format.temperature(t)), ThermalLimits.cpu.severity(for: t))) }
        if let t = run.maxGPUTemp { out.append((L.s("bench.chip.gpuTemp", "Graphics max {0}", Format.temperature(t)), ThermalLimits.gpu.severity(for: t))) }
        if let slow = run.thermalSlowdown {
            out.append(slow ? (L.s("bench.chip.slowdown", "The processor slowed down from heat"), .warning) : (L.s("bench.chip.noSlowdown", "No thermal slowdown"), .ok))
        }
        if let peak = run.cpuPeakMHz, let max = run.cpuMaxMHz, max > 0, peak < 0.8 * max {
            out.append((L.s("bench.chip.lowClock", "The processor stayed at {0} of {1} — the processor mark is lower than it can be", Format.frequency(mhz: peak), Format.frequency(mhz: max)), .info))
        }
        if let k = run.raw.cpuSustainedRatio { out.append((L.s("bench.chip.keeps", "Under load it keeps {0} % of its speed", Format.number(k * 100, decimals: 0)), k < 0.8 ? .warning : .ok)) }
        if let e = run.raw.cpuCalcErrors, e > 0 { out.append((L.s("bench.chip.calcErrors", "{0} calculation errors — possible hardware instability", e), .critical)) }
        if let e = run.testErrors[.storage] { out.append((e.hasPrefix("bench.error.space") ? L.s("bench.chip.storageSkipped", "Storage test skipped") : BenchmarkRunner.errorText(e), .info)) }
        if run.testErrors[.graphics] != nil { out.append((L.s("bench.error.graphics", "The graphics test could not run."), .warning)) }
        return out
    }

    // MARK: Hero

    private var hero: some View {
        let run = runner.running ? nil : runner.lastRun
        let marks = runner.running ? Scoring.marks(raw: runner.liveRaw, suspects: [], tests: BenchTest.allCases) : (run?.marks ?? [:])
        return SectionCard {
            HStack(alignment: .center, spacing: 20) {
                DeviceSketch(formFactor: MachineInfo.current.formFactor, marks: marks, active: runner.step?.test,
                             live: runner.step?.live, hovered: $hovered)
                    .frame(minWidth: 380, maxWidth: 520, minHeight: 200, maxHeight: 220)
                VStack(alignment: .leading, spacing: 10) {
                    Text(MachineInfo.current.marketingName ?? MachineInfo.current.chipName).font(.headline)
                    Text("\(MachineInfo.current.chipName) · \(Format.bytes(MachineInfo.current.physicalMemoryBytes))").font(.callout).foregroundStyle(.secondary)
                    if let run, run.general > 0 {
                        let c = Scoring.performanceClass(run.general)
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text(Format.number(run.general, decimals: 1))
                                .font(.system(size: 44, weight: .bold, design: .rounded))
                                .foregroundStyle(Color(hex: Scoring.scaleColorHex(run.general)))
                            VStack(alignment: .leading) {
                                Text(L.s("bench.general", "General mark")).font(.caption).foregroundStyle(.secondary)
                                Text(c.title).font(.title3.weight(.semibold))
                            }
                        }
                        Text(L.s("bench.goodFor", "Good for: {0}", c.goodFor)).font(.callout)
                        ClassBar(mark: run.general)
                        if let prev = BenchmarkHistory.previous(of: run, in: runner.history) {
                            let d = Scoring.round1(run.general - prev.general)
                            Text(L.s("bench.vsPrevious", "{0} compared with the previous run ({1})", (d >= 0 ? "+" : "") + Format.number(d, decimals: 1), Format.date(prev.date)))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    } else if !runner.running {
                        Text(L.s("bench.hero.none", "Run the benchmark to get the marks.")).font(.callout).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    // MARK: Pre-checks

    private var preChecks: some View {
        SectionCard(L.s("bench.pre.title", "Before the test"), subtitle: L.s("bench.pre.sub", "What can make the marks lower than this Mac really is")) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: 10)], spacing: 10) {
                ForEach(PreChecks.evaluate(monitor.state)) { tile in
                    tileView(tile)
                }
                energyTile
            }
        }
    }

    private func tileView(_ t: PreCheckTile) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: t.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(t.ok ? Color.green : Color.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(PreChecks.title(t)).font(.callout.weight(.semibold))
                Text(PreChecks.hint(t)).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if t.id == .lowPower && !t.ok && monitor.state.hasBattery {
                    Button(L.s("bench.pre.batterySettings", "Battery settings")) { SettingsPane.open(SettingsPane.battery) }
                        .buttonStyle(.accentLink).font(.caption)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill((t.ok ? Color.green : Color.orange).opacity(0.08)))
    }

    @ViewBuilder
    private var energyTile: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let p = sel.energyPlan {
                Toggle(isOn: $sel.fullPower) {
                    Text(p.highPower ? L.s("bench.energy.high", "Turn on High Power Mode for the test")
                                     : L.s("bench.energy.low", "Turn off Low Power Mode for the test"))
                        .font(.callout.weight(.semibold))
                }
                .toggleStyle(.switch)
                Text(L.s("bench.energy.hint", "Put back afterwards · asks for an administrator password")).font(.caption).foregroundStyle(.secondary)
            } else if sel.energyChecked {
                Text(L.s("bench.energy.na", "Energy mode")).font(.callout.weight(.semibold))
                Text(L.s("bench.energy.naHint", "Already at full power, or this Mac has no energy mode to raise. Apple silicon has no Turbo switch: the chip boosts on its own."))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.08)))
    }

    // MARK: Component cards

    private func componentCard(_ t: BenchTest) -> some View {
        let run = runner.running ? nil : runner.lastRun
        let raw = runner.running ? runner.liveRaw : (run?.raw ?? RawBenchValues())
        let suspects = Set((run?.suspects ?? []).map(\.field))
        let mark = runner.running ? Scoring.mark(t, raw: raw) : run?.marks[t]
        let weakest = run.flatMap { r in r.marks.count > 1 ? r.marks.min { $0.value < $1.value }?.key : nil }
        let advice: String? = run.flatMap { r in
            Scoring.adviceByTest(marks: r.marks, raw: r.raw, context: r.conditions ?? runner.lastConditions ?? PreCheckState())[t].map(Self.adviceText)
        }
        return SectionCard(t.title, alert: weakest == t ? .warning : (hovered == t ? .info : nil), accessory: {
            HStack(spacing: 8) {
                if let mark {
                    Text(Format.number(mark, decimals: 1)).font(.title2.weight(.bold)).foregroundStyle(Color(hex: Scoring.scaleColorHex(mark)))
                }
                if !runner.running {
                    Toggle("", isOn: Binding(get: { sel.tests.contains(t) }, set: { on in if on { sel.tests.insert(t) } else { sel.tests.remove(t) } }))
                        .toggleStyle(.checkbox).labelsHidden()
                        .help(L.s("bench.include", "Include this test"))
                }
            }
        }) {
            VStack(alignment: .leading, spacing: 6) {
                outcomeLine(t)
                ForEach(Scoring.fields(t), id: \.field) { f in
                    HStack {
                        Text(Scoring.fieldTitle(f.field)).foregroundStyle(.secondary)
                        Spacer()
                        if let v = Scoring.valueText(f.field, raw: raw) {
                            Text(v + (suspects.contains(f.field) ? " ?" : "")).monospacedDigit()
                                .foregroundStyle(suspects.contains(f.field) ? Color.orange : Color.primary)
                                .help(suspects.contains(f.field) ? L.s("bench.suspect.help", "This value cannot be right (a measuring problem, not a slow Mac); it is left out of the mark.") : "")
                            if let m = Scoring.mark(Scoring.scoredValue(f.field, raw: raw), f.scale), !suspects.contains(f.field) {
                                Text(Format.number(m, decimals: 1)).font(.caption.weight(.semibold)).frame(width: 30, alignment: .trailing)
                                    .foregroundStyle(Color(hex: Scoring.scaleColorHex(m)))
                            }
                        }
                    }
                    .font(.callout)
                }
                extra(t, run: run)
                if let advice {
                    Label(advice, systemImage: "lightbulb").font(.callout).fixedSize(horizontal: false, vertical: true)
                }
                if let e = run?.testErrors[t] {
                    Label(BenchmarkRunner.errorText(e), systemImage: "info.circle").font(.callout).foregroundStyle(.secondary)
                }
                Text(t.info).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .onHover { hovered = $0 ? t : (hovered == t ? nil : hovered) }
        .help(t.info)
    }

    @ViewBuilder
    private func outcomeLine(_ t: BenchTest) -> some View {
        if runner.running, let o = runner.outcomes[t] {
            switch o {
            case .pending: Text(L.s("bench.state.pending", "Waiting")).font(.caption).foregroundStyle(.secondary)
            case .running: HStack { ProgressView().controlSize(.small); Text(L.s("bench.state.running", "Testing…")).font(.caption) }
            case .done: Label(L.s("bench.state.done", "Done"), systemImage: "checkmark").font(.caption).foregroundStyle(.green)
            case .stopped: Text(L.s("bench.run.stopped", "Test stopped")).font(.caption)
            case .failed(let e), .skipped(let e): Text(BenchmarkRunner.errorText(e)).font(.caption).foregroundStyle(.secondary)
            }
        } else if runner.running {
            Text(L.s("bench.state.notSelected", "Not selected")).font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func extra(_ t: BenchTest, run: BenchRun?) -> some View {
        switch t {
        case .storage:
            if !runner.running {
                if sel.volumes.isEmpty {
                    Text(sel.energyChecked ? L.s("bench.error.noVolume", "Storage test skipped: no writable volume was found.") : L.s("bench.storage.loading", "Looking for volumes…"))
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Picker(L.s("bench.storage.volume", "Volume to test"), selection: Binding(get: { sel.volume?.url.path ?? "" }, set: { sel.volumePath = $0 })) {
                        ForEach(sel.volumes) { v in
                            Text("\(v.name) · \(v.isInternal ? L.s("bench.storage.internal", "internal") : L.s("bench.storage.external", "external")) · \(L.s("bench.storage.free", "{0} free", Format.bytes(v.freeBytes)))").tag(v.url.path)
                        }
                    }
                    .font(.callout)
                }
            } else if let name = run?.volumeName {
                Text(name).font(.caption).foregroundStyle(.secondary)
            }
        case .graphics:
            if let g = sel.gpu {
                Text(g.cores.map { L.s("bench.gpu.cores", "{0} · {1}-core GPU", g.name, $0) } ?? g.name).font(.caption).foregroundStyle(.secondary)
            } else if !sel.gpuChecked {
                ProgressView().controlSize(.small)
            } else {
                Text(L.s("bench.gpu.none", "No Metal graphics device was found; the graphics test cannot run.")).font(.caption).foregroundStyle(.secondary)
            }
        case .processor:
            Text(L.s("bench.cpu.cores", "{0} performance + {1} efficiency cores", MachineInfo.current.performanceCores, MachineInfo.current.efficiencyCores))
                .font(.caption).foregroundStyle(.secondary)
        case .memory:
            EmptyView()
        }
    }

    static func adviceText(_ key: String) -> String {
        switch key {
        case "bench.advice.cpu.lowPower": return L.s("bench.advice.cpu.lowPower", "Measured in Low Power Mode — turn it off and run again for the real mark.")
        case "bench.advice.cpu.battery": return L.s("bench.advice.cpu.battery", "Measured on battery — plug in the charger and run the test again for the real mark.")
        case "bench.advice.cpu.slowsUnderLoad": return L.s("bench.advice.cpu.slowsUnderLoad", "It slows down under load: check that the vents are clear. On a fanless Mac this is expected in long tasks.")
        case "bench.advice.cpu.limit": return L.s("bench.advice.cpu.limit", "The processor is the limit: fine for web and documents, slow for heavy apps.")
        case "bench.advice.mem.small": return L.s("bench.advice.mem.small", "8 GB or less: macOS and the browser run short with many apps. Memory on this Mac cannot be added — close apps, or consider a model with more memory.")
        case "bench.advice.mem.pressure": return L.s("bench.advice.mem.pressure", "Memory pressure was high during the test; close apps and run it again.")
        case "bench.advice.disk.internalSlow": return L.s("bench.advice.disk.internalSlow", "The internal SSD is slower than expected. Check the Storage page for its health.")
        case "bench.advice.disk.internalFull": return L.s("bench.advice.disk.internalFull", "The internal SSD is slow — it is nearly full. Free some space and run the test again.")
        case "bench.advice.disk.externalSlow": return L.s("bench.advice.disk.externalSlow", "This external drive is slow because of its connection or the drive itself: USB 2 and many USB 3 drives are much slower than Thunderbolt.")
        case "bench.advice.disk.writeSlows": return L.s("bench.advice.disk.writeSlows", "Writing slows down a lot once the drive's cache is full: fine for everyday use, slow for large copies.")
        case "bench.advice.gpu.weak": return L.s("bench.advice.gpu.weak", "Fine for office work and video, weak for games and 3D.")
        default: return key
        }
    }

    // MARK: History

    private var historyCard: some View {
        SectionCard(L.s("bench.history", "Last runs"), subtitle: L.s("bench.history.sub", "The last 10 runs on this Mac")) {
            if runner.history.isEmpty {
                StateView(.empty(L.s("bench.history.empty", "No runs yet.")))
            } else {
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                    GridRow {
                        Text(L.s("bench.history.date", "Date"))
                        Text(L.s("bench.general", "General mark"))
                        ForEach(BenchTest.runOrder, id: \.self) { Text($0.title) }
                        Text(L.s("bench.history.change", "Change"))
                    }
                    .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    ForEach(runner.history) { r in
                        GridRow {
                            Text(Format.date(r.date, time: true) + (r.cancelled ? " · " + L.s("bench.run.stopped", "Test stopped") : ""))
                            Text(r.general > 0 ? Format.number(r.general, decimals: 1) : "")
                                .fontWeight(.semibold).foregroundStyle(Color(hex: Scoring.scaleColorHex(r.general)))
                            ForEach(BenchTest.runOrder, id: \.self) { t in Text(r.marks[t].map { Format.number($0, decimals: 1) } ?? "") }
                            if let p = BenchmarkHistory.previous(of: r, in: runner.history), r.general > 0 {
                                let d = Scoring.round1(r.general - p.general)
                                Text((d >= 0 ? "+" : "") + Format.number(d, decimals: 1)).foregroundStyle(d < -0.3 ? Color.orange : Color.secondary)
                            } else { Text("") }
                        }
                        .font(.callout).monospacedDigit()
                    }
                }
            }
        }
    }
}

/// GPU name / cores read once (MTLCreateSystemDefaultDevice is not free): only touch it off the main thread.
enum GraphicsBenchInfoCache {
    static let info: GraphicsBench.GPUInfo? = GraphicsBench.info()
}

/// Wrapping row of status pills.
struct FlowRow: View {
    let items: [(String, Severity)]
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) { ForEach(Array(items.enumerated()), id: \.offset) { _, i in StatusPill(i.0, severity: i.1) } }
            VStack(alignment: .leading, spacing: 4) { ForEach(Array(items.enumerated()), id: \.offset) { _, i in StatusPill(i.0, severity: i.1) } }
        }
    }
}

/// Running banner: what is tested, the step and sub-step, progress and time left, live sensor values every 250 ms.
struct RunBanner: View {
    @ObservedObject private var runner = BenchmarkRunner.shared

    var body: some View {
        SectionCard(alert: .info) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(stepTitle).font(.headline)
                    Spacer()
                    if let left = runner.timeLeft { Text(L.s("bench.run.left", "About {0} left", Format.clock(left))).font(.callout).foregroundStyle(.secondary) }
                }
                ProgressView(value: runner.progress)
                HStack(spacing: 14) {
                    ForEach(runner.plannedTests, id: \.self) { t in
                        HStack(spacing: 4) {
                            Image(systemName: icon(runner.outcomes[t])).foregroundStyle(runner.step?.test == t ? Color.orange : .secondary)
                            Text(t.title).font(.callout.weight(runner.step?.test == t ? .semibold : .regular))
                        }
                    }
                }
                TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                    liveLine
                }
                Text(L.s("bench.run.note", "Do not use the Mac while it runs · Esc stops the test")).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var stepTitle: String {
        guard let s = runner.step else { return L.s("bench.run.preparing", "Preparing…") }
        switch s.phase {
        case .preparing: return L.s("bench.run.preparing", "Preparing…")
        case .cooling: return L.s("bench.run.cooling", "Cooling down before the graphics test") + (s.live.map { " · " + $0 } ?? "")
        case .cleaning: return L.s("bench.run.finishing", "Finishing…")
        case .measuring:
            let sub = Self.subTitle(s.subKey)
            let base = (s.test?.title ?? "") + " · " + (s.subCount > 0 ? L.s("bench.run.sub", "{0} ({1} of {2})", sub, s.subIndex, s.subCount) : sub)
            return base
        }
    }

    static func subTitle(_ key: String) -> String {
        switch key {
        case "bench.sub.cpuSingle": return L.s("bench.sub.cpuSingle", "One core")
        case "bench.sub.cpuMulti": return L.s("bench.sub.cpuMulti", "All cores")
        case "bench.sub.compress": return L.s("bench.sub.compress", "Compression")
        case "bench.sub.sustained": return L.s("bench.sub.sustained", "Speed under load")
        case "bench.sub.bandwidth": return L.s("bench.sub.bandwidth", "Read speed")
        case "bench.sub.latency": return L.s("bench.sub.latency", "Latency")
        case "bench.sub.render": return L.s("bench.sub.render", "3D render")
        case "bench.sub.compute": return L.s("bench.sub.compute", "Compute")
        case "bench.sub.gpuMemory": return L.s("bench.sub.gpuMemory", "Graphics memory")
        case "bench.sub.seqWrite": return L.s("bench.sub.seqWrite", "Sequential write")
        case "bench.sub.seqRead": return L.s("bench.sub.seqRead", "Sequential read")
        case "bench.sub.rand4k": return L.s("bench.sub.rand4k", "4K random")
        default: return ""
        }
    }

    private func icon(_ o: BenchmarkRunner.Outcome?) -> String {
        switch o {
        case .done: return "checkmark.circle.fill"
        case .running: return "circle.dotted"
        case .failed, .skipped: return "minus.circle"
        case .stopped: return "stop.circle"
        default: return "circle"
        }
    }

    @ViewBuilder
    private var liveLine: some View {
        let s = SensorHub.shared.latest
        HStack(spacing: 14) {
            if let v = runner.step?.live, runner.step?.phase == .measuring { Text(L.s("bench.run.value", "Value {0}", v)).monospacedDigit() }
            if let t = s?.cpuTemp { Text(L.s("bench.run.cpuTemp", "Processor {0}", Format.temperature(t))) }
            if let p = s?.cluster(.performance), p.mhz > 0 { Text(Format.frequency(mhz: p.mhz)) }
            if let w = s?.cpuPower { Text(Format.watts(w)) }
            if let t = s?.gpuTemp { Text(L.s("bench.run.gpuTemp", "Graphics {0}", Format.temperature(t))) }
            if let l = s?.cpuLoad { Text(L.s("bench.run.load", "Load {0}", Format.percent(l))) }
        }
        .font(.callout).foregroundStyle(.secondary)
    }
}
