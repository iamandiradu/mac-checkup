import SwiftUI
import CheckupCore

/// Module descriptor wired into the app shell. Implementation schema: docs/schemas/benchmark-memory.md
/// Benchmark page (TP-27…TP-35; TP-36 legacy windows are covered by the page) and Memory page (SMP-19…SMP-24, SMP-42).
public enum BenchmarkMemoryModule {
    public static let id = "benchmark-memory"

    public static let descriptor: ModuleDescriptor = {
        LanguageStore.shared.register(bundle: .module)
        var m = ModuleDescriptor(id: id)
        m.pages = [
            PageDescriptor(id: .benchmark, group: .overview, order: 3, symbol: "speedometer",
                           title: { L.s("core.page.benchmark", "Benchmark") },
                           keywords: { [L.s("bench.kw.marks", "marks"), L.s("bench.kw.speed", "speed test"), "GPU", "SSD"] }) { BenchmarkPage() },
            PageDescriptor(id: .memory, group: .hardware, order: 1, symbol: "memorychip",
                           title: { L.s("core.page.memory", "Memory") },
                           keywords: { ["RAM", L.s("bench.kw.swap", "swap"), L.s("bench.kw.memtest", "memory test"), "Apple Diagnostics"] }) { MemoryPage() },
        ]
        m.healthChecks = healthChecks
        m.reportSections = { await reportSections() }
        m.diagnostics = diagnostics
        m.onLaunch = { onLaunch() }
        m.onTerminate = { onTerminate() }
        return m
    }()

    // MARK: Launch / quit

