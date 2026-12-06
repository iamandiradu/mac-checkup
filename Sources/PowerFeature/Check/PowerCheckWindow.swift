import SwiftUI
import AppKit
import CheckupCore

/// System reports: the macOS analog of `powercfg /energy` and `/sleepstudy`.
enum PowerReports {
    /// Saves raw pmset dumps into a new folder in the reports folder. Returns the folder.
    static func saveSystemReports() async -> URL? {
        let folder = AppPaths.reportsEffective.appendingPathComponent("MacCheckup_PowerReports_\(AppPaths.fileStamp())")
        do { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) } catch { return nil }
        for (file, args) in [("pmset-custom.txt", ["-g", "custom"]), ("pmset-cap.txt", ["-g", "cap"]), ("pmset-assertions.txt", ["-g", "assertions"]),
                             ("pmset-sched.txt", ["-g", "sched"]), ("pmset-stats.txt", ["-g", "stats"]), ("pmset-ps.txt", ["-g", "ps"]),
                             ("pmset-therm.txt", ["-g", "therm"])] {
            let r = await PowerEnvironment.shell.run(Pmset.path, args, timeout: 20)
            try? (r.stdout + r.stderr).write(to: folder.appendingPathComponent(file), atomically: true, encoding: .utf8)
        }
        // Power log: last 7 days only.
        let cutoff = Date().addingTimeInterval(-7 * 86400)
        var lines: [String] = []
        for await line in CommandRunner.stream(Pmset.path, ["-g", "log"], timeout: 60, mergeStderr: false) {
            if let (d, _, _) = Pmset.splitLogLine(line), d < cutoff { continue }
            lines.append(line)
        }
        try? lines.joined(separator: "\n").write(to: folder.appendingPathComponent("pmset-log-7days.txt"), atomically: true, encoding: .utf8)
        ActivityLog.shared.add(tool: L.s("power.reports.title", "Energy system reports"), note: folder.path, kind: .ok)
        return folder
    }

    /// Wake causes of the last 7 days, most common first (pure).
    static func wakeHistogram(_ events: [PowerEvent], since: Date) -> [(WakeCause, Int)] {
        var counts: [WakeCause: Int] = [:]
        for e in events where (e.kind == .wake || e.kind == .darkWake) && e.date >= since {
            counts[WakeCause.classify(e.detail), default: 0] += 1
        }
        return counts.sorted { $0.value > $1.value }
    }

    /// Local HTML "full report": findings, sleep blockers, wake histogram, stats and an optional energy sample.
    @MainActor
    static func fullReport(sampleSeconds: Int) async -> URL? {
        let store = PowerStore.shared
        await store.refresh()
        await store.loadHistory()
        var sections: [ReportSection] = []
        let findings = store.findings()
        sections.append(ReportSection(id: "power.check", title: L.s("power.window.power-check", "Power check"),
                                      severity: Severity.worst(findings.map(\.severity)), summary: PowerCheck.summary(findings),
                                      rows: findings.map { ReportRow($0.title, $0.explanation, severity: $0.severity) }))
        let a = store.assertions.processes
        if !a.isEmpty {
            sections.append(ReportSection(id: "power.assertions", title: L.s("power.awake.cardTitle", "What keeps the Mac awake"),
                                          table: ReportTable(headers: [L.s("power.report.process", "Process"), L.s("power.report.type", "Type"),
                                                                       L.s("power.report.reason", "Reason"), L.s("power.report.held", "Held for")],
                                                             rows: a.map { [$0.process, $0.type, $0.name, $0.ageSeconds.map { Format.duration($0) } ?? ""] })))
        }
        let hist = wakeHistogram(store.events, since: Date().addingTimeInterval(-7 * 86400))
        if !hist.isEmpty {
            sections.append(ReportSection(id: "power.wakes", title: L.s("power.report.wakes", "Wake-ups in the last 7 days"),
                                          rows: hist.map { ReportRow($0.0.text, "\($0.1)") }))
        }
        if !store.stats.isEmpty {
            sections.append(ReportSection(id: "power.stats", title: L.s("power.report.stats", "Sleep statistics since start-up"),
                                          rows: store.stats.sorted { $0.key < $1.key }.map { ReportRow($0.key, "\($0.value)") }))
        }
        if sampleSeconds > 0 {
            SensorHub.shared.beginBoost()
            var whole: [Double] = [], cpu: [Double] = [], gpu: [Double] = []
            // Poll the latest snapshot once a second: ends on time even when sampling is paused or no sensor answers.
            var lastCount = -1
            for _ in 0..<sampleSeconds {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let s = SensorHub.shared.latest, SensorHub.shared.sampleCount != lastCount else { continue }
                lastCount = SensorHub.shared.sampleCount
                if let w = PowerNowModel.wholeMacWatts(s) { whole.append(w) }
                if let c = s.cpuPower { cpu.append(c) }
                if let g = s.gpuPower { gpu.append(g) }
            }
            SensorHub.shared.endBoost()
            func avg(_ v: [Double]) -> String? { v.isEmpty ? nil : Format.watts(v.reduce(0, +) / Double(v.count)) }
            sections.append(ReportSection(id: "power.sample", title: L.s("power.report.sample", "Energy sample ({0} s)", sampleSeconds),
                                          rows: [avg(whole).map { ReportRow(L.s("power.now.whole", "Whole Mac"), $0) },
                                                 avg(cpu).map { ReportRow(L.s("power.now.cpu", "Processor (CPU)"), $0) },
                                                 avg(gpu).map { ReportRow(L.s("power.now.gpu", "Graphics (GPU)"), $0) }].compactMap { $0 }))
        }
        sections += await PowerModule.reportSections()
        let doc = ReportDocument(title: L.s("power.report.title", "Energy report"), subtitle: MachineInfo.current.marketingName ?? MachineInfo.current.modelIdentifier,
                                 overall: (PowerCheck.summary(findings), Severity.worst(findings.map(\.severity))), sections: sections)
        let url = ReportExporter.defaultURL(name: "EnergyReport", kind: .html)
        do {
            try ReportExporter.write(doc, kind: .html, to: url)
            NSWorkspace.shared.open(url)
            return url
        } catch {
            return nil
        }
    }
}

