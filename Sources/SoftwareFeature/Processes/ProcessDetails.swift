import Foundation
import Darwin
import CheckupCore

/// One open file, socket or mapped library of a process (from `lsof -F`).
struct OpenFileRow: Identifiable, Equatable, Sendable {
    var fd: String
    var type: String
    var name: String
    var id: String { fd + "|" + type + "|" + name }
    var isLibrary: Bool { fd == "txt" }
    var isSocket: Bool { type == "IPv4" || type == "IPv6" || type == "unix" || type == "sock" }
}

enum LsofParser {
    /// Pure: `lsof -nP -p <pid> -F ftn` output.
    static func parse(_ text: String) -> [OpenFileRow] {
        var out: [OpenFileRow] = []
        var cur: OpenFileRow?
        for raw in text.split(separator: "\n") {
            guard let tag = raw.first else { continue }
            let value = String(raw.dropFirst())
            switch tag {
            case "f":
                if let c = cur, !c.name.isEmpty { out.append(c) }
                cur = OpenFileRow(fd: value, type: "", name: "")
            case "t": cur?.type = value
            case "n": cur?.name = value
            default: break
            }
        }
        if let c = cur, !c.name.isEmpty { out.append(c) }
        return out
    }
}

enum NettopParser {
    /// Pure: `nettop -P -L 1 -x -J bytes_in,bytes_out` → pid → (bytes in, bytes out). Rows are "name.pid,in,out,".
    static func parse(_ text: String) -> [Int32: (input: UInt64, output: UInt64)] {
        var out: [Int32: (input: UInt64, output: UInt64)] = [:]
        for line in text.split(separator: "\n") {
            let cols = line.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
            guard cols.count >= 3, let dot = cols[0].lastIndex(of: "."),
                  let pid = Int32(cols[0][cols[0].index(after: dot)...]),
                  let i = UInt64(cols[1]), let o = UInt64(cols[2]) else { continue }
            let prev = out[pid] ?? (0, 0)
            out[pid] = (prev.input + i, prev.output + o)
        }
        return out
    }
}

enum CodesignParser {
    /// Pure: `codesign -dv` (stderr) → key/value pairs (Identifier, Format, TeamIdentifier, Authority…).
    static func parse(_ text: String) -> [(key: String, value: String)] {
        var out: [(key: String, value: String)] = []
        for line in text.split(separator: "\n").map(String.init) {
            guard let eq = line.firstIndex(of: "=") else { continue }
            out.append((key: String(line[..<eq]), value: String(line[line.index(after: eq)...])))
        }
        return out
    }
}

/// One measurement of one process.
struct PidPoint: Sendable {
    var cpu: Double?
    var footprint: UInt64?
    var readBps: Double?
    var writeBps: Double?
    var netInBps: Double?
    var netOutBps: Double?
}

/// Samples one process by PID and checks its identity (start time) every time, so a reused PID is never confused.
final class PidSampler: @unchecked Sendable {
    let pid: Int32
    let start: Double?
    private var last: (cpuNS: UInt64, read: UInt64, write: UInt64, time: TimeInterval)?
    private var lastNet: (input: UInt64, output: UInt64, time: TimeInterval)?
    private static let timebase: Double = {
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        return Double(tb.numer) / Double(max(tb.denom, 1))
    }()

    init(pid: Int32) {
        self.pid = pid
        self.start = ProcInfo.startTime(pid)
    }

    var isAlive: Bool {
        guard let s = start, let now = ProcInfo.startTime(pid) else { return false }
        return PausedProcesses.sameProcess(recorded: s, current: now)
    }

    /// nil = the process ended (or the PID now belongs to another process).
    func sample(withNetwork: Bool) -> PidPoint? {
        guard isAlive else { return nil }
        let now = ProcessInfo.processInfo.systemUptime
        var p = PidPoint()
        var ru = rusage_info_v4()
        let ok = withUnsafeMutablePointer(to: &ru) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        if ok == 0 {
            let ns = UInt64(Double(ru.ri_user_time &+ ru.ri_system_time) * Self.timebase)
            p.footprint = ru.ri_phys_footprint
            if let l = last, now > l.time {
                let dt = now - l.time
                if ns >= l.cpuNS { p.cpu = Double(ns - l.cpuNS) / 1e9 / dt * 100 }
                if ru.ri_diskio_bytesread >= l.read { p.readBps = Double(ru.ri_diskio_bytesread - l.read) / dt }
                if ru.ri_diskio_byteswritten >= l.write { p.writeBps = Double(ru.ri_diskio_byteswritten - l.write) / dt }
            }
            last = (ns, ru.ri_diskio_bytesread, ru.ri_diskio_byteswritten, now)
        } else {
            let r = CommandRunner.runSync("/bin/ps", ["-o", "pid=,pcpu=,rss=", "-p", String(pid)], timeout: 5)
            if let v = PsParser.pcpuRss(r.stdout)[pid] { p.cpu = v.pcpu; p.footprint = v.rss }
        }
        if withNetwork {
            let r = CommandRunner.runSync("/usr/bin/nettop", ["-p", String(pid), "-L", "1", "-x", "-J", "bytes_in,bytes_out"], timeout: 5)
            if let v = NettopParser.parse(r.stdout)[pid] {
                if let l = lastNet, now > l.time, v.input >= l.input, v.output >= l.output {
                    p.netInBps = Double(v.input - l.input) / (now - l.time)
                    p.netOutBps = Double(v.output - l.output) / (now - l.time)
                }
                lastNet = (v.input, v.output, now)
            } else if lastNet == nil || r.ok {
                p.netInBps = 0; p.netOutBps = 0
            }
        }
        return p
    }
}

enum ProcessDetails {
    static func openFiles(pid: Int32) async -> [OpenFileRow]? {
        let r = await CommandRunner.run("/usr/sbin/lsof", ["-nP", "-p", String(pid), "-F", "ftn"], timeout: 20)
        let rows = LsofParser.parse(r.stdout)
        return rows.isEmpty && !r.ok ? nil : rows
    }

    static func codesign(path: String) async -> [(key: String, value: String)] {
        let r = await CommandRunner.run("/usr/bin/codesign", ["-dv", "--verbose=2", path], timeout: 20)
        return CodesignParser.parse(r.stderr + "\n" + r.stdout)
    }

    /// Saves a 3-second call-stack sample next to the reports (same-user, non-protected processes only).
    static func sample(pid: Int32, name: String) async -> URL? {
        let url = AppPaths.reportsEffective.appendingPathComponent("MacCheckup_sample_\(name.replacingOccurrences(of: "/", with: "_"))_\(AppPaths.fileStamp()).txt")
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let r = await CommandRunner.run("/usr/bin/sample", [String(pid), "3", "-file", url.path], timeout: 30)
        return r.ok && FileManager.default.fileExists(atPath: url.path) ? url : nil
    }
}
