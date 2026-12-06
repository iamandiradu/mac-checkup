import SwiftUI
import AppKit
import CheckupCore

/// Entry view of the "memory" page: live usage, unified memory, configuration checks, top processes, memory test,
/// Apple Diagnostics guidance.
public struct MemoryPage: View {
    public init() {}

    @ObservedObject private var hub = SensorHub.shared
    @ObservedObject private var store = MemoryStore.shared
    @ObservedObject private var tester = MemoryTestRunner.shared
    @ObservedObject private var router = AppRouter.shared

    public var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    PageHeader(L.s("core.page.memory", "Memory"),
                               subtitle: L.s("bench.mem.subtitle", "How memory is used now, what this Mac has, and a memory test")) {
                        Button { store.reload() } label: { Label(L.s("core.app.refresh", "Refresh"), systemImage: "arrow.clockwise") }
                    }
                    ProblemList(problems, allGoodText: L.s("bench.mem.allGood", "Memory looks fine: no pressure, no errors found."))
                    MemoryUsageCard(snapshot: hub.latest, sampleCount: hub.sampleCount)
                    HStack(alignment: .top, spacing: 14) {
                        UnifiedMemoryCard(facts: store.facts.value, result: tester.result)
                        MemoryConfigCard()
                    }
                    TopProcessesCard()
                    MemoryTestCard().id("test")
                    AppleDiagnosticsCard()
                }
                .padding(20)
            }
            .onAppear {
                store.start()
                if router.consumeTarget(for: .memory) == "test" { withAnimation { proxy.scrollTo("test", anchor: .top) } }
            }
            .onChange(of: router.targetToken) {
                if router.consumeTarget(for: .memory) == "test" { withAnimation { proxy.scrollTo("test", anchor: .top) } }
            }
        }
        .onDisappear { store.stop() }
        .onChange(of: router.refreshToken) { store.reload() }
        .onChange(of: router.cancelToken) { if tester.running { tester.stop() } }
    }

    private var problems: [Problem] {
        var list: [Problem] = []
        if let m = hub.latest?.memory {
            let p = MemoryChecks.pressure(m.pressure)
            if p.severity >= .warning { list.append(Problem(id: "pressure", severity: p.severity, title: L.s("bench.mem.problem.pressure", "Memory is short now"), explanation: MemoryChecks.checkText(p.key))) }
            let s = MemoryChecks.swap(usedBytes: m.swapUsedBytes, totalMemory: m.totalBytes)
            if s.severity >= .warning { list.append(Problem(id: "swap", severity: s.severity, title: L.s("bench.mem.problem.swap", "A lot of swap in use"), explanation: MemoryChecks.checkText(s.key))) }
        }
        if let e = store.enough, e.severity >= .warning {
            list.append(Problem(id: "enough", severity: e.severity, title: L.s("bench.mem.problem.enough", "Apps need more memory than this Mac has"), explanation: MemoryChecks.checkText(e.key)))
        }
        if let r = tester.result, r.errorCount > 0 {
            list.append(Problem(id: "test", severity: .critical, title: L.s("bench.mem.problem.test", "The memory test found errors"),
                                explanation: L.s("bench.mem.result.failAdvice", "Run Apple Diagnostics and contact Apple or an authorised service provider: memory is part of the chip and cannot be replaced separately.")))
        }
        if let c = store.crashEvidence, !c.isEmpty {
            list.append(Problem(id: "panic", severity: .warning, title: L.s("bench.mem.problem.panic", "Kernel panics mention memory corruption"),
                                explanation: L.s("bench.mem.problem.panic.detail", "{0} report(s) in the last 30 days. Run the memory test and Apple Diagnostics.", c.count),
                                actionTitle: L.s("bench.mem.openCrashes", "Open crash reports"), action: .page(PageID.crashes.rawValue, target: c.first?.file)))
        }
        return list
    }
}

// MARK: Usage card (live)

