import Foundation
import CheckupCore

/// Pure configuration checks of the RAM page and the health checks.
enum MemoryChecks {
    static let gib = 1_073_741_824.0

    /// "Memory pressure now".
    static func pressure(_ p: MemoryPressure) -> (severity: Severity, key: String) {
        switch p {
        case .normal: return (.ok, "bench.mem.check.pressure.ok")
        case .warning: return (.warning, "bench.mem.check.pressure.warning")
        case .critical: return (.critical, "bench.mem.check.pressure.critical")
        }
    }

    /// "Swap use": some swap is normal on macOS; a lot of it (relative to memory), or swap growing while you work,
    /// means apps need more memory than the Mac has.
    static func swap(usedBytes: UInt64, totalMemory: UInt64, growthBytesPerMinute: Double? = nil) -> (severity: Severity, key: String) {
        let ratio = totalMemory > 0 ? Double(usedBytes) / Double(totalMemory) : 0
        if let g = growthBytesPerMinute, g > 256 * 1024 * 1024 { return (.warning, "bench.mem.check.swap.growing") }
        if ratio >= 0.5 { return (.warning, "bench.mem.check.swap.high") }
        if ratio >= 0.15 { return (.info, "bench.mem.check.swap.some") }
        return (.ok, "bench.mem.check.swap.ok")
    }

    struct EnoughSample: Equatable, Sendable {
        var swapInsPerSecond: Double
        var pageInsPerSecond: Double
        var pressure: MemoryPressure
        var swapUsedBytes: UInt64
    }

    /// The 10 s "is the memory enough now?" measurement (SMD Win: hard faults + commit vs limit).
    /// Warns only when needed: sustained swap-ins, pressure above normal, or swap growing during the window.
    static func enough(_ samples: [EnoughSample]) -> (severity: Severity, key: String)? {
        guard samples.count >= 3 else { return nil }
        let avgSwapIns = samples.map(\.swapInsPerSecond).reduce(0, +) / Double(samples.count)
        let worst = samples.map(\.pressure.rawValue).max() ?? 1
        let growth = Int64(samples.last!.swapUsedBytes) - Int64(samples.first!.swapUsedBytes)
        if worst >= MemoryPressure.critical.rawValue { return (.critical, "bench.mem.enough.critical") }
        if worst >= MemoryPressure.warning.rawValue || avgSwapIns > 100 || growth > 64 * 1024 * 1024 {
            return (.warning, "bench.mem.enough.short")
        }
        return (.ok, "bench.mem.enough.ok")
    }

    /// Under 8 GB / 8 GB advice (unified memory cannot be added).
    static func smallMemory(_ totalBytes: UInt64) -> Bool {
        totalBytes > 0 && Double(totalBytes) / gib < 8.5
    }

    /// Gauge colour driver: memory pressure first, then the used share (accent < 75 %, orange 75–90 %, red > 90 %).
    static func gaugeSeverity(usedPercent: Double, pressure: MemoryPressure) -> Severity {
        if pressure == .critical { return .critical }
        if pressure == .warning { return .warning }
        return usedPercent > 90 ? .info : .ok
    }

    // MARK: Crash evidence

    /// Phrases in panic / crash reports that point at memory corruption.
    static let corruptionMarkers = ["memory corruption", "Memory corruption", "zone_require failed", "element modified after free",
                                    "uncorrectable memory", "ECC error", "bit flip"]

    static func mentionsMemoryCorruption(_ text: String) -> Bool {
        let lower = text.lowercased()
        return corruptionMarkers.contains { lower.contains($0.lowercased()) }
    }

    struct CrashEvidence: Equatable, Sendable {
        var file: String
        var date: Date
    }

    /// Scans /Library/Logs/DiagnosticReports and ~/Library/Logs/DiagnosticReports (*.panic, *.ips) of the last `days`
    /// days for memory-corruption phrases. Reads the first 128 KB of each file. Off the main thread.
    static func scanCrashEvidence(days: Int = 30, folders: [URL]? = nil) -> [CrashEvidence] {
        let fm = FileManager.default
        let dirs = folders ?? [URL(fileURLWithPath: "/Library/Logs/DiagnosticReports"),
                               fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/DiagnosticReports")]
        let cutoff = Date().addingTimeInterval(-Double(days) * 86400)
        var out: [CrashEvidence] = []
        for dir in dirs {
            guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles]) else { continue }
            for u in items where ["panic", "ips"].contains(u.pathExtension) {
                let date = (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                guard date >= cutoff else { continue }
                let name = u.lastPathComponent
                // only kernel panics and reports that mention memory in the name, plus every *.panic
                guard u.pathExtension == "panic" || name.lowercased().contains("panic") || name.lowercased().contains("kernel") else { continue }
                guard let h = try? FileHandle(forReadingFrom: u) else { continue }
                let data = (try? h.read(upToCount: 128 * 1024)) ?? Data()
                try? h.close()
                if mentionsMemoryCorruption(String(decoding: data, as: UTF8.self)) { out.append(CrashEvidence(file: name, date: date)) }
            }
        }
        return out.sorted { $0.date > $1.date }
    }

    static func checkText(_ key: String) -> String {
        switch key {
        case "bench.mem.check.pressure.ok": return L.s("bench.mem.check.pressure.ok", "Memory pressure is normal: apps have the memory they need.")
        case "bench.mem.check.pressure.warning": return L.s("bench.mem.check.pressure.warning", "Memory pressure is raised: macOS is compressing and swapping to keep apps running. Close apps you do not need.")
        case "bench.mem.check.pressure.critical": return L.s("bench.mem.check.pressure.critical", "Memory pressure is critical: the Mac is short of memory and slows down. Close apps now.")
        case "bench.mem.check.swap.ok": return L.s("bench.mem.check.swap.ok", "Little or no swap in use.")
        case "bench.mem.check.swap.some": return L.s("bench.mem.check.swap.some", "Some swap is in use. This is normal on macOS after long use.")
        case "bench.mem.check.swap.high": return L.s("bench.mem.check.swap.high", "A lot of swap is in use: apps have needed more memory than this Mac has. Restarting frees it; closing heavy apps helps.")
        case "bench.mem.check.swap.growing": return L.s("bench.mem.check.swap.growing", "Swap is growing while you work: apps need more memory than this Mac has.")
        case "bench.mem.enough.ok": return L.s("bench.mem.enough.ok", "The memory is enough for what runs now.")
        case "bench.mem.enough.short": return L.s("bench.mem.enough.short", "Apps need more memory than this Mac has: macOS swaps to the SSD and slows down. Close apps you do not need.")
        case "bench.mem.enough.critical": return L.s("bench.mem.enough.critical", "Memory is critically short right now. Close apps to avoid freezes.")
        default: return key
        }
    }
}