    @MainActor
    static func onLaunch() {
        ChangeJournal.shared.registerReverter(kind: EnergyMode.kind) { record in await EnergyMode.revert(record) }
        Task.detached(priority: .utility) { StorageBench.removeLeftovers() }
        // energy mode left raised by a crash during a benchmark: put it back (asks first)
        if let rec = ChangeJournal.shared.record(forKey: EnergyMode.journalKey) {
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                if Confirm.ask(title: L.s("bench.energy.leftTitle", "Put the energy mode back?"),
                               message: L.s("bench.energy.leftMessage", "The last benchmark changed the energy mode and could not put it back (the app was closed during the test). Put it back now? You can also do it later from Tools > History."),
                               details: EnergyMode.original(from: rec).map { [EnergyMode.revertScript(key: $0.key, original: $0.values)] } ?? [],
                               confirmTitle: L.s("bench.energy.leftButton", "Put back")) {
                    _ = await ChangeJournal.shared.revert(rec.id)
                }
            }
        }
    }

    @MainActor
    static func onTerminate() {
        BenchmarkRunner.shared.cancel()
        MemoryTestRunner.shared.stop()
        EnergyMode.revertAtQuit()
    }

    // MARK: Health checks

    static let healthChecks: [HealthCheckDefinition] = [
        HealthCheckDefinition(id: "benchmark-memory.pressure", group: .hardware, order: 20,
                              title: { L.s("bench.health.pressure", "Memory pressure now") }, timeout: 5) {
            let level = Sysctl.int("kern.memorystatus_vm_pressure_level").flatMap(MemoryPressure.init(rawValue:)) ?? .normal
            let c = MemoryChecks.pressure(level)
            return HealthCheckResult(id: "benchmark-memory.pressure", group: .hardware, title: L.s("bench.health.pressure", "Memory pressure now"),
                                     severity: c.severity, summary: MemoryChecks.checkText(c.key),
                                     advice: c.severity >= .warning ? L.s("bench.health.pressure.advice", "Close apps you do not need; check the top apps on the Memory page.") : nil,
                                     actionTitle: L.s("bench.health.open", "Open Memory"), action: .page(PageID.memory.rawValue, target: nil))
        },
        HealthCheckDefinition(id: "benchmark-memory.swap", group: .hardware, order: 21,
                              title: { L.s("bench.health.swap", "Swap use") }, timeout: 5) {
            let f = MemoryFacts.readFast()
            let c = MemoryChecks.swap(usedBytes: f.swap?.usedBytes ?? 0, totalMemory: f.totalBytes)
            return HealthCheckResult(id: "benchmark-memory.swap", group: .hardware, title: L.s("bench.health.swap", "Swap use"),
                                     severity: c.severity, summary: MemoryChecks.checkText(c.key) + (f.swap.map { " (" + Format.bytes($0.usedBytes) + ")" } ?? ""),
                                     advice: c.severity >= .warning ? L.s("bench.health.swap.advice", "Restart to clear swap; if it fills again quickly, the Mac needs more memory than it has for this work.") : nil,
                                     actionTitle: L.s("bench.health.open", "Open Memory"), action: .page(PageID.memory.rawValue, target: nil))
        },
        HealthCheckDefinition(id: "benchmark-memory.lastTest", group: .hardware, order: 22,
                              title: { L.s("bench.health.lastTest", "Last memory test") }, timeout: 5) {
            let title = L.s("bench.health.lastTest", "Last memory test")
            guard let r = TestResultStore.shared.latest(kind: "memory-test") else {
                return HealthCheckResult(id: "benchmark-memory.lastTest", group: .hardware, title: title, severity: .notTested,
                                         summary: L.s("bench.mem.test.never", "The memory test has not been run on this Mac yet."),
                                         actionTitle: L.s("bench.health.runTest", "Run the memory test"), action: .page(PageID.memory.rawValue, target: "test"))
            }
            let old = Date().timeIntervalSince(r.date) > 30 * 86400
            let sev: Severity = r.integrityErrors > 0 ? .critical : (r.passed ? .ok : .info)
            let summary = r.integrityErrors > 0
                ? L.s("bench.health.lastTest.failed", "{0} memory errors found on {1}.", r.integrityErrors, Format.date(r.date))
                : (r.passed ? L.s("bench.health.lastTest.ok", "No errors on {0}.", Format.date(r.date))
                            : L.s("bench.health.lastTest.stopped", "Stopped before the end on {0}; no errors in what was checked.", Format.date(r.date)))
            return HealthCheckResult(id: "benchmark-memory.lastTest", group: .hardware, title: title, severity: sev, summary: summary,
                                     advice: r.integrityErrors > 0 ? L.s("bench.mem.result.failAdvice", "Run Apple Diagnostics and contact Apple or an authorised service provider: memory is part of the chip and cannot be replaced separately.") : nil,
                                     actionTitle: L.s("bench.health.runTest", "Run the memory test"), action: .page(PageID.memory.rawValue, target: "test"),
                                     tag: old ? L.s("bench.health.oldTest", "OLD TEST") : nil)
        },
    ]

    // MARK: Report sections

    static func reportSections() async -> [ReportSection] {
        var out: [ReportSection] = []
        // Memory
        let f = await MemoryFacts.load()
        let pressure = Sysctl.int("kern.memorystatus_vm_pressure_level").flatMap(MemoryPressure.init(rawValue:)) ?? .normal
        let p = MemoryChecks.pressure(pressure)
        var rows: [ReportRow] = [ReportRow(L.s("bench.mem.total", "Total"), Format.bytes(f.totalBytes))]
        if let t = f.type { rows.append(ReportRow(L.s("bench.mem.type", "Type"), t)) }
        if let mk = f.manufacturer { rows.append(ReportRow(L.s("bench.mem.maker", "Maker"), mk)) }
        rows.append(ReportRow(L.s("bench.health.pressure", "Memory pressure now"), MemoryChecks.checkText(p.key), severity: p.severity))
        if let s = f.swap {
            let c = MemoryChecks.swap(usedBytes: s.usedBytes, totalMemory: f.totalBytes)
            rows.append(ReportRow(L.s("bench.health.swap", "Swap use"), L.s("bench.mem.swapOf", "Swap {0} of {1}", Format.bytes(s.usedBytes), Format.bytes(s.totalBytes)), severity: c.severity))
        }
        let test = AppPaths.readJSON(MemoryTestResult.self, from: AppPaths.benchmark.appendingPathComponent(MemoryTestRunner.resultFile))
        if let r = test {
            rows.append(ReportRow(L.s("bench.health.lastTest", "Last memory test"), MemoryTestCard.verdict(r),
                                  severity: r.errorCount > 0 ? .critical : (r.passed ? .ok : .info)))
        } else {
            rows.append(ReportRow(L.s("bench.health.lastTest", "Last memory test"), L.s("bench.mem.test.never", "The memory test has not been run on this Mac yet."), severity: .notTested))
        }
        let code: String = SettingsStore.shared.value("benchmark-memory.appleDiagnosticsCode", default: "")
        if !code.isEmpty { rows.append(ReportRow(L.s("bench.mem.ad.title", "Apple Diagnostics"), code)) }
        out.append(ReportSection(id: "benchmark-memory.memory", title: L.s("core.page.memory", "Memory"),
                                 severity: Severity.worst(rows.compactMap(\.severity)),
                                 summary: L.s("bench.report.memory.summary", "{0} unified memory, part of the Apple silicon chip.", Format.bytes(f.totalBytes)),
                                 rows: rows))
        // Benchmark
        if let run = BenchmarkHistory(folder: AppPaths.benchmark).latest {
            var brows: [ReportRow] = []
            if run.general > 0 {
                let c = Scoring.performanceClass(run.general)
                brows.append(ReportRow(L.s("bench.general", "General mark"), "\(Format.number(run.general, decimals: 1)) — \(c.title) (\(c.goodFor))"))
            }
            var table: [[String]] = []
            let suspects = Set(run.suspects.map(\.field))
            for t in BenchTest.runOrder where run.tested.contains(t) {
                for (field, scale) in Scoring.fields(t) {
                    guard let v = Scoring.valueText(field, raw: run.raw) else { continue }
                    let m = suspects.contains(field) ? "?" : (Scoring.mark(Scoring.scoredValue(field, raw: run.raw), scale).map { Format.number($0, decimals: 1) } ?? "")
                    table.append([t.title, Scoring.fieldTitle(field), v, m])
                }
                if let mk = run.marks[t] { brows.append(ReportRow(t.title, Format.number(mk, decimals: 1))) }
                if let e = run.testErrors[t] { brows.append(ReportRow(t.title, BenchmarkRunner.errorText(e), severity: .info)) }
            }
            var notes = run.notes.map(BenchmarkRunner.noteText)
            notes.append(L.s("bench.estimates", "Marks are first estimates for Apple silicon and are not comparable with SMD Win marks."))
            out.append(ReportSection(id: "benchmark-memory.benchmark", title: L.s("core.page.benchmark", "Benchmark"),
                                     summary: L.s("bench.report.summary", "Run on {0}{1}.", Format.date(run.date, time: true), run.cancelled ? " · " + L.s("bench.run.stopped", "Test stopped") : ""),
                                     rows: brows,
                                     table: ReportTable(headers: [L.s("bench.report.component", "Component"), L.s("bench.report.test", "Test"), L.s("bench.report.value", "Value"), L.s("bench.report.mark", "Mark")], rows: table),
                                     notes: notes, duration: run.duration))
        }
        return out
    }

    // MARK: Diagnostics

    static let diagnostics: [DiagnosticContribution] = [
        DiagnosticContribution(id: "benchmark-memory.benchmark", title: { L.s("bench.diag.benchmark", "Benchmark history and records") },
                               detail: { L.s("bench.diag.benchmark.detail", "benchmark-history.json and the text records of the last 10 runs") }) { folder, _ in
            let fm = FileManager.default
            let src = AppPaths.benchmark
            let dst = folder.appendingPathComponent("Benchmark")
            try? fm.createDirectory(at: dst, withIntermediateDirectories: true)
            for name in (try? fm.contentsOfDirectory(atPath: src.path)) ?? [] where name.hasSuffix(".json") || name.hasSuffix(".txt") {
                guard name != "pending-temp-files.json" else { continue }
                try? fm.copyItem(at: src.appendingPathComponent(name), to: dst.appendingPathComponent(name))
            }
        },
        DiagnosticContribution(id: "benchmark-memory.memory", title: { L.s("bench.diag.memory", "Memory facts and last memory test") },
                               detail: { L.s("bench.diag.memory.detail", "memory-test-last.json and memory hardware facts") }) { folder, _ in
            let f = await MemoryFacts.load()
            var lines = ["total: \(f.totalBytes)", "type: \(f.type ?? "")", "maker: \(f.manufacturer ?? "")", "chip: \(f.chipName)", "pageSize: \(f.pageSize)"]
            if let s = f.swap { lines.append("swap: used \(s.usedBytes) of \(s.totalBytes), encrypted \(s.encrypted)") }
            if let c = f.compression { lines.append("compressor: \(c.compressedPages) pages holding \(c.uncompressedPages) pages") }
            try? lines.joined(separator: "\n").write(to: folder.appendingPathComponent("memory-facts.txt"), atomically: true, encoding: .utf8)
            let res = AppPaths.benchmark.appendingPathComponent(MemoryTestRunner.resultFile)
            if FileManager.default.fileExists(atPath: res.path) {
                try? FileManager.default.copyItem(at: res, to: folder.appendingPathComponent(MemoryTestRunner.resultFile))
            }
        },
    ]
}
