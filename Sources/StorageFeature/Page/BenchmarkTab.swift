import SwiftUI
import CheckupCore

struct BenchmarkTab: View {
    @ObservedObject private var store = StorageStore.shared
    @ObservedObject private var bench = DiskBenchmark.shared
    @State private var extended = false
    @State private var volumeID: String?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let disk = store.selectedDisk {
                    controls(disk)
                    live
                    if case .finished(let r) = bench.state { results(r, disk: disk) }
                    historyCard(disk)
                }
            }
            .padding(.bottom, 20)
        }
    }

    func volumes(_ d: PhysicalDisk) -> [VolumeInfo] { d.volumes.filter { $0.mountPoint != nil && $0.isUserFacing && $0.writable && !$0.isLocked } }

    @ViewBuilder func controls(_ disk: PhysicalDisk) -> some View {
        let vols = volumes(disk)
        let quickDefault = disk.removable || [.usbStick, .sdCard].contains(disk.kind)
        SectionCard(L.s("storage.bench.title", "Disk benchmark"), subtitle: disk.title) {
            VStack(alignment: .leading, spacing: 8) {
                Text(L.s("storage.bench.x", "Sequential and 4K random speed, queue depth and response time, measured on a temporary file that is always removed. About 1 minute."))
                    .font(.caption).foregroundStyle(.secondary)
                if vols.isEmpty {
                    Text(L.s("storage.bench.no-volume", "No writable volume on this drive.")).foregroundStyle(.secondary)
                } else {
                    Picker(L.s("storage.scan.volume", "Volume"), selection: Binding(get: { volumeID ?? vols.first?.id ?? "" }, set: { volumeID = $0 })) {
                        ForEach(vols) { Text($0.name).tag($0.id) }
                    }
                    .frame(maxWidth: 320).disabled(bench.isRunning)
                    if quickDefault {
                        Toggle(L.s("storage.bench.extended", "Extended (full test on removable media)"), isOn: $extended).disabled(bench.isRunning)
                    }
                    Text(L.s("storage.bench.file-size", "Test file: {0} (removed afterwards).", Format.bytes(UInt64((quickDefault && !extended) ? 128 << 20 : 512 << 20))))
                        .font(.caption).foregroundStyle(.secondary)
                    HStack {
                        if bench.isRunning {
                            Button(role: .destructive) { bench.stop() } label: { Label(L.s("storage.stop", "Stop"), systemImage: "stop.fill") }
                                .buttonStyle(.borderedProminent).tint(.red)
                        } else {
                            Button {
                                guard let v = vols.first(where: { $0.id == (volumeID ?? vols.first?.id) }) else { return }
                                if SensorHub.isOnBattery() && !Confirm.ask(title: L.s("storage.bench.battery.title", "Run on battery?"),
                                                                            message: L.s("storage.bench.battery.msg", "Results on battery can be lower. Connect power for comparable numbers."),
                                                                            confirmTitle: L.s("storage.bench.start", "Start benchmark")) { return }
                                bench.start(disk: disk, volume: v, mode: (quickDefault && !extended) ? .quick : .full)
                            } label: { Label(L.s("storage.bench.start", "Start benchmark"), systemImage: "speedometer") }
                            .buttonStyle(.borderedProminent)
                        }
                        Spacer()
                        Button(L.s("storage.window.drive-tests", "More drive tests")) { AppRouter.shared.openWindow(id: "drive-tests", value: disk.id) }
                    }
                }
            }
        }
    }

    @ViewBuilder var live: some View {
        let p = Palette.current(scheme)
        switch bench.state {
        case .running(let stage, let r, let w):
            SectionCard(L.s("storage.bench.running", "Running")) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 6) {
                        ForEach(BenchStage.allCases.filter { $0 != .done && $0 != .prepare }, id: \.self) { s in
                            Text(s.title).font(.caption).padding(.horizontal, 8).padding(.vertical, 3)
                                .background(Capsule().fill(s == stage ? Color.accentColor.opacity(0.3) : Color.secondary.opacity(0.1)))
                        }
                    }
                    HStack(spacing: 30) {
                        dial(L.s("storage.activity.read", "Read"), r)
                        dial(L.s("storage.activity.write", "Write"), w)
                    }
                    DualSparkline(a: bench.chartRead.map { $0 }, b: bench.chartWrite.map { $0 }, colorA: p.chartBlue, colorB: p.warning,
                                  format: { Format.rate($0 * 1_048_576) }).frame(height: 70)
                }
            }
        case .failed(let msg): SectionCard(nil, alert: .warning) { Text(msg) }
        case .stopped: SectionCard(nil) { Text(L.s("storage.bench.stopped", "Benchmark stopped. The test file was removed.")) }
        default: EmptyView()
        }
        ForEach(bench.warnings, id: \.self) { w in
            SectionCard(nil, alert: .info) { Label(w, systemImage: "exclamationmark.triangle") }
        }
    }

    func dial(_ label: String, _ mbps: Double) -> some View {
        let maxV = ChartScale.niceMax(max(mbps, 100))
        return VStack {
            DialGauge(fraction: mbps / maxV, label: label).frame(width: 110, height: 110)
            Text(Format.rate(mbps * 1_048_576)).font(.headline.monospacedDigit())
        }
    }

    @ViewBuilder func results(_ r: BenchResult, disk: PhysicalDisk) -> some View {
        let ref = BenchReference.range(kind: disk.kind)
        let prev = BenchmarkHistory.previous(of: r, in: BenchmarkHistory.runs(diskKey: r.diskKey))
        SectionCard(L.s("storage.bench.results", "Results"), subtitle: r.mode == .full ? L.s("storage.bench.full", "Full test") : L.s("storage.bench.quick", "Quick test")) {
            VStack(alignment: .leading, spacing: 6) {
                row(L.s("storage.bench.seq-read", "Sequential read"), r.seqReadMBps, prev?.seqReadMBps, typical: ref.read)
                row(L.s("storage.bench.seq-write", "Sequential write"), r.seqWriteMBps, prev?.seqWriteMBps, typical: ref.write)
                row(L.s("storage.bench.qd8", "Sequential read, queue 8"), r.qd8ReadMBps, prev?.qd8ReadMBps, typical: nil)
                iopsRow(L.s("storage.bench.rnd-read", "4K random read"), r.rndReadIOPS, r.rndReadMBps)
                iopsRow(L.s("storage.bench.rnd-write", "4K random write"), r.rndWriteIOPS, r.rndWriteMBps)
                iopsRow(L.s("storage.bench.q32-read", "4K read, queue 32"), r.q32ReadIOPS, nil)
                iopsRow(L.s("storage.bench.q32-write", "4K write, queue 32"), r.q32WriteIOPS, nil)
                if let l = r.latency {
                    Text(L.s("storage.bench.latency", "Response time (4K read): median {0} µs · 95 % {1} µs · 99 % {2} µs · min {3} · avg {4} · max {5}",
                             Int(l.p50), Int(l.p95), Int(l.p99), Int(l.min), Int(l.avg), Int(l.max))).font(.caption.monospacedDigit())
                }
                if let seq = r.seqReadMBps {
                    Text(L.s("storage.bench.rating", "Read speed sits at {0} % of the typical range for this kind of drive ({1}–{2}).",
                             BenchReference.percentile(seq, in: ref.read), Format.rate(ref.read.lowerBound * 1_048_576), Format.rate(ref.read.upperBound * 1_048_576)))
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let prev { Text(L.s("storage.bench.prev", "Compared with the previous {0} on {1}.", r.mode == .full ? L.s("storage.bench.full", "Full test") : L.s("storage.bench.quick", "Quick test"), Format.date(prev.date, time: true))).font(.caption).foregroundStyle(.secondary) }
                if let main = StorageStore.mainVolume(of: disk), let f = main.freeFraction, f < 0.15 {
                    Text(L.s("storage.bench.nearly-full", "The drive is nearly full; SSDs write slower when little space is free.")).font(.caption)
                }
                if disk.kind == .appleInternal && disk.sizeBytes < 300_000_000_000 {
                    Text(L.s("storage.bench.base-model", "Base-model 256 GB Apple SSDs use fewer flash chips and are slower than larger models. That is normal.")).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    func row(_ label: String, _ v: Double?, _ prev: Double?, typical: ClosedRange<Double>?) -> some View {
        HStack {
            Text(label).frame(width: 200, alignment: .leading)
            if let v {
                BlockBar(fraction: min(1, v / (typical?.upperBound ?? max(v, 1))), blocks: 20).frame(width: 180, height: 8)
                Text(Format.rate(v * 1_048_576)).font(.callout.monospacedDigit()).frame(width: 100, alignment: .trailing)
                if let c = BenchmarkHistory.change(v, prev) {
                    Text((c >= 0 ? "+" : "") + Format.percent(c)).font(.caption).foregroundStyle(abs(c) < 10 ? Color.secondary : (c > 0 ? Color.green : Color.orange))
                }
            }
            Spacer()
        }
    }

    func iopsRow(_ label: String, _ iops: Double?, _ mbps: Double?) -> some View {
        HStack {
            Text(label).frame(width: 200, alignment: .leading)
            if let iops { Text(L.s("storage.bench.iops", "{0} IOPS", Format.number(iops, decimals: 0))).font(.callout.monospacedDigit()) }
            if let mbps { Text(Format.rate(mbps * 1_048_576)).font(.caption).foregroundStyle(.secondary) }
            Spacer()
        }
    }

    @ViewBuilder func historyCard(_ disk: PhysicalDisk) -> some View {
        let runs = BenchmarkHistory.runs(diskKey: disk.historyKey)
        if !runs.isEmpty {
            SectionCard(L.s("storage.bench.history", "Earlier runs on this drive")) {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(runs.reversed()) { r in
                        HStack {
                            Text(Format.date(r.date, time: true)).frame(width: 160, alignment: .leading)
                            Text(r.mode == .full ? L.s("storage.bench.full", "Full test") : L.s("storage.bench.quick", "Quick test")).frame(width: 90, alignment: .leading)
                            Text(L.s("storage.bench.read-write", "Read {0} · Write {1}", r.seqReadMBps.map { Format.rate($0 * 1_048_576) } ?? "", r.seqWriteMBps.map { Format.rate($0 * 1_048_576) } ?? ""))
                            Spacer()
                        }
                        .font(.caption.monospacedDigit())
                    }
                }
            }
        }
    }
}