struct MemoryUsageCard: View {
    let snapshot: SensorSnapshot?
    let sampleCount: Int
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        SectionCard(L.s("bench.mem.usage", "Memory in use"), accessory: {
            if let m = snapshot?.memory { StatusPill(pressureText(m.pressure), severity: MemoryChecks.pressure(m.pressure).severity) }
        }) {
            if let m = snapshot?.memory, m.totalBytes > 0 {
                HStack(alignment: .top, spacing: 18) {
                    VStack(spacing: 4) {
                        DialGauge(fraction: m.usedPercent / 100, label: Format.percent(m.usedPercent),
                                  severity: MemoryChecks.gaugeSeverity(usedPercent: m.usedPercent, pressure: m.pressure))
                            .frame(width: 110, height: 110)
                        Text(L.s("bench.mem.usedOf", "{0} of {1}", Format.bytes(m.usedBytes), Format.bytes(m.totalBytes)))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        FactRow(L.s("bench.mem.app", "App memory"), Format.bytes(m.appBytes))
                            .help(L.s("bench.mem.app.help", "Memory used by apps and their processes."))
                        FactRow(L.s("bench.mem.wired", "Wired"), Format.bytes(m.wiredBytes))
                            .help(L.s("bench.mem.wired.help", "Memory the system keeps for itself; it cannot be compressed or swapped."))
                        FactRow(L.s("bench.mem.compressed", "Compressed"), Format.bytes(m.compressedBytes))
                            .help(L.s("bench.mem.compressed.help", "Memory macOS squeezed to make room, instead of writing it to the SSD."))
                        FactRow(L.s("bench.mem.cached", "Cached files"), Format.bytes(m.cachedBytes))
                            .help(L.s("bench.mem.cached.help", "Recently used files kept in memory; given back at once when apps need it."))
                        FactRow(L.s("bench.mem.free", "Free"), Format.bytes(m.freeBytes))
                    }
                    .frame(maxWidth: 280)
                    VStack(alignment: .leading, spacing: 8) {
                        Text(L.s("bench.mem.chart.used", "Memory used · last 10 min")).font(.caption).foregroundStyle(.secondary)
                        Sparkline(values: SensorHub.shared.history(.memoryUsedPercent, last: 600), range: 0...100, hoverFormat: { Format.percent($0) })
                            .frame(height: 54)
                        Text(L.s("bench.mem.chart.swap", "Swap used")).font(.caption).foregroundStyle(.secondary)
                        Sparkline(values: SensorHub.shared.history(.swapUsedBytes, last: 600), hoverFormat: { Format.bytes($0) })
                            .frame(height: 40)
                    }
                }
                Divider()
                footer(m)
            } else {
                StateView(.loading(L.s("core.app.readingSensors", "Reading sensors…")))
            }
        }
    }

    @ViewBuilder
    private func footer(_ m: MemoryStats) -> some View {
        let peak = SeriesStats(SensorHub.shared.history(.memoryUsedPercent))?.max
        let ratio = CompressionStats.read()?.ratio
        HStack(spacing: 18) {
            if m.swapTotalBytes > 0 {
                Label(L.s("bench.mem.swapOf", "Swap {0} of {1}", Format.bytes(m.swapUsedBytes), Format.bytes(m.swapTotalBytes)), systemImage: "arrow.left.arrow.right")
            } else {
                Label(L.s("bench.mem.noSwap", "No swap in use"), systemImage: "arrow.left.arrow.right")
            }
            if let ratio, m.compressedBytes > 0 {
                Label(L.s("bench.mem.ratio", "Compression {0}:1", Format.number(ratio, decimals: 1)), systemImage: "rectangle.compress.vertical")
            }
            Label(L.s("bench.mem.faults", "Page-ins {0}/s · swap-ins {1}/s", Format.number(m.pageInsPerSecond, decimals: 0), Format.number(m.swapInsPerSecond, decimals: 0)), systemImage: "arrow.down.doc")
                .help(L.s("bench.mem.faults.help", "Pages read back from the SSD. A few are normal; hundreds of swap-ins per second for a long time mean the memory is too small for what runs."))
            if let peak { Label(L.s("bench.mem.peak", "Peak {0}", Format.percent(peak)), systemImage: "chart.line.uptrend.xyaxis") }
        }
        .font(.caption).foregroundStyle(.secondary)
    }

    private func pressureText(_ p: MemoryPressure) -> String {
        switch p {
        case .normal: return L.s("bench.mem.pressure.normal", "Pressure normal")
        case .warning: return L.s("bench.mem.pressure.warning", "Pressure raised")
        case .critical: return L.s("bench.mem.pressure.critical", "Pressure critical")
        }
    }
}