struct PowerCheckView: View {
    @ObservedObject private var store = PowerStore.shared
    @State private var done: Set<String> = []
    @State private var working = false
    @State private var withSample = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L.s("power.check.subtitle", "Settings and apps that waste energy or stop sleep")).foregroundStyle(.secondary)
            if store.phase == .loading && store.settings.isEmpty {
                StateView(.loading(L.s("power.check.checking", "Checking settings and apps…")))
            } else if case .failed(let m) = store.phase {
                StateView(.failed(m))
                Button(L.s("power.retry", "Try again")) { Task { await store.refresh() } }
            } else {
                let findings = store.findings()
                HStack {
                    Text(PowerCheck.summary(findings)).font(.headline)
                    Spacer()
                    let safe = findings.filter { $0.fix?.isSafe == true && !done.contains($0.id) }
                    if safe.count > 1 {
                        Button(L.s("power.check.fixAll", "Fix all safe ({0})", safe.count)) { Task { await fixAll(safe) } }.disabled(working)
                    }
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(findings) { f in row(f) }
                    }
                }
            }
            Divider()
            HStack {
                Button(L.s("power.reports.save", "Save system reports")) {
                    Task { working = true; if let u = await PowerReports.saveSystemReports() { ReportExporter.reveal(u) }; working = false }
                }
                Button(L.s("power.reports.full", "Full report (HTML)")) {
                    Task { working = true; _ = await PowerReports.fullReport(sampleSeconds: withSample ? 60 : 0); working = false }
                }
                Toggle(L.s("power.reports.sample", "Include a 60-second energy sample"), isOn: $withSample)
                Spacer()
                if working { ProgressView().controlSize(.small) }
            }
            .disabled(working)
        }
        .padding(16)
        .task { await store.refreshIfStale(10); await store.loadHistory() }
    }

    private func row(_ f: PowerFinding) -> some View {
        let isDone = done.contains(f.id)
        return HStack(alignment: .top, spacing: 10) {
            StatusDot(isDone ? .ok : f.severity, size: 11).padding(.top, 4)
            VStack(alignment: .leading, spacing: 2) {
                Text(f.title).fontWeight(.semibold)
                Text(f.explanation).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if let fix = f.fix, let t = f.fixTitle {
                Button(isDone ? L.s("power.check.done", "Done") : t) {
                    Task { working = true; if await PowerActions.perform(fix, title: f.title) { done.insert(f.id) }; working = false }
                }
                .disabled(isDone || working)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.06)))
    }

    /// One confirmation and one admin prompt for every revertible settings fix.
    @MainActor
    private func fixAll(_ list: [PowerFinding]) async {
        working = true
        let changes = list.flatMap { f -> [PmsetChange] in if case .pmset(let c)? = f.fix { return c }; return [] }
        let r = await PowerActions.confirmAndApply(changes, title: L.s("power.check.fixAllTitle", "Power check: fix all safe"),
                                                   message: L.s("power.fix.message", "This changes the following energy settings:"))
        if r == .applied { done.formUnion(list.map(\.id)) }
        working = false
    }
}

/// Power Check card on the page: summary + open the window.
struct PowerCheckCard: View {
    @ObservedObject private var store = PowerStore.shared
    var body: some View {
        let findings = store.phase == .loaded ? store.findings() : []
        let problems = findings.filter { $0.severity >= .info }
        SectionCard(L.s("power.window.power-check", "Power check"), subtitle: store.phase == .loaded ? PowerCheck.summary(findings) : nil,
                    alert: problems.contains { $0.severity >= .warning } ? .warning : nil, accessory: {
            Button(L.s("power.check.open", "Open Power check")) { AppRouter.shared.openWindow(id: "power-check") }
        }) {
            if store.phase == .loaded {
                ProblemList(problems.map { Problem(id: $0.id, severity: $0.severity, title: $0.title, explanation: $0.explanation,
                                                   actionTitle: $0.fix != nil ? $0.fixTitle : nil, action: $0.fix != nil ? .window("power-check") : nil) },
                            allGoodText: L.s("power.check.allFine", "Everything looks fine."), limit: 4)
            } else if case .failed(let m) = store.phase {
                StateView(.failed(m))
            } else {
                StateView(.loading(nil))
            }
        }
    }
}
