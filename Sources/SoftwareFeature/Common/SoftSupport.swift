import Foundation
import Darwin
import AppKit
import Security
import CheckupCore

// MARK: - Files owned by this module

/// Every file the software module writes lives under the shared data folder.
enum SoftFiles {
    static var appNotes: URL { AppPaths.file("app-notes.json") }
    static var bootHistory: URL { AppPaths.file("boot-history.json") }
    static var pausedProcesses: URL { AppPaths.file("paused-processes.json") }
    static var knownProcesses: URL { AppPaths.file("known-processes.json") }
    static var loginOriginals: URL { AppPaths.file("startup-original-states.json") }
    static var removedStartup: URL { AppPaths.file("removed-startup-items.json") }
    static var appSizes: URL { AppPaths.cache.appendingPathComponent("app-sizes.json") }
    /// Backups of removed launchd plists (`Backups/launchd/<timestamp>/`).
    static func launchdBackupFolder(date: Date = Date()) -> URL {
        let dir = AppPaths.backups.appendingPathComponent("launchd", isDirectory: true)
            .appendingPathComponent(AppPaths.fileStamp(date, seconds: true), isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}

// MARK: - Command running (injectable for tests)

/// The few command entry points this module uses. Tests pass a fake runner so journal shapes and the
/// exact commands can be checked without touching the system.
protocol SoftCommandRunning: Sendable {
    func run(_ executable: String, _ arguments: [String], timeout: TimeInterval) async -> CommandResult
    func runAdmin(script: String, prompt: String?) async -> CommandResult
}

struct SystemCommandRunner: SoftCommandRunning {
    func run(_ executable: String, _ arguments: [String], timeout: TimeInterval) async -> CommandResult {
        await CommandRunner.run(executable, arguments, timeout: timeout)
    }
    func runAdmin(script: String, prompt: String?) async -> CommandResult {
        await CommandRunner.runAdmin(script: script, prompt: prompt)
    }
}

// MARK: - NDJSON

enum NDJSON {
    /// Parses newline-delimited JSON objects; lines that are not objects are skipped.
    static func objects(_ text: String) -> [[String: Any]] {
        var out: [[String: Any]] = []
        text.enumerateLines { line, _ in
            let t = line.trimmingCharacters(in: .whitespaces)
            guard t.hasPrefix("{"), let d = t.data(using: .utf8),
                  let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return }
            out.append(o)
        }
        return out
    }

    /// `log show` timestamps: "2026-12-06 01:31:25.524156+0100".
    static func logDate(_ s: String) -> Date? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSSSSSZ"
        if let d = f.date(from: s) { return d }
        f.dateFormat = "yyyy-MM-dd HH:mm:ssZ"
        return f.date(from: s)
    }
}

// MARK: - Relative time

enum SoftText {
    /// "3 days ago", "2 h ago", "just now".
    static func ago(_ date: Date, now: Date = Date()) -> String {
        let s = max(0, now.timeIntervalSince(date))
        if s < 90 { return L.s("soft.time.justNow", "just now") }
        if s < 3600 { return L.s("soft.time.minAgo", "{0} min ago", Int(s / 60)) }
        if s < 86400 { return L.s("soft.time.hAgo", "{0} h ago", Int(s / 3600)) }
        return L.s("soft.time.daysAgo", "{0} days ago", Int(s / 86400))
    }

    /// Removes the home folder path from text that might be sent to a web search or a report.
    static func scrubHome(_ s: String) -> String {
        s.replacingOccurrences(of: NSHomeDirectory(), with: "~")
    }
}

// MARK: - Code signing

enum SignatureKind: String, Codable, Equatable, Sendable {
    case apple          // Apple platform / Software Signing
    case appStore       // Apple Mac OS Application Signing
    case developerID    // Developer ID Application
    case adHoc
    case unsigned
    case invalid        // signature present but broken
    case unknown
}

struct SigningInfo: Codable, Equatable, Sendable {
    var kind: SignatureKind
    var teamID: String?
    /// Human name from the leaf certificate ("Developer ID Application: Name (TEAM)" -> "Name").
    var developer: String?
    var identifier: String?
}

enum CodeSigning {
    private static let cacheLock = NSLock()
    nonisolated(unsafe) private static var cache: [String: SigningInfo] = [:]