// MARK: Unified memory (modules / slots analog)

struct UnifiedMemoryCard: View {
    let facts: MemoryFacts?
    let result: MemoryTestResult?
    @State private var overlay: Bool?

    var body: some View {
        SectionCard(L.s("bench.mem.unified", "Unified memory"), subtitle: L.s("bench.mem.unified.sub", "Part of the Apple silicon chip")) {
            if let f = facts {
                ZStack {
                    ChipPackageSketch(chip: f.chipName, totalBytes: f.totalBytes, type: f.type)
                        .frame(height: 140)
                    if let ok = overlay {
                        Image(systemName: ok ? "checkmark.circle.fill" : "xmark.octagon.fill")
                            .font(.system(size: 48)).foregroundStyle(ok ? Color.green : Color.red)
                            .transition(.opacity)
                    }
                }
                Text([Format.bytes(f.totalBytes), f.type, f.manufacturer].compactMap { $0 }.joined(separator: " · "))
                    .font(.headline)
                Text(L.s("bench.mem.soldered", "Memory is part of the Apple silicon chip (unified memory, shared with the graphics) and cannot be changed or upgraded. The size was chosen when the Mac was bought."))
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                StateView(.loading(nil)).frame(height: 160)
            }
        }
        .frame(maxWidth: .infinity)
        .onChange(of: result?.date) {
            guard let r = result, !r.stopped else { return }
            withAnimation { overlay = r.passed }
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { withAnimation(.easeOut(duration: 0.8)) { overlay = nil } }
        }
    }
}

/// Drawing of the chip package: the SoC in the middle and the memory chips beside it.
struct ChipPackageSketch: View {
    let chip: String
    let totalBytes: UInt64
    let type: String?
    @Environment(\.colorScheme) private var scheme

    var chips: Int {
        let c = chip.lowercased()
        return c.contains("ultra") ? 8 : c.contains("max") ? 4 : 2
    }

    var body: some View {
        Canvas { ctx, size in
            let pal = Palette.current(scheme)
            let pkg = CGRect(x: size.width * 0.15, y: 6, width: size.width * 0.7, height: size.height - 12)
            ctx.fill(Path(roundedRect: pkg, cornerRadius: 10), with: .color(pal.muted.opacity(0.18)))
            ctx.stroke(Path(roundedRect: pkg, cornerRadius: 10), with: .color(pal.muted.opacity(0.5)), lineWidth: 1)
            let soc = CGRect(x: pkg.midX - pkg.height * 0.36, y: pkg.midY - pkg.height * 0.36, width: pkg.height * 0.72, height: pkg.height * 0.72)
            ctx.fill(Path(roundedRect: soc, cornerRadius: 6), with: .color(pal.chartGray.opacity(0.55)))
            ctx.draw(Text(chip.replacingOccurrences(of: "Apple ", with: "")).font(.caption.weight(.semibold)), at: CGPoint(x: soc.midX, y: soc.midY))
            let perSide = max(1, chips / 2)
            let h = (pkg.height - 16) / CGFloat(perSide) - 6
            for side in 0..<2 {
                for i in 0..<perSide {
                    let x = side == 0 ? pkg.minX + 12 : pkg.maxX - 12 - pkg.width * 0.18
                    let r = CGRect(x: x, y: pkg.minY + 8 + CGFloat(i) * (h + 6), width: pkg.width * 0.18, height: h)
                    ctx.fill(Path(roundedRect: r, cornerRadius: 3), with: .color(pal.chartBlue.opacity(0.75)))
                    ctx.draw(Text(type ?? "DRAM").font(.system(size: 8)).foregroundColor(.white), at: CGPoint(x: r.midX, y: r.midY))
                }
            }
        }
        .accessibilityLabel(L.s("bench.mem.sketch", "Apple silicon chip with unified memory"))
    }
}

