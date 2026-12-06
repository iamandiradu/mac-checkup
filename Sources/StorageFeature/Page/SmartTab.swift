import SwiftUI
import CheckupCore

struct SmartTab: View {
    @ObservedObject private var store = StorageStore.shared
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let disk = store.selectedDisk {
                    let v = store.verdict(for: disk)
                    let hist = store.history(for: disk)
                    SectionCard(disk.title, alert: v.severity >= .warning ? v.severity : nil) {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack { StatusPill(v.word, severity: v.severity); Text(v.headline).font(.headline) }
                            if let s = disk.smart, s.hasDetail {
                                Text(SmartExplain.summary(SmartExplain.rows(for: s))).foregroundStyle(.secondary)
                            }
                            if !v.reasons.isEmpty { ProblemList(v.reasons, allGoodText: "") }
                            if !v.notes.isEmpty {
                                Text(L.s("storage.smart.notes", "Not counted in the verdict: {0}", v.notes.joined(separator: ", "))).font(.caption).foregroundStyle(.secondary)
                            }
                            sourceLine(disk)
                        }
                    }
                    if let s = disk.smart, s.hasDetail {
                        identity(disk, s)
                        table(s)
                        if let log = s.errorLog, !log.isEmpty { errorLogCard(log) }
                        historyCard(hist)
                    } else {
                        noData(disk)
                    }
                    SelfTestCard(disk: disk)
                }
            }
            .padding(.bottom, 20)
        }
    }

    @ViewBuilder func sourceLine(_ d: PhysicalDisk) -> some View {
        let s = d.smart
        let text: String = {
            switch s?.source {
            case .nvmeInterface?: return L.s("storage.source.nvme", "Read directly from the NVMe health log.")
            case .diskutil?: return L.s("storage.source.diskutil", "NVMe health log as reported by macOS (diskutil).")
            case .ataInterface?: return L.s("storage.source.ata", "Read directly from the drive's ATA SMART data.")
            case .smartctl?: return L.s("storage.source.smartctl", "Read with smartctl.")
            case .systemProfiler?: return L.s("storage.source.basic", "Basic status only (Verified / Failing). Detailed health data needs smartctl (brew install smartmontools).")
            default: return L.s("storage.source.none", "No health data source answered for this drive.")
            }
        }()
        Text(text).font(.caption).foregroundStyle(.secondary)
    }

    @ViewBuilder func identity(_ d: PhysicalDisk, _ s: SmartData) -> some View {
        SectionCard(L.s("storage.smart.identity", "Drive")) {
            VStack(alignment: .leading, spacing: 2) {
                FactRow(L.s("storage.smart.model", "Model"), s.model ?? d.model)
                FactRow(L.s("storage.smart.serial", "Serial number"), s.serial ?? d.serial)
                FactRow(L.s("storage.smart.firmware", "Firmware"), s.firmware ?? d.firmware)
                FactRow(L.s("storage.smart.capacity", "Capacity"), Format.bytes(d.sizeBytes))
                FactRow(L.s("storage.smart.nvme-version", "NVMe version"), s.nvmeVersion)
                FactRow(L.s("storage.smart.status", "SMART status"), d.smartStatus)
            }
        }
    }

    @ViewBuilder func table(_ s: SmartData) -> some View {
        let rows = SmartExplain.rows(for: s)
        let p = Palette.current(scheme)
        SectionCard(L.s("storage.smart.table", "All health values"), subtitle: s.isNVMe ? L.s("storage.smart.nvme-note", "Values of the NVMe health log") : nil) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(rows) { r in
                    HStack(alignment: .top, spacing: 10) {
                        StatusDot(r.status).padding(.top, 4)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text(r.name).font(.callout.weight(.medium))
                                Text(r.code).font(.caption2.monospaced()).foregroundStyle(.secondary)
                            }
                            Text(r.meaning).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            if let l = r.limit { Text(l).font(.caption2).foregroundStyle(.secondary) }
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(r.value.isEmpty ? (r.raw ?? "") : r.value).font(.callout.monospacedDigit())
                                .foregroundStyle(r.status >= .warning ? p.color(for: r.status) : .primary)
                            if let t = r.threshold { Text(L.s("storage.smart.threshold", "limit {0}", t)).font(.caption2).foregroundStyle(.secondary) }
                            if let raw = r.raw, !r.value.isEmpty { Text(L.s("storage.smart.raw", "raw {0}", raw)).font(.caption2).foregroundStyle(.secondary) }
                        }
                    }
                    .padding(.vertical, 6)
                    .background(r.status >= .warning ? p.color(for: r.status).opacity(0.06) : .clear)
                    Divider()
                }
            }
        }
    }

    @ViewBuilder func errorLogCard(_ log: [NVMeErrorEntry]) -> some View {
        let media = log.filter(\.isMediaError).count
        SectionCard(L.s("storage.errlog.title", "Drive error log ({0} newest entries)", log.count),
                    subtitle: media > 0 ? L.s("storage.errlog.media", "{0} entries are media errors: the flash could not deliver data.", media)
                                        : L.s("storage.errlog.harmless", "No media errors: these entries are commands the drive turned down, usually harmless."),
                    alert: media > 0 ? .warning : nil) {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(log, id: \.errorCount) { e in
                    HStack(alignment: .top) {
                        StatusDot(e.isMediaError ? .warning : .info).padding(.top, 3)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(SmartExplain.errorEntry(e)).font(.callout)
                            Text(SmartExplain.errorEntryDetail(e)).font(.caption2.monospaced()).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder func historyCard(_ hist: [SmartSample]) -> some View {
        SectionCard(L.s("storage.history.title", "History"), subtitle: L.s("storage.history.subtitle", "{0} readings, saved at most once an hour while the app runs", hist.count)) {
            VStack(alignment: .leading, spacing: 8) {
                if hist.count < 2 {
                    Text(L.s("storage.history.few", "Not enough readings yet. The history grows while Mac Checkup runs.")).foregroundStyle(.secondary)
                } else {
                    let temps = hist.map { $0.temperatureC }
                    if temps.contains(where: { $0 != nil }) {
                        Text(L.s("storage.strip.temp", "Temperature")).font(.caption).foregroundStyle(.secondary)
                        Sparkline(values: temps, hoverFormat: { Format.temperature($0) }).frame(height: 50)
                    }
                    let written = hist.map { $0.dataWrittenBytes }
                    if written.contains(where: { $0 != nil }) {
                        Text(L.s("storage.nvme.written", "Data written")).font(.caption).foregroundStyle(.secondary)
                        Sparkline(values: written, hoverFormat: { Format.bytes($0) }).frame(height: 50)
                    }
                    Text(L.s("storage.history.range", "From {0} to {1}", Format.date(hist.first!.date), Format.date(hist.last!.date))).font(.caption).foregroundStyle(.secondary)
                }
                if let f = SmartHistory.forecast(hist) {
                    Label(SmartHistory.forecastText(f), systemImage: "hourglass").font(.callout)
                } else {
                    Text(L.s("storage.forecast.none", "Endurance forecast: needs readings at least 3 days apart and a drive that reports at least 1 % wear.")).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder func noData(_ d: PhysicalDisk) -> some View {
        SectionCard(L.s("storage.smart.no-data", "This drive does not report health data")) {
            VStack(alignment: .leading, spacing: 6) {
                Text(L.s("storage.smart.no-data.x", "USB sticks, memory cards and most USB enclosures do not pass health data to macOS. The surface scan still shows whether every part of the drive can be read."))
                if let reason = d.smart?.limitation, reason != "basic" {
                    DisclosureGroup(L.s("storage.details", "Details")) { Text(reason).font(.caption.monospaced()).textSelection(.enabled) }
                }
                if SmartReader.smartctlPath == nil {
                    Text(L.s("storage.smart.install-hint", "Tip: with smartctl installed (Homebrew: brew install smartmontools) Mac Checkup can read more external drives, including some USB bridges.")).font(.caption).foregroundStyle(.secondary)
                }
                Button(L.s("storage.smart.go-scan", "Run a surface scan")) { StorageStore.shared.tab = .tests }
            }
        }
    }
}

/// SMART self-tests (smartctl only). Hidden with an explanation when the drive cannot self-test.
struct SelfTestCard: View {
    let disk: PhysicalDisk
    @ObservedObject private var st = SelfTestStore.shared

    var body: some View {
        SectionCard(L.s("storage.selftest.title", "Drive self-test")) {
            VStack(alignment: .leading, spacing: 8) {
                if let reason = SelfTestStore.unavailableReason(disk) {
                    Text(reason).foregroundStyle(.secondary)
                    HStack {
                        Button(L.s("storage.smart.go-scan", "Run a surface scan")) { StorageStore.shared.tab = .tests }
                        if disk.kind == .appleInternal {
                            Button(L.s("storage.selftest.apple-diag", "About Apple Diagnostics")) {
                                AppRouter.shared.perform(.url("https://support.apple.com/102550"))
                            }
                        }
                    }
                } else {
                    Text(L.s("storage.selftest.x", "The test runs inside the drive; you can keep working. Progress is checked every 15 seconds.")).font(.caption).foregroundStyle(.secondary)
                    HStack {
                        Button(L.s("storage.selftest.short", "Short test (~2 min)")) { st.start(disk, .short) }.disabled(st.runningDisk != nil)
                        Button(L.s("storage.selftest.long", "Extended test (hours)")) { st.start(disk, .long) }.disabled(st.runningDisk != nil)
                        if st.runningDisk == disk.id && SelfTestStore.canAbort(disk) { Button(L.s("storage.selftest.abort", "Abort")) { st.abort(disk) } }
                    }
                    if let other = st.runningDisk, other != disk.id {
                        Text(L.s("storage.selftest.other", "A self-test is already running on another drive.")).font(.caption)
                    }
                    if st.runningDisk == disk.id && !SelfTestStore.canAbort(disk) {
                        Text(L.s("storage.selftest.no-abort", "This test cannot be stopped from here without smartctl. It ends on its own; restarting or unplugging the drive also stops it.")).font(.caption).foregroundStyle(.secondary)
                    }
                    if st.runningDisk == disk.id {
                        Text(st.percentRemaining.map { L.s("storage.selftest.progress", "Test running… about {0} complete", Format.percent(Double(100 - $0))) }
                             ?? L.s("storage.selftest.running", "Test running…")).font(.callout)
                    }
                    if let msg = st.message { Text(msg).font(.caption) }
                    if let last = st.lastResult[disk.id] ?? disk.smart?.selfTest?.lastResult {
                        Text(L.s("storage.selftest.last", "Last result: {0}", last)).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}

@MainActor
final class SelfTestStore: ObservableObject {
    static let shared = SelfTestStore()
    @Published var runningDisk: String?
    @Published var percentRemaining: Int?
    @Published var message: String?
    @Published var lastResult: [String: String] = [:]
    private var poll: Task<Void, Never>?

    static func unavailableReason(_ d: PhysicalDisk) -> String? {
        if d.kind == .appleInternal {
            return L.s("storage.selftest.apple", "Apple's internal SSD has no self-test you can start. Use the surface scan to read the whole drive, or Apple Diagnostics (hold the power button at startup, then press Command-D).")
        }
        if SmartReader.usesPlugInSelfTest(d.smart) { return nil }
        if SmartReader.smartctlPath == nil {
            return L.s("storage.selftest.no-smartctl", "Self-tests need smartctl (Homebrew: brew install smartmontools). macOS has no built-in way to start them.")
        }
        if d.smart?.selfTest?.supported != true {
            return L.s("storage.selftest.unsupported", "This drive (or its USB adapter) does not support self-tests.")
        }
        return nil
    }

    /// Abort needs smartctl (`-X`); the ATA plug-in has no abort call.
    static func canAbort(_ d: PhysicalDisk) -> Bool { SmartReader.smartctlPath != nil }

    func start(_ d: PhysicalDisk, _ kind: SmartReader.SelfTestKind) {
        guard runningDisk == nil else { return }
        message = nil
        Task {
            if SmartReader.usesPlugInSelfTest(d.smart) {
                if await SmartReader.startPlugInSelfTest(bsd: d.id, kind: kind) {
                    runningDisk = d.id
                    ActivityLog.shared.add(tool: "SMART self-test", note: "\(kind.rawValue) \(d.model)", kind: .info)
                    pollLoop(d)
                } else {
                    message = L.s("storage.selftest.failed", "The test could not be started: {0}", L.s("storage.selftest.refused", "the drive refused the command."))
                }
                return
            }
            var r = await SmartReader.startSelfTest(bsd: d.id, kind: kind)
            if !r.ok, (r.stdout + r.stderr).lowercased().contains("permission"), let tool = SmartReader.smartctlPath {
                let script = CommandRunner.shellCommand(tool, ["-t", kind.rawValue, "/dev/" + d.id])
                guard Confirm.ask(title: L.s("storage.selftest.admin.title", "Start the self-test as administrator?"),
                                  message: L.s("storage.selftest.admin.msg", "This drive only accepts the command with administrator rights. The test reads the drive; it changes nothing."),
                                  details: [script], confirmTitle: L.s("storage.selftest.start", "Start")) else { return }
                r = await CommandRunner.runAdmin(script: script)
                if r.cancelledByUser { return }
            }
            if r.ok || r.stdout.contains("Testing has begun") || r.stdout.contains("Self-test has begun") {
                runningDisk = d.id
                ActivityLog.shared.add(tool: "SMART self-test", note: "\(kind.rawValue) \(d.model)", kind: .info)
                pollLoop(d)
            } else {
                message = L.s("storage.selftest.failed", "The test could not be started: {0}", (r.stderr.isEmpty ? r.stdout : r.stderr).trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }
    }

    func abort(_ d: PhysicalDisk) {
        Task {
            _ = await SmartReader.abortSelfTest(bsd: d.id)
            poll?.cancel(); runningDisk = nil; percentRemaining = nil
            message = L.s("storage.selftest.aborted", "Test aborted.")
        }
    }

    private func pollLoop(_ d: PhysicalDisk) {
        poll?.cancel()
        poll = Task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 15_000_000_000)
                let status = SmartReader.usesPlugInSelfTest(d.smart) ? await SmartReader.plugInSelfTestStatus(bsd: d.id)
                                                                      : await SmartReader.selfTestStatus(bsd: d.id)
                guard let info = status else { continue }
                percentRemaining = info.percentRemaining
                if !info.running {
                    runningDisk = nil; percentRemaining = nil
                    if let r = info.lastResult { lastResult[d.id] = r }
                    NotificationHub.shared.post(AppNotification(kind: .testFinished, severity: info.lastResultPassed == false ? .critical : .ok,
                        title: L.s("storage.selftest.done", "Drive self-test finished"), body: info.lastResult ?? d.model, page: .storage))
                    break
                }
            }
        }
    }
}
