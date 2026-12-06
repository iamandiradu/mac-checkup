import SwiftUI
import CheckupCore

/// Surface scan: block map, histogram, speed along the drive, problem zones, watchdog state.
struct TestsTab: View {
    @ObservedObject private var store = StorageStore.shared
    @ObservedObject private var scan = SurfaceScan.shared
    @State private var rawMode = false
    @State private var volumeID: String?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let disk = store.selectedDisk {
                    controls(disk)
                    status
                    results
                }
            }
            .padding(.bottom, 20)
        }
    }

    func volumes(_ d: PhysicalDisk) -> [VolumeInfo] { d.volumes.filter { $0.mountPoint != nil && $0.isUserFacing && !$0.isLocked } }

    @ViewBuilder func controls(_ disk: PhysicalDisk) -> some View {
        let v = store.verdict(for: disk)
        let vols = volumes(disk)
        SectionCard(L.s("storage.scan.title", "Surface scan"), subtitle: disk.title) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 16) {
                    StatusPill(v.word, severity: v.severity)
                    if let t = disk.kind == .appleInternal ? SensorHub.shared.latest?.ssdTemp : disk.smart?.temperatureC {
                        Text(L.s("storage.scan.temp-now", "Temperature {0}", Format.temperature(t))).font(.callout)
                    }
                    if let r = disk.smart?.attribute(5) { Text(L.s("storage.scan.remapped", "{0} sectors already replaced", r.raw)).font(.callout) }
                    if let m = disk.smart?.mediaErrors { Text(L.s("storage.scan.media-now", "{0} read errors so far", Format.number(m, decimals: 0))).font(.callout) }
                }
                Text(L.s("storage.scan.x", "Reads the drive from start to end and times every block. Nothing is written. A full scan takes from minutes (SSD) to hours (large hard disk); keep the Mac on power."))
                    .font(.caption).foregroundStyle(.secondary)
                Picker("", selection: $rawMode) {
                    Text(L.s("storage.scan.mode-files", "Files on a volume (no password)")).tag(false)
                    Text(L.s("storage.scan.mode-device", "Whole disk, raw (needs password)")).tag(true)
                }
                .pickerStyle(.radioGroup).labelsHidden().disabled(scan.isRunning)
                if rawMode {
                    Text(L.s("storage.scan.raw-x", "Reads every block of the disk, used or not. On SSDs, blocks that hold no data answer instantly, so they show as fast. Your password is asked once; the reader only reads."))
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text(L.s("storage.scan.files-x", "Reads every file you can open on the volume, so it covers used space only. Files macOS protects are skipped."))
                        .font(.caption).foregroundStyle(.secondary)
                    Picker(L.s("storage.scan.volume", "Volume"), selection: Binding(get: { volumeID ?? vols.first?.id ?? "" }, set: { volumeID = $0 })) {
                        ForEach(vols) { Text($0.name).tag($0.id) }
                    }
                    .frame(maxWidth: 320).disabled(scan.isRunning)
                }
                HStack {
                    if scan.isRunning {
                        Button(role: .destructive) { scan.stop() } label: { Label(L.s("storage.stop", "Stop"), systemImage: "stop.fill") }
                            .buttonStyle(.borderedProminent).tint(.red)
                    } else {
                        Button { start(disk, vols) } label: { Label(L.s("storage.scan.start", "Start scan"), systemImage: "play.fill") }
                            .buttonStyle(.borderedProminent)
                            .disabled(!rawMode && vols.isEmpty)
                    }
                    Spacer()
                    Button(L.s("storage.window.drive-tests", "More drive tests")) { AppRouter.shared.openWindow(id: "drive-tests", value: disk.id) }
                }
                if [.usbStick, .sdCard].contains(disk.kind) {
                    Text(L.s("storage.scan.stick-hint", "For USB sticks and memory cards this scan is the only health check available.")).font(.caption)
                }
            }
        }
    }

    func start(_ disk: PhysicalDisk, _ vols: [VolumeInfo]) {
        if rawMode {
            if disk.isBootDisk {
                guard Confirm.ask(title: L.s("storage.scan.boot.title", "Scan the whole startup disk?"),
                                  message: L.s("storage.scan.boot.msg", "The scan reads the whole internal SSD. It is read-only but keeps the drive busy; the Mac may feel slower until it finishes or you stop it."),
                                  details: [L.s("storage.scan.duration-note", "Duration: depends on size and speed; you can stop at any time.")],
                                  confirmTitle: L.s("storage.scan.start", "Start scan")) else { return }
            }
            scan.start(target: .device(bsdName: disk.id), diskID: disk.id)
        } else {
            guard let v = vols.first(where: { $0.id == (volumeID ?? vols.first?.id) }), let mp = v.mountPoint else { return }
            let root = mp == "/" ? "/System/Volumes/Data" : mp
            scan.start(target: .volumeFiles(URL(fileURLWithPath: root)), diskID: disk.id)
        }
    }

    var progress: ScanProgress? {
        switch scan.state {
        case .running(let p): return p
        case .finished(let r): return r.progress
        case .stopped(let r): return r?.progress
        default: return nil
        }
    }

    @ViewBuilder var status: some View {
        switch scan.state {
        case .idle: EmptyView()
        case .failed(let msg):
            SectionCard(nil, alert: .warning) { Text(msg) }
        case .running(let p):
            SectionCard(L.s("storage.scan.running", "Scanning…")) {
                VStack(alignment: .leading, spacing: 6) {
                    ProgressView(value: p.fraction)
                    HStack(spacing: 16) {
                        Text(Format.percent(p.fraction * 100))
                        Text(Format.rate(p.mbps * 1_048_576))
                        Text(Format.clock(p.elapsed))
                        Text(L.s("storage.scan.slow-count", "{0} slow", p.slowBlocks))
                        Text(L.s("storage.scan.err-count", "{0} unreadable", p.errors))
                        if p.skippedFiles > 0 { Text(L.s("storage.scan.skipped", "{0} files skipped (no access)", p.skippedFiles)).foregroundStyle(.secondary) }
                    }
                    .font(.callout.monospacedDigit())
                    if let hot = p.pausedHot {
                        Text(L.s("storage.scan.paused-hot", "Paused: the drive reached {0}. The scan continues when it has cooled by 5 °C.", Format.temperature(hot))).foregroundStyle(.orange)
                    }
                    if let item = p.currentItem { Text(item).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
                }
            }
        case .finished(let r), .stopped(.some(let r)):
            let sev: Severity = r.progress.errors > 0 ? .critical : r.progress.slowBlocks > 0 ? .warning : .ok
            SectionCard(L.s("storage.scan.result", "Result"), alert: sev >= .warning ? sev : nil) {
                VStack(alignment: .leading, spacing: 6) {
                    if let reason = r.stoppedReason { Text(reason).font(.callout.weight(.medium)) }
                    Text(resultSentence(r)).font(.headline)
                    Text(L.s("storage.scan.summary", "{0} read in {1}, average {2}", Format.bytes(r.progress.bytesDone), Format.duration(r.progress.elapsed),
                             Format.rate(r.progress.bytesDone / max(1, r.progress.elapsed)))).font(.caption).foregroundStyle(.secondary)
                    if r.mode == .files {
                        Text(L.s("storage.scan.files-covered", "File scan: covers used space only. {0} files could not be opened and were skipped.", r.progress.skippedFiles)).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        case .stopped(.none):
            SectionCard(nil) { Text(L.s("storage.scan.stopped-user", "Scan stopped by user")) }
        }
    }

    func resultSentence(_ r: ScanResult) -> String {
        if r.progress.errors > 0 { return L.s("storage.scan.res-bad", "{0} blocks could not be read. Copy your data off this drive.", r.progress.errors) }
        if r.progress.slowBlocks > 0 { return L.s("storage.scan.res-slow", "Everything was readable, but {0} blocks were slow. Watch this drive.", r.progress.slowBlocks) }
        return L.s("storage.scan.res-ok", "Everything was read without errors.")
    }

    @ViewBuilder var results: some View {
        if let p = progress, p.blocksDone > 0 {
            let pal = Palette.current(scheme)
            let map = scan.liveMap
            SectionCard(L.s("storage.scan.map", "Block map"),
                        subtitle: L.s("storage.scan.map-legend", "One square = {0}", Format.bytes(p.bytesDone / Double(max(1, map.count))))) {
                VStack(alignment: .leading, spacing: 8) {
                    BlockMapView(cells: map).frame(height: 160)
                    HStack(spacing: 10) {
                        ForEach(BlockSpeed.allCases, id: \.self) { s in
                            HStack(spacing: 4) {
                                RoundedRectangle(cornerRadius: 2).fill(StorageUI.color(s, pal)).frame(width: 10, height: 10)
                                Text("\(s.label): \(p.histogram[s.rawValue])").font(.caption)
                            }
                        }
                    }
                }
            }
            SectionCard(L.s("storage.scan.curve", "Read speed along the drive")) {
                Sparkline(values: scan.liveCurve, color: pal.chartBlue, hoverFormat: { Format.rate($0 * 1_048_576) }).frame(height: 90)
            }
            if let problems = currentProblems, !problems.isEmpty {
                SectionCard(L.s("storage.scan.problems", "Slow or unreadable zones ({0})", problems.count)) {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(problems.prefix(100)) { z in
                            HStack {
                                RoundedRectangle(cornerRadius: 2).fill(StorageUI.color(z.worst, pal)).frame(width: 10, height: 10)
                                if let item = z.item {
                                    Text((item as NSString).abbreviatingWithTildeInPath).font(.caption).lineLimit(1).truncationMode(.middle)
                                    Spacer()
                                    Button { StorageUI.reveal(item) } label: { Image(systemName: "magnifyingglass") }.buttonStyle(.borderless)
                                } else {
                                    Text(L.s("storage.scan.zone", "Blocks {0}–{1}", z.start, z.end)).font(.caption.monospacedDigit())
                                    Spacer()
                                }
                                Text(z.worst.label).font(.caption)
                            }
                        }
                    }
                }
            }
        }
    }

    var currentProblems: [ScanProblem]? {
        switch scan.state {
        case .finished(let r): return r.problems
        case .stopped(let r): return r?.problems
        default: return nil
        }
    }
}

struct BlockMapView: View {
    let cells: [BlockSpeed]
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let p = Palette.current(scheme)
        Canvas { ctx, size in
            guard !cells.isEmpty else { return }
            let cols = 80
            let rows = max(1, Int(ceil(Double(cells.count) / Double(cols))))
            let w = size.width / CGFloat(cols), h = min(size.height / CGFloat(rows), w)
            for (i, c) in cells.enumerated() {
                let r = CGRect(x: CGFloat(i % cols) * w, y: CGFloat(i / cols) * h, width: max(1, w - 1), height: max(1, h - 1))
                ctx.fill(Path(r), with: .color(StorageUI.color(c, p)))
            }
        }
    }
}
