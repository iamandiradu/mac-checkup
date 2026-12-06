import SwiftUI
import AppKit
import CheckupCore

/// Keeps 1 Hz samples of one process for up to an hour (Process Analyzer and pinned widget).
@MainActor
final class PidMonitor: ObservableObject {
    let pid: Int32
    let name: String
    let path: String
    @Published private(set) var cpu = RingBuffer<Double?>(capacity: 3600)
    @Published private(set) var memory = RingBuffer<Double?>(capacity: 3600)
    @Published private(set) var read = RingBuffer<Double?>(capacity: 3600)
    @Published private(set) var write = RingBuffer<Double?>(capacity: 3600)
    @Published private(set) var netIn = RingBuffer<Double?>(capacity: 3600)
    @Published private(set) var netOut = RingBuffer<Double?>(capacity: 3600)
    @Published private(set) var ended = false
    @Published private(set) var samples = 0
    @Published private(set) var maxCPU: Double = 0
    @Published private(set) var maxMemory: Double = 0
    private let sampler: PidSampler
    private var timer: Timer?
    private let withNetwork: Bool
    private let queue = DispatchQueue(label: "maccheckup.software.pid", qos: .utility)
    private var tickCount = 0

    init(pid: Int32, withNetwork: Bool) {
        self.pid = pid
        self.withNetwork = withNetwork
        let p = ProcInfo.path(pid) ?? ""
        self.path = p
        self.name = p.isEmpty ? "PID \(pid)" : (ProcessSampler.appBundlePath(for: p).map { (($0 as NSString).lastPathComponent as NSString).deletingPathExtension } ?? (p as NSString).lastPathComponent)
        self.sampler = PidSampler(pid: pid)
        ended = !sampler.isAlive
    }

    func start() {
        guard timer == nil, !ended else { return }
        tick()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in Task { @MainActor in self?.tick() } }
    }

    func stop() { timer?.invalidate(); timer = nil }

    private func tick() {
        tickCount += 1
        let net = withNetwork && tickCount % 2 == 1
        let s = sampler
        queue.async { [weak self] in
            let p = s.sample(withNetwork: net)
            DispatchQueue.main.async { self?.apply(p, net: net) }
        }
    }

    private func apply(_ p: PidPoint?, net: Bool) {
        guard let p else { ended = true; stop(); return }
        cpu.append(p.cpu); memory.append(p.footprint.map(Double.init)); read.append(p.readBps); write.append(p.writeBps)
        if net { netIn.append(p.netInBps); netOut.append(p.netOutBps) } else { netIn.append(netIn.last ?? nil); netOut.append(netOut.last ?? nil) }
        maxCPU = max(maxCPU, p.cpu ?? 0)
        maxMemory = max(maxMemory, Double(p.footprint ?? 0))
        samples += 1
    }
}

/// Time window choices shared by all analyzer charts (setting `software.analyzer.window`).
enum ChartWindow: Int, CaseIterable {
    case m1 = 60, m5 = 300, m15 = 900, m60 = 3600
    var title: String { L.s("soft.an.window", "{0} min", rawValue / 60) }
}

/// Auxiliary window "process-analyzer" (value = pid).
public struct ProcessAnalyzerWindow: View {
    let value: String?
    public init(value: String? = nil) { self.value = value }

    public var body: some View {
        if let v = value, let pid = Int32(v), ProcInfo.exists(pid) {
            AnalyzerContent(pid: pid)
        } else {
            StateView(.empty(L.s("soft.an.ended", "This process has ended.")))
        }
    }
}

struct AnalyzerContent: View {
    @StateObject private var mon: PidMonitor
    @State private var window: ChartWindow = ChartWindow(rawValue: SettingsStore.shared.value("software.analyzer.window", default: 300)) ?? .m5
    @State private var tab = 0
    @State private var threads: [ProcInfo.ThreadRow] = []
    @State private var files: [OpenFileRow]?
    @State private var filesLoading = false
    @State private var signing: [(key: String, value: String)] = []
    @State private var args: [String]?
    @State private var sampleResult: String?
    @State private var outcome: ChangeOutcome?

