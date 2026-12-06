import Foundation
import AppKit
import Darwin
import CheckupCore

/// One start of the Mac.
struct BootRecord: Codable, Identifiable, Equatable, Sendable {
    var bootTime: Date
    /// Seconds from kernel start until the login window process started.
    var loginWindowSeconds: Double?
    /// Seconds from your login until the Dock/Finder were up (desktop ready).
    var desktopSeconds: Double?
    var loginItems: Int?
    /// "measured" (sampled by Mac Checkup in that session) or "log" (read from the unified log).
    var source: String = "measured"
    var id: Double { bootTime.timeIntervalSince1970.rounded() }

    var total: Double? {
        guard let a = loginWindowSeconds else { return nil }
        return a + (desktopSeconds ?? 0)
    }
}

enum BootHistory {
    static let limit = 60

    /// Pure: boots from `log show --style ndjson` with the kernel boot marker and loginwindow lines.
    /// Grouped by `bootUUID`: boot = first "Darwin Kernel Version" line, login window = first loginwindow line.
    static func parseBootEvents(_ text: String) -> [BootRecord] {
        var kernel: [String: Date] = [:]
        var loginwindow: [String: Date] = [:]
        for o in NDJSON.objects(text) {
            guard let boot = o["bootUUID"] as? String, let ts = o["timestamp"] as? String, let d = NDJSON.logDate(ts) else { continue }
            let msg = o["eventMessage"] as? String ?? ""
            let image = (o["processImagePath"] as? String) ?? ""
            if msg.hasPrefix("Darwin Kernel Version") {
                kernel[boot] = min(kernel[boot] ?? d, d)
            } else if image.hasSuffix("/loginwindow") {
                loginwindow[boot] = min(loginwindow[boot] ?? d, d)
            }
        }
        return kernel.compactMap { uuid, start in
            var r = BootRecord(bootTime: start, source: "log")
            if let lw = loginwindow[uuid], lw >= start, lw.timeIntervalSince(start) < 1800 {
                r.loginWindowSeconds = lw.timeIntervalSince(start)
            }
            return r.loginWindowSeconds == nil ? nil : r
        }.sorted { $0.bootTime < $1.bootTime }
    }

    /// Pure: the slowest boot (by total time).
    static func slowest(_ records: [BootRecord]) -> BootRecord? {
        records.filter { $0.total != nil }.max { ($0.total ?? 0) < ($1.total ?? 0) }
    }

    static func average(_ records: [BootRecord]) -> Double? {
        let t = records.compactMap(\.total)
        return t.isEmpty ? nil : t.reduce(0, +) / Double(t.count)
    }

    /// Two records closer than this describe the same boot: the kernel's "Darwin Kernel Version" log line and
    /// `kern.boottime` are a few seconds apart, while two real boots are always minutes apart.
    static let sameBootTolerance: TimeInterval = 120

    /// Pure: merges new records into the history (same boot = boot times within `sameBootTolerance`),
    /// keeps the newest `limit`.
    static func merge(_ existing: [BootRecord], _ new: [BootRecord]) -> [BootRecord] {
        var byID: [Double: BootRecord] = [:]
        for r in existing { byID[r.id] = r }
        for r in new {
            let match = byID.values.first { abs($0.bootTime.timeIntervalSince(r.bootTime)) < sameBootTolerance }
            if let old = match {
                byID[old.id] = nil
                // Prefer a measured record; fill gaps from the other one.
                var m = old.source == "measured" ? old : r
                let other = old.source == "measured" ? r : old
                m.loginWindowSeconds = m.loginWindowSeconds ?? other.loginWindowSeconds
                m.desktopSeconds = m.desktopSeconds ?? other.desktopSeconds
                m.loginItems = m.loginItems ?? other.loginItems
                byID[m.id] = m
            } else {
                byID[r.id] = r
            }
        }
        return Array(byID.values.sorted { $0.bootTime < $1.bootTime }.suffix(limit))
    }

    // MARK: Measuring the current boot

    static func kernelBootTime() -> Date? {
        var tv = timeval()
        var size = MemoryLayout<timeval>.stride
        var mib: [Int32] = [CTL_KERN, KERN_BOOTTIME]
        guard sysctl(&mib, 2, &tv, &size, nil, 0) == 0, tv.tv_sec > 0 else { return nil }
        return Date(timeIntervalSince1970: Double(tv.tv_sec) + Double(tv.tv_usec) / 1e6)
    }

