import Foundation
import CheckupCore

/// Last 20 benchmark runs per disk (disk-benchmark-history.json). Only finished runs are stored; only runs of the
/// same mode are compared (SMD Win Services/DiskBenchHistory.cs).
public enum BenchmarkHistory {
    public static let perDisk = 20
    public static var url: URL { AppPaths.benchmark.appendingPathComponent("disk-benchmark-history.json") }

    public static func load() -> [String: [BenchResult]] {
        AppPaths.readJSON([String: [BenchResult]].self, from: url) ?? [:]
    }

    public static func runs(diskKey: String) -> [BenchResult] { load()[diskKey] ?? [] }

    public static func add(_ r: BenchResult) {
        var all = load()
        all[r.diskKey] = inserting(r, into: all[r.diskKey] ?? [])
        do { try AppPaths.writeJSON(all, to: url) } catch { AppLog.swallowed(error) }
    }

    /// Pure: newest last, capped.
    public static func inserting(_ r: BenchResult, into list: [BenchResult]) -> [BenchResult] {
        Array((list + [r]).sorted { $0.date < $1.date }.suffix(perDisk))
    }

    /// Pure: the run before `r` of the same mode on the same disk.
    public static func previous(of r: BenchResult, in list: [BenchResult]) -> BenchResult? {
        list.filter { $0.mode == r.mode && $0.date < r.date && $0.id != r.id }.max { $0.date < $1.date }
    }

    /// Pure: change in percent (nil when either is missing or zero).
    public static func change(_ now: Double?, _ before: Double?) -> Double? {
        guard let now, let before, before > 0 else { return nil }
        return (now - before) / before * 100
    }
}