    /// Reads who signed a file or bundle (no hash validation: fast). Cached per path.
    static func info(path: String) -> SigningInfo {
        cacheLock.lock()
        if let c = cache[path] { cacheLock.unlock(); return c }
        cacheLock.unlock()
        let result = readInfo(path: path)
        cacheLock.lock(); cache[path] = result; cacheLock.unlock()
        return result
    }

    /// Cached kind only (never reads the file): for code that must not block.
    static func cachedKind(path: String) -> SignatureKind? {
        cacheLock.lock(); defer { cacheLock.unlock() }
        return cache[path]?.kind
    }

    private static func readInfo(path: String) -> SigningInfo {
        var code: SecStaticCode?
        guard FileManager.default.fileExists(atPath: path),
              SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, [], &code) == errSecSuccess,
              let code else { return SigningInfo(kind: .unknown) }
        var dict: CFDictionary?
        let flags = SecCSFlags(rawValue: kSecCSSigningInformation)
        guard SecCodeCopySigningInformation(code, flags, &dict) == errSecSuccess,
              let info = dict as? [String: Any] else { return SigningInfo(kind: .unknown) }
        let identifier = info[kSecCodeInfoIdentifier as String] as? String
        let team = info[kSecCodeInfoTeamIdentifier as String] as? String
        let certs = info[kSecCodeInfoCertificates as String] as? [SecCertificate] ?? []
        let flagsValue = (info[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value ?? 0
        if identifier == nil && certs.isEmpty && team == nil {
            return SigningInfo(kind: .unsigned)
        }
        if flagsValue & 0x2 != 0 || certs.isEmpty {   // kSecCodeSignatureAdhoc
            return SigningInfo(kind: .adHoc, identifier: identifier)
        }
        let leaf = certs.first.flatMap { SecCertificateCopySubjectSummary($0) as String? } ?? ""
        let platform = (info[kSecCodeInfoPlatformIdentifier as String] as? NSNumber)?.intValue ?? 0
        return SigningInfo(kind: classify(leafSubject: leaf, platform: platform), teamID: team,
                           developer: developerName(leafSubject: leaf), identifier: identifier)
    }

    /// Pure: kind from the leaf certificate's subject summary.
    static func classify(leafSubject: String, platform: Int) -> SignatureKind {
        if platform != 0 || leafSubject == "Software Signing" { return .apple }
        if leafSubject.hasPrefix("Apple Mac OS Application Signing") || leafSubject.hasPrefix("Apple iPhone OS Application Signing") { return .appStore }
        if leafSubject.hasPrefix("Developer ID Application") { return .developerID }
        if leafSubject.isEmpty { return .unknown }
        return .developerID
    }

    /// Pure: "Developer ID Application: Example Ltd (ABCDE12345)" -> "Example Ltd".
    static func developerName(leafSubject: String) -> String? {
        if leafSubject == "Software Signing" { return "Apple" }
        if leafSubject.hasPrefix("Apple Mac OS Application Signing") { return nil }
        guard let colon = leafSubject.range(of: ": ") else { return leafSubject.isEmpty ? nil : leafSubject }
        var name = String(leafSubject[colon.upperBound...])
        if let paren = name.range(of: " (", options: .backwards), name.hasSuffix(")") {
            name = String(name[..<paren.lowerBound])
        }
        return name.isEmpty ? nil : name
    }

    /// Full validation of every architecture (slow: hashes the bundle). Run in the background.
    static func validate(path: String) -> SignatureKind {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, [], &code) == errSecSuccess, let code else { return .unknown }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate)
        let status = SecStaticCodeCheckValidity(code, flags, nil)
        if status == errSecSuccess { return info(path: path).kind }
        if status == errSecCSUnsigned { return .unsigned }
        return .invalid
    }

    /// Gatekeeper assessment through spctl ("Notarized Developer ID", "Mac App Store", "Apple System").
    static func gatekeeperSource(path: String) async -> String? {
        let r = await CommandRunner.run("/usr/sbin/spctl", ["-a", "-vv", "-t", "exec", path], timeout: 20)
        return parseSpctlSource(r.stdout + "\n" + r.stderr)
    }

    /// Pure: value of the `source=` line of `spctl -a -vv`.
    static func parseSpctlSource(_ text: String) -> String? {
        for line in text.split(separator: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("source=") { return String(t.dropFirst("source=".count)) }
        }
        return nil
    }
}

// MARK: - libproc helpers