    /// Console login time of the current user (utmpx USER_PROCESS on "console").
    static func consoleLoginTime() -> Date? {
        let user = NSUserName()
        var result: Date?
        setutxent()
        while let p = getutxent() {
            let e = p.pointee
            guard e.ut_type == Int16(USER_PROCESS) else { continue }
            let line = withUnsafePointer(to: e.ut_line) { $0.withMemoryRebound(to: CChar.self, capacity: 32) { String(cString: $0) } }
            let name = withUnsafePointer(to: e.ut_user) { $0.withMemoryRebound(to: CChar.self, capacity: 256) { String(cString: $0) } }
            if line == "console" && name == user {
                let d = Date(timeIntervalSince1970: Double(e.ut_tv.tv_sec) + Double(e.ut_tv.tv_usec) / 1e6)
                if result == nil || d < result! { result = d }
            }
        }
        endutxent()
        return result
    }

    /// Start time of the first process with this executable name.
    static func processStart(named name: String) -> Date? {
        let n = Int(proc_listallpids(nil, 0))
        guard n > 0 else { return nil }
        var pids = [pid_t](repeating: 0, count: n + 32)
        let got = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.stride)))
        var best: Date?
        for pid in pids.prefix(max(0, got)) where pid > 0 {
            guard let p = ProcInfo.path(pid), (p as NSString).lastPathComponent == name, let s = ProcInfo.startTime(pid) else { continue }
            let d = Date(timeIntervalSince1970: s)
            if best == nil || d < best! { best = d }
        }
        return best
    }

    /// Pure: builds the record of the current boot from measured timestamps.
    static func record(boot: Date, loginWindow: Date?, login: Date?, desktop: Date?, loginItems: Int?) -> BootRecord {
        var r = BootRecord(bootTime: boot, loginItems: loginItems)
        if let lw = loginWindow, lw >= boot, lw.timeIntervalSince(boot) < 1800 { r.loginWindowSeconds = lw.timeIntervalSince(boot) }
        if let l = login, let d = desktop, d >= l, d.timeIntervalSince(l) < 900 { r.desktopSeconds = d.timeIntervalSince(l) }
        return r
    }

    @MainActor
    static func measureCurrent(loginItems: Int?) -> BootRecord? {
        guard let boot = kernelBootTime() else { return nil }
        let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first?.launchDate
        let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first?.launchDate
        let desktop = [dock, finder].compactMap { $0 }.max()
        return record(boot: boot, loginWindow: processStart(named: "loginwindow"), login: consoleLoginTime(), desktop: desktop, loginItems: loginItems)
    }
}

/// boot-history.json: grows by one record per boot, sampled at app launch.
@MainActor
final class BootHistoryStore: ObservableObject {
    static let shared = BootHistoryStore()
    @Published private(set) var records: [BootRecord] = []
    @Published private(set) var readingLog = false
    @Published private(set) var logMessage: String?

    init() {
        records = AppPaths.readJSON([BootRecord].self, from: SoftFiles.bootHistory) ?? []
    }

    func sampleCurrentBoot(loginItems: Int?) {
        guard let r = BootHistory.measureCurrent(loginItems: loginItems) else { return }
        records = BootHistory.merge(records, [r])
        save()
    }

    /// Reads past boots from the unified log (admin users; slow, on demand).
    func readFromLog() async {
        guard CommandRunner.isAdminUser else { logMessage = L.s("soft.boot.logNoAdmin", "Reading the system log needs an administrator account."); return }
        readingLog = true
        defer { readingLog = false }
        // Pass 1: kernel boot markers over the whole retention window (few lines).
        let kernelPredicate = "process == \"kernel\" AND eventMessage BEGINSWITH \"Darwin Kernel Version\""
        let k = await CommandRunner.run("/usr/bin/log", ["show", "--style", "ndjson", "--predicate", kernelPredicate], timeout: 300)
        var text = k.stdout
        // Pass 2: the first loginwindow lines of each boot (10-minute window after the marker).
        let starts = NDJSON.objects(k.stdout).compactMap { ($0["timestamp"] as? String).flatMap(NDJSON.logDate) }.suffix(20)
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        for start in starts {
            let r = await CommandRunner.run("/usr/bin/log", ["show", "--style", "ndjson", "--start", f.string(from: start),
                                                             "--end", f.string(from: start.addingTimeInterval(600)),
                                                             "--predicate", "process == \"loginwindow\""], timeout: 60, maxOutputBytes: 512 * 1024)
            if let first = r.stdout.split(separator: "\n").first(where: { $0.hasPrefix("{") }) { text += "\n" + first }
        }
        let r = CommandResult(stdout: text)
        let found = BootHistory.parseBootEvents(r.stdout)
        records = BootHistory.merge(records, found)
        save()
        logMessage = L.s("soft.boot.logFound", "{0} earlier starts found in the system log.", found.count)
    }

    private func save() {
        do { try AppPaths.writeJSON(records, to: SoftFiles.bootHistory) } catch { AppLog.swallowed(error) }
    }
}