    init(pid: Int32) { _mon = StateObject(wrappedValue: PidMonitor(pid: pid, withNetwork: true)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                if !mon.path.isEmpty { Image(nsImage: IconCache.icon(ProcessSampler.appBundlePath(for: mon.path) ?? mon.path)).resizable().frame(width: 36, height: 36) }
                VStack(alignment: .leading, spacing: 2) {
                    Text(mon.name).font(.title3.weight(.semibold))
                    Text("PID \(mon.pid) · " + SoftText.scrubHome(mon.path)).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    if let dev = CodeSigning.info(path: ProcessSampler.appBundlePath(for: mon.path) ?? mon.path).developer {
                        Text(dev).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if mon.ended { StatusPill(L.s("soft.an.endedPill", "Process ended"), severity: .notTested) }
                Picker("", selection: $window) { ForEach(ChartWindow.allCases, id: \.self) { Text($0.title).tag($0) } }
                    .pickerStyle(.menu).labelsHidden().frame(width: 90)
                    .onChange(of: window) { _, w in SettingsStore.shared.setValue("software.analyzer.window", w.rawValue) }
                Button(L.s("soft.proc.pin", "Pin as widget")) { PinnedRegistry.shared.pin(mon.pid) }
            }
            OutcomeBanner(outcome: outcome)
            if mon.samples == 0 && !mon.ended {
                StateView(.loading(L.s("soft.an.loading", "Measuring…"))).frame(height: 180)
            } else {
                Grid(horizontalSpacing: 10, verticalSpacing: 10) {
                    GridRow {
                        chart(L.s("soft.proc.card.cpu", "CPU"), mon.cpu.suffix(window.rawValue), unit: { Format.percent($0) })
                        chart(L.s("soft.proc.card.mem", "Memory"), mon.memory.suffix(window.rawValue), unit: { Format.bytes($0) })
                    }
                    GridRow {
                        chart2(L.s("soft.an.net", "Network in / out"), mon.netIn.suffix(window.rawValue), mon.netOut.suffix(window.rawValue))
                        chart2(L.s("soft.an.disk", "Disk read / write"), mon.read.suffix(window.rawValue), mon.write.suffix(window.rawValue))
                    }
                }
            }
            Picker("", selection: $tab) {
                Text(L.s("soft.an.threads", "Threads")).tag(0)
                Text(L.s("soft.an.files", "Open files & libraries")).tag(1)
                Text(L.s("soft.an.info", "Signature & launch")).tag(2)
            }
            .pickerStyle(.segmented).labelsHidden()
            Group {
                switch tab {
                case 0: threadsView
                case 1: filesView
                default: infoView
                }
            }
            .frame(minHeight: 160)
        }
        .padding(16)
        .frame(minWidth: 700, minHeight: 600)
        .onAppear { mon.start(); loadThreads(); loadInfo() }
        .onDisappear { mon.stop() }
        .onChange(of: tab) { _, t in if t == 1 && files == nil { loadFiles() }; if t == 0 { loadThreads() } }
    }

    private func chart(_ title: String, _ values: [Double?], unit: @escaping (Double) -> String) -> some View {
        let stats = SeriesStats(values)
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(.caption.weight(.medium))
                Spacer()
                if let s = stats {
                    Text(L.s("soft.an.stats", "now {0} · avg {1} · max {2}", unit(s.last), unit(s.average), unit(s.max))).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            Sparkline(values: values, range: 0...ChartScale.niceMax(stats?.max ?? 1, floor: 1), hoverFormat: unit).frame(height: 90)
        }
        .padding(8).background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.07)))
    }

    private func chart2(_ title: String, _ a: [Double?], _ b: [Double?]) -> some View {
        let sa = SeriesStats(a), sb = SeriesStats(b)
        let top = ChartScale.niceMax(max(sa?.max ?? 0, sb?.max ?? 0), floor: 1024)
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(.caption.weight(.medium))
                Spacer()
                Text("\(Format.rate(sa?.last ?? 0)) / \(Format.rate(sb?.last ?? 0)) · max \(Format.rate(max(sa?.max ?? 0, sb?.max ?? 0)))")
                    .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
            }
            ZStack {
                Sparkline(values: a, range: 0...top, fill: true, hoverFormat: { Format.rate($0) })
                Sparkline(values: b, range: 0...top, color: .orange, fill: false)
            }
            .frame(height: 90)
        }
        .padding(8).background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.07)))
    }

    @ViewBuilder
    private var threadsView: some View {
        if threads.isEmpty {
            StateView(.empty(L.s("soft.an.noThreads", "Threads are not available for system processes or processes of other users.")))
        } else {
            Table(threads) {
                TableColumn(L.s("soft.an.tid", "Thread")) { t in Text(String(t.id)).monospacedDigit() }.width(min: 60, ideal: 80)
                TableColumn(L.s("soft.an.tname", "Name")) { t in Text(t.name).lineLimit(1) }
                TableColumn(L.s("soft.an.tstate", "State")) { t in Text(ProcInfo.threadStateName(t.state)) }.width(min: 80, ideal: 110)
                TableColumn(L.s("soft.an.tcpu", "CPU time")) { t in Text(Format.number(t.cpuSeconds, decimals: 2) + " s").monospacedDigit() }.width(min: 70, ideal: 90)
                TableColumn(L.s("soft.an.tprio", "Priority")) { t in Text(String(t.priority)).monospacedDigit() }.width(min: 50, ideal: 60)
            }
        }
        Button(L.s("soft.apps.reload", "Reload")) { loadThreads() }
    }

    @ViewBuilder
    private var filesView: some View {
        if filesLoading {
            StateView(.loading(nil))
        } else if let files, !files.isEmpty {
            Table(files) {
                TableColumn(L.s("soft.an.fd", "Kind")) { f in Text(f.isLibrary ? L.s("soft.an.lib", "library/program") : (f.isSocket ? L.s("soft.an.sock", "connection") : f.fd)).foregroundStyle(.secondary) }.width(min: 90, ideal: 120)
                TableColumn(L.s("soft.an.ftype", "Type")) { f in Text(f.type).foregroundStyle(.secondary) }.width(min: 50, ideal: 60)
                TableColumn(L.s("soft.an.fname", "Name")) { f in Text(SoftText.scrubHome(f.name)).lineLimit(1).truncationMode(.middle).textSelection(.enabled) }
            }
        } else {
            StateView(.empty(L.s("soft.an.noFiles", "Open files are not available for system processes or processes of other users.")))
        }
        Button(L.s("soft.apps.reload", "Reload")) { loadFiles() }
    }

    private var infoView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                if let args, !args.isEmpty {
                    FactRow(L.s("soft.an.args", "Launch arguments"), SoftText.scrubHome(args.joined(separator: " ")))
                }
                ForEach(Array(signing.enumerated()), id: \.offset) { _, kv in
                    if ["Identifier", "Format", "TeamIdentifier", "Authority", "Notarization Ticket", "Runtime Version", "Signed Time", "Timestamp"].contains(kv.key) {
                        FactRow(kv.key, kv.value)
                    }
                }
                if signing.isEmpty { Text(L.s("soft.an.noSig", "No code signature information.")).font(.callout).foregroundStyle(.secondary) }
                HStack {
                    Button(L.s("soft.an.sample", "Sample process (3 s)")) { runSample() }.disabled(mon.ended)
                    if let s = sampleResult { Text(s).font(.caption).foregroundStyle(.secondary) }
                }
                Text(L.s("soft.an.sampleHint", "Saves the call stacks of every thread for a technician. Not available for system processes."))
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button(L.s("soft.proc.quit", "Quit")) { outcome = ProcessUI.quit(pid: mon.pid, name: mon.name) }
                    Button(L.s("soft.proc.forceQuit", "Force quit…")) { Task { outcome = await ProcessUI.forceQuit(pid: mon.pid, name: mon.name) } }
                    if !mon.path.isEmpty { Button(L.s("soft.apps.reveal", "Reveal in Finder")) { SoftOpen.reveal(ProcessSampler.appBundlePath(for: mon.path) ?? mon.path) } }
                }
                .disabled(mon.ended)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func loadThreads() {
        let pid = mon.pid
        Task { threads = await Task.detached { ProcInfo.threads(pid) }.value }
    }

    private func loadFiles() {
        filesLoading = true
        let pid = mon.pid
        Task { files = await ProcessDetails.openFiles(pid: pid); filesLoading = false }
    }

    private func loadInfo() {
        let pid = mon.pid, path = mon.path
        Task {
            args = await Task.detached { ProcInfo.arguments(pid) }.value
            if !path.isEmpty { signing = await ProcessDetails.codesign(path: path) }
        }
    }

    private func runSample() {
        sampleResult = L.s("soft.an.sampling", "Sampling…")
        Task {
            if let url = await ProcessDetails.sample(pid: mon.pid, name: mon.name) {
                sampleResult = L.s("soft.an.sampled", "Saved {0}", url.lastPathComponent)
                ReportExporter.reveal(url)
            } else {
                sampleResult = L.s("soft.an.sampleFailed", "macOS did not allow sampling this process.")
            }
        }
    }
}