enum ProcInfo {
    static func path(_ pid: Int32) -> String? {
        var buf = [CChar](repeating: 0, count: 4096)
        let n = proc_pidpath(pid, &buf, UInt32(buf.count))
        return n > 0 ? String(cString: buf) : nil
    }

    static func bsdInfo(_ pid: Int32) -> proc_bsdinfo? {
        var bsd = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
        return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, size) == size ? bsd : nil
    }

    /// Process identity: start time with microseconds. A reused PID gets a different value.
    static func startTime(_ pid: Int32) -> Double? {
        guard let b = bsdInfo(pid), b.pbi_start_tvsec > 0 else { return nil }
        return Double(b.pbi_start_tvsec) + Double(b.pbi_start_tvusec) / 1_000_000
    }

    static func exists(_ pid: Int32) -> Bool { bsdInfo(pid) != nil }

    private static let timebase: Double = {
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        return Double(tb.numer) / Double(max(tb.denom, 1))
    }()

    /// Total CPU seconds (same-user processes only; nil on EPERM).
    static func cpuSeconds(_ pid: Int32) -> Double? {
        var ru = rusage_info_v4()
        let ok = withUnsafeMutablePointer(to: &ru) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        guard ok == 0 else { return nil }
        return Double(ru.ri_user_time &+ ru.ri_system_time) * timebase / 1e9
    }

    struct ThreadRow: Identifiable, Equatable {
        var id: UInt64
        var name: String
        var state: Int32
        var cpuSeconds: Double
        var priority: Int32
        var cpuUsagePercent: Double
    }

    /// Threads of a same-user process (empty when the kernel refuses).
    static func threads(_ pid: Int32) -> [ThreadRow] {
        var ids = [UInt64](repeating: 0, count: 2048)
        let bytes = proc_pidinfo(pid, PROC_PIDLISTTHREADS, 0, &ids, Int32(ids.count * MemoryLayout<UInt64>.stride))
        guard bytes > 0 else { return [] }
        let count = Int(bytes) / MemoryLayout<UInt64>.stride
        var out: [ThreadRow] = []
        for tid in ids.prefix(count) {
            var ti = proc_threadinfo()
            let size = Int32(MemoryLayout<proc_threadinfo>.stride)
            guard proc_pidinfo(pid, PROC_PIDTHREADINFO, tid, &ti, size) == size else { continue }
            let name = withUnsafePointer(to: &ti.pth_name) { $0.withMemoryRebound(to: CChar.self, capacity: 64) { String(cString: $0) } }
            out.append(ThreadRow(id: tid, name: name, state: ti.pth_run_state,
                                 cpuSeconds: Double(ti.pth_user_time + ti.pth_system_time) / 1e9,
                                 priority: ti.pth_curpri,
                                 cpuUsagePercent: Double(ti.pth_cpu_usage) / 10))
        }
        return out
    }

    /// Plain name of a thread run state (TH_STATE_* from mach/thread_info.h).
    static func threadStateName(_ s: Int32) -> String {
        switch s {
        case 1: return L.s("soft.thread.running", "Running")
        case 2: return L.s("soft.thread.stopped", "Stopped")
        case 3: return L.s("soft.thread.waiting", "Waiting")
        case 4: return L.s("soft.thread.uninterruptible", "Waiting (uninterruptible)")
        case 5: return L.s("soft.thread.halted", "Halted")
        default: return "\(s)"
        }
    }

    /// Launch arguments through sysctl KERN_PROCARGS2 (same-user processes).
    static func arguments(_ pid: Int32) -> [String]? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buf = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0 else { return nil }
        return parseProcArgs(Data(buf.prefix(size)))
    }

    /// Pure: KERN_PROCARGS2 layout = argc (Int32) + exec path + NUL padding + argv[argc] + env…
    static func parseProcArgs(_ data: Data) -> [String]? {
        guard data.count > 4 else { return nil }
        let argc = data.prefix(4).withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }
        var i = 4
        let bytes = [UInt8](data)
        while i < bytes.count && bytes[i] != 0 { i += 1 }        // exec path
        while i < bytes.count && bytes[i] == 0 { i += 1 }        // padding
        var args: [String] = []
        var start = i
        while i < bytes.count && args.count < Int(argc) {
            if bytes[i] == 0 {
                args.append(String(decoding: bytes[start..<i], as: UTF8.self))
                start = i + 1
            }
            i += 1
        }
        return args
    }
}
