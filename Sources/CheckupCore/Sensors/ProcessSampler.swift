import Foundation
import Darwin
import AppKit

public struct ProcessSample: Identifiable, Sendable {
    public var pid: Int32
    public var parentPID: Int32
    public var uid: UInt32
    public var name: String
    public var path: String
    /// Percent of ONE core (can exceed 100), like Activity Monitor. nil when not readable (other users' processes).
    public var cpuPercent: Double?
    public var footprintBytes: UInt64?
    public var diskReadBytes: UInt64?
    public var diskWriteBytes: UInt64?
    /// Cumulative billed energy in nJ (RUSAGE_INFO_V4 ri_billed_energy).
    public var energyNJ: UInt64?
    public var startTime: Date?
    public var id: Int32 { pid }
}

/// One row after grouping helpers under their app.
public struct ProcessGroup: Identifiable, Sendable {
    public var name: String
    public var bundlePath: String?
    public var pids: [Int32]
    public var cpuPercent: Double
    public var footprintBytes: UInt64
    public var id: String { bundlePath ?? name }
}

/// libproc-based process list. Same-user processes give full detail; for others rusage fails (EPERM)
/// and the optional fields stay nil. Keep one instance per consumer so CPU deltas stay consistent.
public final class ProcessSampler {
    private var previous: [Int32: (cpuNS: UInt64, time: TimeInterval)] = [:]
    private static let timebase: (numer: UInt64, denom: UInt64) = {
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        return (UInt64(tb.numer), UInt64(max(tb.denom, 1)))
    }()

    public init() {}

    public func sample() -> [ProcessSample] {
        let capacity = Int(proc_listallpids(nil, 0))
        guard capacity > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: capacity + 32)
        let got = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.stride)))
        guard got > 0 else { return [] }
        let now = ProcessInfo.processInfo.systemUptime
        var next: [Int32: (cpuNS: UInt64, time: TimeInterval)] = [:]
        var out: [ProcessSample] = []
        out.reserveCapacity(got)
        var pathBuf = [CChar](repeating: 0, count: 4096)
        for pid in pids.prefix(got) where pid > 0 {
            var bsd = proc_bsdinfo()
            let bsdSize = Int32(MemoryLayout<proc_bsdinfo>.stride)
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, bsdSize) == bsdSize else { continue }
            let pathLen = proc_pidpath(pid, &pathBuf, UInt32(pathBuf.count))
            let path = pathLen > 0 ? String(cString: pathBuf) : ""
            var name = path.isEmpty ? "" : (path as NSString).lastPathComponent
            if name.isEmpty {
                name = withUnsafePointer(to: &bsd.pbi_name) { $0.withMemoryRebound(to: CChar.self, capacity: 64) { String(cString: $0) } }
            }
            var s = ProcessSample(pid: pid, parentPID: Int32(bsd.pbi_ppid), uid: bsd.pbi_uid, name: name, path: path)
            if bsd.pbi_start_tvsec > 0 { s.startTime = Date(timeIntervalSince1970: TimeInterval(bsd.pbi_start_tvsec)) }
            var ru = rusage_info_v4()
            let ok = withUnsafeMutablePointer(to: &ru) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
            }
            if ok == 0 {
                let ticks = ru.ri_user_time &+ ru.ri_system_time
                let ns = ticks * ProcessSampler.timebase.numer / ProcessSampler.timebase.denom
                next[pid] = (ns, now)
                if let prev = previous[pid], now > prev.time, ns >= prev.cpuNS {
                    s.cpuPercent = Double(ns - prev.cpuNS) / 1e9 / (now - prev.time) * 100
                }
                s.footprintBytes = ru.ri_phys_footprint
                s.diskReadBytes = ru.ri_diskio_bytesread
                s.diskWriteBytes = ru.ri_diskio_byteswritten
                s.energyNJ = ru.ri_billed_energy
            }
            out.append(s)
        }
        previous = next
        return out
    }

    /// ".app" bundle path that contains an executable path, if any (outermost bundle, so helpers fold into their app).
    public static func appBundlePath(for executablePath: String) -> String? {
        guard let range = executablePath.range(of: ".app/") else { return nil }
        return String(executablePath[..<range.lowerBound]) + ".app"
    }

    /// Groups processes by owning app bundle (or by name) and sums CPU and memory. Pure, unit-tested.
    public static func group(_ samples: [ProcessSample]) -> [ProcessGroup] {
        var groups: [String: ProcessGroup] = [:]
        for s in samples {
            let bundle = appBundlePath(for: s.path)
            let key = bundle ?? s.name
            let display = bundle.map { (($0 as NSString).lastPathComponent as NSString).deletingPathExtension } ?? s.name
            var g = groups[key] ?? ProcessGroup(name: display, bundlePath: bundle, pids: [], cpuPercent: 0, footprintBytes: 0)
            g.pids.append(s.pid)
            g.cpuPercent += s.cpuPercent ?? 0
            g.footprintBytes += s.footprintBytes ?? 0
            groups[key] = g
        }
        return Array(groups.values)
    }

    public static func top(_ groups: [ProcessGroup], by keyPath: KeyPath<ProcessGroup, Double>, count: Int) -> [ProcessGroup] {
        Array(groups.sorted { $0[keyPath: keyPath] > $1[keyPath: keyPath] }.prefix(count))
    }
}