// MARK: Configuration and checks

struct MemoryConfigCard: View {
    @ObservedObject private var store = MemoryStore.shared
    @ObservedObject private var tester = MemoryTestRunner.shared

    var body: some View {
        SectionCard(L.s("bench.mem.config", "Configuration and checks")) {
            switch store.facts {
            case .loading: StateView(.loading(nil))
            case .failed(let t): StateView(.failed(t))
            case .empty(let t): StateView(.empty(t))
            case .noPermission(let h, let a): StateView(.noPermission(hint: h, action: a))
            case .loaded(let f):
                VStack(alignment: .leading, spacing: 4) {
                    FactRow(L.s("bench.mem.total", "Total"), Format.bytes(f.totalBytes))
                    FactRow(L.s("bench.mem.type", "Type"), f.type)
                    FactRow(L.s("bench.mem.maker", "Maker"), f.manufacturer)
                    FactRow(L.s("bench.mem.bandwidthClass", "Bandwidth of the chip"), f.bandwidthGBps.map { L.s("bench.mem.upTo", "up to {0} GB/s", Format.number($0, decimals: 0)) })
                    FactRow(L.s("bench.mem.pageSize", "Page size"), Format.bytes(UInt64(f.pageSize)))
                    FactRow(L.s("bench.mem.sharedGPU", "Shared with graphics"), L.s("bench.mem.sharedGPU.value", "Yes, the GPU uses the same memory"))
                }
                Divider()
                checks(f)
                DisclosureGroup(L.s("bench.mem.na.title", "Not applicable on Apple silicon")) {
                    Text(L.s("bench.mem.na.text", "Channels, XMP/EXPO profiles, timings, voltage, mixed modules and ECC status are fixed inside the chip and not reported by macOS, so there is nothing to check or change. Rowhammer: low risk with LPDDR memory on the chip package. macOS exposes no corrected-error counters on Apple silicon."))
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private func checks(_ f: MemoryFacts) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                if let e = store.enough {
                    StatusDot(e.severity)
                    Text(MemoryChecks.checkText(e.key)).font(.callout).fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(L.s("bench.mem.enough.ask", "Is the memory enough for what runs now?")).font(.callout)
                }
                Spacer()
                if store.measuringEnough {
                    ProgressView(value: store.enoughProgress).frame(width: 80)
                } else {
                    Button(L.s("bench.mem.enough.measure", "Measure (10 s)")) { store.measureEnough() }
                }
            }
            if MemoryChecks.smallMemory(f.totalBytes) {
                HStack(alignment: .top) {
                    StatusDot(.info)
                    Text(L.s("bench.mem.small", "8 GB or less: macOS and the browser run short with many apps open. Memory on this Mac cannot be added; close apps you do not need, or consider a model with more memory next time."))
                        .font(.callout).fixedSize(horizontal: false, vertical: true)
                }
            }
            if let c = store.crashEvidence {
                HStack(alignment: .top) {
                    StatusDot(c.isEmpty ? .ok : .warning)
                    Text(c.isEmpty ? L.s("bench.mem.panics.none", "No kernel panics mentioning memory corruption in the last 30 days.")
                                   : L.s("bench.mem.panics.some", "{0} kernel panic report(s) mention memory corruption, latest {1}.", c.count, Format.date(c[0].date, time: true)))
                        .font(.callout).fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack(alignment: .top) {
                if let r = tester.result, r.abortKey == nil || r.testedBytes > 0 {
                    StatusDot(r.passed ? .ok : (r.errorCount > 0 ? .critical : .info))
                    Text(MemoryTestCard.verdict(r)).font(.callout).fixedSize(horizontal: false, vertical: true)
                } else {
                    StatusDot(.notTested)
                    Text(L.s("bench.mem.test.never", "The memory test has not been run on this Mac yet.")).font(.callout)
                }
            }
        }
    }
}

// MARK: Top processes

struct TopProcessesCard: View {
    @ObservedObject private var store = MemoryStore.shared

    var body: some View {
        SectionCard(L.s("bench.mem.top", "Top apps by memory"), subtitle: L.s("bench.mem.top.sub", "Helpers are counted with their app · refreshed every 5 s")) {
            if !store.processesLoaded {
                StateView(.loading(nil))
            } else if store.groups.isEmpty {
                StateView(.empty(L.s("bench.mem.top.empty", "No readable processes.")))
            } else {
                let maxBytes = Double(store.groups.first?.footprintBytes ?? 1)
                VStack(spacing: 6) {
                    ForEach(store.groups) { g in
                        HStack(spacing: 10) {
                            icon(g).frame(width: 18, height: 18)
                            Text(g.name).lineLimit(1).frame(width: 220, alignment: .leading)
                            BlockBar(fraction: Double(g.footprintBytes) / max(1, maxBytes), blocks: 20)
                                .frame(height: 10)
                            Text(Format.bytes(g.footprintBytes)).monospacedDigit().frame(width: 90, alignment: .trailing)
                            if g.pids.count > 1 { Text("×\(g.pids.count)").font(.caption).foregroundStyle(.secondary).frame(width: 34) } else { Spacer().frame(width: 34) }
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { if let pid = g.pids.first { AppRouter.shared.navigate(to: .processes, target: String(pid)) } }
                        .contextMenu {
                            if let pid = g.pids.first {
                                Button(L.s("bench.mem.top.details", "Show process details")) { AppRouter.shared.navigate(to: .processes, target: String(pid)) }
                            }
                            if g.bundlePath != nil {
                                Button(L.s("bench.mem.quit.button", "Quit app") + "…") { store.quit(g) }
                            }
                        }
                        .help(L.s("bench.mem.top.help", "Memory = physical footprint, as in Activity Monitor. Click for details; right-click to quit the app."))
                    }
                    if store.unreadableCount > 0 {
                        Text(L.s("bench.mem.top.unreadable", "{0} system processes are not readable without administrator rights and are not listed.", store.unreadableCount))
                            .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func icon(_ g: ProcessGroup) -> some View {
        if let p = g.bundlePath {
            Image(nsImage: NSWorkspace.shared.icon(forFile: p)).resizable()
        } else {
            Image(systemName: "gearshape").foregroundStyle(.secondary)
        }
    }
}

// MARK: Memory test

struct MemoryTestCard: View {
    @ObservedObject private var tester = MemoryTestRunner.shared
    @State private var level: MemoryTestLevel = .basic
    @State private var blocker: String?

    var body: some View {
        SectionCard(L.s("bench.mem.test", "Memory test"), subtitle: L.s("bench.mem.test.sub", "Checks the memory that is free now for errors"), alert: (tester.result?.errorCount ?? 0) > 0 ? .critical : nil) {
            HStack(alignment: .top, spacing: 16) {
                Picker("", selection: $level) {
                    Text(L.s("bench.mem.test.basic", "Basic")).tag(MemoryTestLevel.basic)
                    Text(L.s("bench.mem.test.advanced", "Advanced")).tag(MemoryTestLevel.advanced)
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 220).disabled(tester.running)
                VStack(alignment: .leading, spacing: 6) {
                    Text(level == .basic ? L.s("bench.mem.test.basic.desc", "Bandwidth, latency, integrity and walking bit · 1–3 minutes")
                                         : L.s("bench.mem.test.advanced.desc", "All basic tests plus a full scan of most free memory · longer, depends on free memory"))
                        .font(.callout).foregroundStyle(.secondary)
                    Picker(L.s("bench.mem.test.size", "Integrity test size"), selection: $tester.integrityMB) {
                        ForEach(MemoryTestRunner.integrityChoicesMB, id: \.self) { mb in
                            Text(Format.bytes(UInt64(mb) * 1024 * 1024)).tag(mb)
                        }
                    }
                    .pickerStyle(.menu).fixedSize().font(.callout).disabled(tester.running)
                    .help(L.s("bench.mem.test.size.help", "How much memory the integrity and walking-bit steps check. Larger takes longer; it is reduced automatically when less memory is free."))
                }
                Spacer()
                if tester.running {
                    Button(role: .cancel) { tester.stop() } label: { Label(L.s("bench.mem.test.stop", "Stop"), systemImage: "stop.fill") }
                        .keyboardShortcut(.cancelAction)
                } else {
                    Button { start() } label: { Label(L.s("bench.mem.test.start", "Start test"), systemImage: "play.fill") }
                        .buttonStyle(.borderedProminent)
                }
            }
            if let b = blocker, !tester.running {
                HStack { StatusDot(.warning); Text(MemoryTestRunner.noteText(b)).font(.callout) }
            }
            if tester.running {
                VStack(alignment: .leading, spacing: 4) {
                    ProgressView(value: tester.progress)
                    let steps = MemTestStep.steps(for: tester.level)
                    if let s = tester.currentStep, let i = steps.firstIndex(of: s) {
                        Text(L.s("bench.mem.test.running", "Running {0}/{1} — {2}", i + 1, steps.count, s.title) + (tester.detail.map { " · " + $0 } ?? ""))
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
                stepBoxes(tester.liveSteps, all: MemTestStep.steps(for: tester.level))
            } else if let r = tester.result {
                if let a = r.abortKey, r.testedBytes == 0 && r.steps.isEmpty {
                    HStack { StatusDot(.warning); Text(MemoryTestRunner.noteText(a)).font(.callout) }
                } else {
                    HStack(alignment: .firstTextBaseline) {
                        StatusPill(L.s("bench.mem.test.summary", "{0}/{1} passed", r.passedSteps, r.steps.count), severity: r.passed ? .ok : (r.errorCount > 0 ? .critical : .info))
                        Text(Self.verdict(r)).font(.callout.weight(.medium))
                    }
                    stepBoxes(r.steps, all: r.steps.map(\.step))
                    if let a = r.abortKey { Text(MemoryTestRunner.noteText(a)).font(.caption).foregroundStyle(.secondary) }
                    if r.errorCount > 0 {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(Array(r.errors.prefix(8).enumerated()), id: \.offset) { _, e in
                                Text(L.s("bench.mem.test.errorLine", "{0} at offset {1}: wrote {2}, read {3}", e.pattern, String(format: "0x%llX", e.offset),
                                         String(format: "%016llX", e.expected), String(format: "%016llX", e.actual)))
                                    .font(.caption.monospaced())
                            }
                            Text(L.s("bench.mem.result.failAdvice", "Run Apple Diagnostics and contact Apple or an authorised service provider: memory is part of the chip and cannot be replaced separately."))
                                .font(.callout).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            Text(L.s("bench.mem.test.note", "A test from inside macOS can only check memory that is free right now, and macOS decides which physical memory it gets. For a complete check of all memory, use Apple Diagnostics below."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .onAppear { blocker = MemoryTestRunner.blocker() }
    }

    private func start() {
        blocker = MemoryTestRunner.blocker()
        guard blocker == nil else { return }
        let onBattery = PowerSource.onBattery()
        let msg = L.s("bench.mem.test.confirm", "Close other apps for the most memory to be tested. The test stops at once if memory gets short, and gives all memory back at the end.")
            + (onBattery ? "\n\n" + L.s("bench.mem.test.battery", "The Mac is on battery; the test uses a lot of power.") : "")
        guard Confirm.ask(title: L.s("bench.mem.test.confirm.title", "Start the memory test?"), message: msg, confirmTitle: L.s("bench.mem.test.start", "Start test")) else { return }
        tester.start(level)
    }

    @ViewBuilder
    private func stepBoxes(_ results: [MemoryStepResult], all: [MemTestStep]) -> some View {
        HStack(spacing: 8) {
            ForEach(all, id: \.self) { step in
                let r = results.first { $0.step == step }
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) { StatusDot(Self.severity(r)); Text(step.title).font(.callout.weight(.medium)) }
                    Text(r.map(Self.valueText) ?? (tester.currentStep == step ? L.s("bench.mem.test.inProgress", "running…") : L.s("bench.mem.test.waiting", "waiting")))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.08)))
                .help(r.map(Self.tooltip) ?? step.title)
            }
        }
    }

    static func severity(_ r: MemoryStepResult?) -> Severity {
        guard let r else { return .notTested }
        switch r.status {
        case .passed, .measured: return .ok
        case .failed: return .critical
        case .skipped, .stopped: return .info
        }
    }

    static func valueText(_ r: MemoryStepResult) -> String {
        switch r.status {
        case .stopped: return L.s("bench.mem.test.stopped", "Stopped")
        case .skipped: return r.noteKey.map(MemoryTestRunner.noteText) ?? L.s("bench.mem.test.skipped", "Skipped")
        default: break
        }
        switch r.step {
        case .bandwidth:
            guard let g = r.gbps else { return "" }
            var s = L.s("bench.mem.test.gbps", "{0} GB/s read", Format.number(g, decimals: 1))
            if let peak = MemoryFacts.bandwidthClass(chip: MachineInfo.current.chipName) {
                s += " · " + L.s("bench.mem.test.ofPeak", "{0} % of the {1} GB/s peak", Format.number(g / peak * 100, decimals: 0), Format.number(peak, decimals: 0))
            }
            return s
        case .latency:
            return r.latencyNs.map { L.s("bench.mem.test.ns", "{0} ns", Format.number($0, decimals: 0)) } ?? ""
        case .integrity, .walking, .fullScan:
            return r.errors == 0 ? L.s("bench.mem.test.noErrors", "No errors · {0}", Format.bytes(r.testedBytes))
                                 : L.s("bench.mem.test.errors", "{0} errors · {1}", r.errors, Format.bytes(r.testedBytes))
        }
    }

    static func tooltip(_ r: MemoryStepResult) -> String {
        switch r.step {
        case .bandwidth: return L.s("bench.mem.test.tip.bandwidth", "Synthetic read and write speed with all cores. The theoretical peak of the chip is shared with the graphics; a test from one app reaches only part of it.")
                + (r.writeGBps.map { " " + L.s("bench.mem.test.write", "Write {0} GB/s.", Format.number($0, decimals: 1)) } ?? "")
        case .latency:
            let range = MemoryFacts.typicalLatency(type: nil)
            return L.s("bench.mem.test.tip.latency", "Time for one random memory access (pointer chasing over 64 MB). Typical on Apple silicon: {0}–{1} ns.",
                       Format.number(range.lowerBound, decimals: 0), Format.number(range.upperBound, decimals: 0))
        case .integrity: return L.s("bench.mem.test.tip.integrity", "Six classic patterns (all zeros, all ones, checkerboard, own address, random data, moving inversions) written and read back.")
        case .walking: return L.s("bench.mem.test.tip.walking", "A single 1 bit walks through every bit position of each word.")
        case .fullScan: return L.s("bench.mem.test.tip.fullScan", "About 75 % of the free memory minus a 1.5 GB reserve, in 128 MB sectors, then all threads at once. Stops at once when memory pressure rises.")
                + (r.sectors.map { " " + L.s("bench.mem.test.sectors", "{0} sectors.", $0) } ?? "")
        }
    }

    nonisolated static func verdict(_ r: MemoryTestResult) -> String {
        if r.errorCount > 0 { return L.s("bench.mem.result.failed", "{0} memory errors found.", r.errorCount) }
        if r.stopped { return L.s("bench.mem.result.stopped", "Test stopped on {0}; no errors in what was checked ({1}).", Format.date(r.date, time: true), Format.bytes(r.testedBytes)) }
        return L.s("bench.mem.result.passedOn", "Passed on {0}: {1} checked, no errors.", Format.date(r.date, time: true), Format.bytes(r.testedBytes))
    }
}

// MARK: Apple Diagnostics (Windows Memory Diagnostic analog)

struct AppleDiagnosticsCard: View {
    @State private var code: String = SettingsStore.shared.value("benchmark-memory.appleDiagnosticsCode", default: "")

    var body: some View {
        SectionCard(L.s("bench.mem.ad.title", "Apple Diagnostics"), subtitle: L.s("bench.mem.ad.sub", "The built-in hardware test that checks all memory before macOS starts")) {
            VStack(alignment: .leading, spacing: 6) {
                Text(L.s("bench.mem.ad.step1", "1. Save your work and shut down the Mac."))
                Text(L.s("bench.mem.ad.step2", "2. Press and hold the power button until “Loading startup options” appears."))
                Text(L.s("bench.mem.ad.step3", "3. Release it, then press and hold Command (⌘)-D."))
                Text(L.s("bench.mem.ad.step4", "4. Follow the instructions. At the end, note the reference code (for example ADP000 = no issues found)."))
            }
            .font(.callout)
            Text(L.s("bench.mem.ad.note", "The result is shown only inside Apple Diagnostics; macOS cannot schedule it or read the result back. You can note the reference code here so it appears in the report."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                TextField(L.s("bench.mem.ad.code", "Reference code"), text: $code)
                    .textFieldStyle(.roundedBorder).frame(width: 180)
                    .onSubmit { save() }
                Button(L.s("bench.mem.ad.save", "Save")) { save() }
                Spacer()
                Button(L.s("bench.mem.ad.help", "Apple support article")) {
                    if let u = URL(string: "https://support.apple.com/102550") { NSWorkspace.shared.open(u) }
                }
                Button(L.s("bench.mem.ad.shutdown", "Shut down…")) { shutDown() }
            }
        }
    }

    private func save() {
        let clean = String(code.uppercased().filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == " " }.prefix(40))
        code = clean
        SettingsStore.shared.setValue("benchmark-memory.appleDiagnosticsCode", clean.isEmpty ? nil : clean)
        SettingsStore.shared.setValue("benchmark-memory.appleDiagnosticsDate", clean.isEmpty ? nil : Date())
    }

    private func shutDown() {
        guard Confirm.ask(title: L.s("bench.mem.ad.confirm.title", "Shut down the Mac now?"),
                          message: L.s("bench.mem.ad.confirm.message", "Apps are asked to quit and may ask you to save your work. After the Mac is off, follow the steps on this card to start Apple Diagnostics."),
                          details: ["osascript -e 'tell application \"System Events\" to shut down'"],
                          confirmTitle: L.s("bench.mem.ad.confirm.button", "Shut down"), destructive: true) else { return }
        ActivityLog.shared.add(tool: L.s("bench.mem.ad.title", "Apple Diagnostics"), note: L.s("bench.mem.ad.shutdownLog", "Shut down for Apple Diagnostics"), kind: .info)
        Task { _ = await CommandRunner.runAppleScript("tell application \"System Events\" to shut down") }
    }
}
