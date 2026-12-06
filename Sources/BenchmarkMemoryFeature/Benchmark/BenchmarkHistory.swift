import Foundation
import CheckupCore

/// Last 10 benchmark runs (benchmark-history.json) and the plain-text record of each run
/// (benchmark-yyyyMMdd-HHmmss.txt, newest 10 kept) in `AppPaths.benchmark`.
final class BenchmarkHistory {
    static let limit = 10
    static let shared = BenchmarkHistory(folder: AppPaths.benchmark)

    let folder: URL
    var url: URL { folder.appendingPathComponent("benchmark-history.json") }
    private(set) var runs: [BenchRun] = []
    private let lock = NSLock()

    init(folder: URL) {
        self.folder = folder
        runs = AppPaths.readJSON([BenchRun].self, from: folder.appendingPathComponent("benchmark-history.json")) ?? []
    }

    /// Adds a run (newest first) and trims to the last 10.
    func add(_ run: BenchRun) {
        lock.lock(); defer { lock.unlock() }
        runs = Self.trimmed([run] + runs.filter { $0.id != run.id })
        do { try AppPaths.writeJSON(runs, to: url) } catch { AppLog.swallowed(error) }
    }

    var latest: BenchRun? { runs.first }

    /// Newest first, at most `limit`.
    static func trimmed(_ list: [BenchRun]) -> [BenchRun] {
        Array(list.sorted { $0.date > $1.date }.prefix(limit))
    }

    /// The run before `run` (for "compared with the previous run"), skipping stopped runs.
    static func previous(of run: BenchRun, in list: [BenchRun]) -> BenchRun? {
        list.filter { $0.date < run.date && !$0.cancelled && $0.general > 0 }.max { $0.date < $1.date }
    }

    /// Per-component difference with the previous run, in marks (positive = better now).
    static func comparison(_ run: BenchRun, previous: BenchRun) -> [BenchTest: Double] {
        var out: [BenchTest: Double] = [:]
        for t in BenchTest.allCases {
            if let a = run.marks[t], let b = previous.marks[t] { out[t] = Scoring.round1(a - b) }
        }
        return out
    }

    // MARK: Text record

    /// Writes the text record and keeps the newest 10. Returns the file URL.
    @discardableResult
    func writeRecord(_ text: String, date: Date) -> URL? {
        let name = "benchmark-" + Self.stamp(date) + ".txt"
        let file = folder.appendingPathComponent(name)
        do {
            try text.data(using: .utf8)?.write(to: file, options: .atomic)
        } catch { AppLog.swallowed(error); return nil }
        Self.pruneRecords(in: folder, keep: Self.limit)
        return file
    }

    static func stamp(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f.string(from: d)
    }

    /// Deletes all but the newest `keep` record files (names sort by time).
    static func pruneRecords(in folder: URL, keep: Int) {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: folder.path) else { return }
        let records = names.filter { $0.hasPrefix("benchmark-") && $0.hasSuffix(".txt") }.sorted(by: >)
        for n in records.dropFirst(keep) { try? fm.removeItem(at: folder.appendingPathComponent(n)) }
    }

    /// One row of the 1-second sensor timeline.
    struct TimelineRow: Sendable {
        var t: Double
        var step: String
        var cpuC: Double?, cpuMHz: Double?, eMHz: Double?, cpuLoad: Double?, cpuW: Double?
        var gpuC: Double?, gpuMHz: Double?, gpuLoad: Double?, gpuW: Double?
    }

    /// Plain-text record (invariant numbers): description, marks, raw values with reference and step, details, timeline CSV.
    static func recordText(run: BenchRun, model: String, details: [String], stepTimes: [(String, Double)], timeline: [TimelineRow]) -> String {
        func n(_ v: Double?, _ d: Int = 2) -> String {
            guard let v else { return "" }
            return String(format: "%.\(d)f", locale: Locale(identifier: "en_US_POSIX"), v)
        }
        var lines: [String] = []
        lines.append("Mac Checkup benchmark record")
        lines.append("Date: " + ISO8601DateFormatter().string(from: run.date))
        lines.append("Mac: \(model) · \(run.machine)")
        lines.append("General mark: \(n(run.general, 1)) (\(Scoring.performanceClass(run.general).rawValue))")
        lines.append("Duration: \(n(run.duration, 1)) s · cancelled: \(run.cancelled)")
        lines.append("Calculation errors: \(run.raw.cpuCalcErrors ?? 0)")
        lines.append("Notes: " + (run.notes.isEmpty ? "none" : run.notes.joined(separator: ", ")))
        lines.append("Scale: mark = 6 + ln(value / reference) / ln(step), clamped 1..10")
        lines.append("")
        lines.append("test;field;value;unit;mark;reference;step")
        for t in BenchTest.runOrder {
            for (field, scale) in Scoring.fields(t) {
                let v = Scoring.scoredValue(field, raw: run.raw)
                let m = Scoring.mark(v, scale)
                let unit = field == "disk4KReadIOPS" ? "MB/s" : (Scoring.unit(field) == L.s("bench.unit.points", "points") ? "points" : Scoring.unit(field))
                lines.append("\(t.rawValue);\(field);\(n(v));\(unit);\(n(m, 1));\(n(scale.reference));\(n(scale.step))")
            }
            if let m = run.marks[t] { lines.append("\(t.rawValue);component;;;\(n(m, 1));;") }
            if let e = run.testErrors[t] { lines.append("\(t.rawValue);error;\(e);;;;") }
        }
        lines.append("")
        lines.append("Details:")
        if let s = run.raw.cpuSustainedRatio { lines.append("Processor kept \(n(s * 100, 0)) % of its speed under load") }
        if let w = run.raw.memWriteGBps { lines.append("Memory write \(n(w, 1)) GB/s") }
        if let c = run.raw.memCopyGBps { lines.append("Memory copy \(n(c, 1)) GB/s") }
        if let w = run.raw.disk4KWriteIOPS { lines.append("Storage 4K random write \(n(w, 0)) IOPS") }
        if let h = run.raw.diskWriteHoldRatio { lines.append("Storage write last/first quarter \(n(h, 2))") }
        for s in run.suspects { lines.append("Suspect value (not counted): \(s.test.rawValue) / \(s.field) = \(n(s.value))") }
        lines.append(contentsOf: details)
        lines.append("")
        lines.append("Step times:")
        for (name, sec) in stepTimes { lines.append("\(name): \(n(sec, 1)) s") }
        lines.append("")
        lines.append("t_s,step,cpu_c,cpu_mhz,ecpu_mhz,cpu_load,cpu_w,gpu_c,gpu_mhz,gpu_load,gpu_w")
        for r in timeline {
            lines.append([n(r.t, 0), r.step, n(r.cpuC, 1), n(r.cpuMHz, 0), n(r.eMHz, 0), n(r.cpuLoad, 1), n(r.cpuW, 2),
                          n(r.gpuC, 1), n(r.gpuMHz, 0), n(r.gpuLoad, 1), n(r.gpuW, 2)].joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
