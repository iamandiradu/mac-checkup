import Foundation
import AppKit
import Darwin
import CheckupCore

/// Processes paused from Mac Checkup (paused-processes.json). Identified by PID + start time, so a reused PID is
/// never touched. Every pause is resumed at quit, and at the next launch after an abnormal exit.
final class PausedProcesses: @unchecked Sendable {
    static let shared = PausedProcesses(url: SoftFiles.pausedProcesses)

    struct Entry: Codable, Equatable, Sendable {
        var pid: Int32
        var start: Double
        var name: String
        var count: Int
    }

    private let lock = NSLock()
    private let url: URL
    private(set) var entries: [Entry]

    init(url: URL) {
        self.url = url
        entries = AppPaths.readJSON([Entry].self, from: url) ?? []
    }

    func add(pid: Int32, start: Double, name: String) {
        lock.lock()
        if let i = entries.firstIndex(where: { $0.pid == pid && $0.start == start }) { entries[i].count += 1 }
        else { entries.append(Entry(pid: pid, start: start, name: name, count: 1)) }
        let list = entries
        lock.unlock()
        try? AppPaths.writeJSON(list, to: url)
    }

    /// Removes one pause; returns how many SIGCONTs are needed (each suspend needs its own resume).
    func remove(pid: Int32) -> Int {
        lock.lock()
        let n = entries.first { $0.pid == pid }?.count ?? 1
        entries.removeAll { $0.pid == pid }
        let list = entries
        lock.unlock()
        try? AppPaths.writeJSON(list, to: url)
        return n
    }

    func isPaused(_ pid: Int32) -> Bool { lock.lock(); defer { lock.unlock() }; return entries.contains { $0.pid == pid } }

    /// Resumes every recorded pause whose PID still has the same start time. Returns the number resumed.
    @discardableResult
    func resumeAll(startTime: (Int32) -> Double? = ProcInfo.startTime) -> Int {
        lock.lock()
        let list = entries
        entries = []
        lock.unlock()
        var n = 0
        for e in list where Self.sameProcess(recorded: e.start, current: startTime(e.pid)) {
            for _ in 0..<max(1, e.count) { kill(e.pid, SIGCONT) }
            n += 1
        }
        try? AppPaths.writeJSON([Entry](), to: url)
        return n
    }

    /// Pure: identity check for a recorded process.
    static func sameProcess(recorded: Double, current: Double?) -> Bool {
        guard let c = current else { return false }
        return abs(c - recorded) < 0.001
    }
}

enum ProcessActions {
    /// Process names that are refused for force quit / pause regardless of UI input.
    static let protectedNames: Set<String> = ["kernel_task", "launchd", "WindowServer", "loginwindow", "logind", "opendirectoryd",
                                              "securityd", "trustd", "configd", "mds", "coreservicesd", "syspolicyd",
                                              "UserEventAgent", "cfprefsd", "notifyd", "distnoted", "powerd", "diskarbitrationd"]

    /// Pure: pid 0/1, critical system processes and this app.
    static func isProtected(pid: Int32, name: String, path: String, ownPID: Int32 = getpid()) -> Bool {
        if pid <= 1 || pid == ownPID { return true }
        if protectedNames.contains(name) { return true }
        let base = (path as NSString).lastPathComponent
        return !base.isEmpty && protectedNames.contains(base)
    }

    static func isProtected(_ p: ProcessSample) -> Bool { isProtected(pid: p.pid, name: p.name, path: p.path) }
    static func isProtected(_ r: ProcRow) -> Bool { isProtected(pid: r.pid, name: r.name, path: r.path) }

    /// Polite quit: NSRunningApplication.terminate for apps, else SIGTERM.
    @discardableResult
    static func quit(pid: Int32) -> Bool {
        if let app = NSRunningApplication(processIdentifier: pid), app.activationPolicy != .prohibited {
            return app.terminate()
        }
        return kill(pid, SIGTERM) == 0
    }

    /// SIGKILL (after the caller confirmed).
    @discardableResult
    static func forceQuit(pid: Int32) -> Bool {
        if let app = NSRunningApplication(processIdentifier: pid), app.forceTerminate() { return true }
        return kill(pid, SIGKILL) == 0
    }

    /// SIGSTOP, remembered with the start time; resumed at quit.
    @discardableResult
    static func suspend(pid: Int32) -> Bool {
        guard let start = ProcInfo.startTime(pid) else { return false }
        guard kill(pid, SIGSTOP) == 0 else { return false }
        PausedProcesses.shared.add(pid: pid, start: start, name: ProcInfo.path(pid).map { ($0 as NSString).lastPathComponent } ?? "\(pid)")
        return true
    }

    /// SIGCONT, as many times as the process was paused from here.
    @discardableResult
    static func resume(pid: Int32) -> Bool {
        let n = PausedProcesses.shared.remove(pid: pid)
        var ok = true
        for _ in 0..<max(1, n) { ok = kill(pid, SIGCONT) == 0 && ok }
        return ok
    }

    /// Readable reason for a failed kill().
    static func errorText(_ err: Int32 = errno) -> String {
        switch err {
        case EPERM: return L.s("soft.proc.err.perm", "This process belongs to the system or another user.")
        case ESRCH: return L.s("soft.proc.err.gone", "The process has already ended.")
        default: return String(cString: strerror(err))
        }
    }

    /// Pure: the admin command for processes of root / other users.
    static func adminKillScript(pid: Int32, force: Bool) -> String {
        CommandRunner.shellCommand("/bin/kill", [force ? "-9" : "-15", String(pid)])
    }

    /// Kills a process owned by root or another user through one admin prompt.
    static func adminKill(pid: Int32, force: Bool) async -> ChangeOutcome {
        let r = await CommandRunner.runAdmin(script: adminKillScript(pid: pid, force: force), prompt: L.s("soft.proc.adminPrompt", "Mac Checkup wants to end a process of another user."))
        if r.cancelledByUser { return .cancelled }
        return r.ok ? .done : .failed(ServiceController.errorText(r))
    }
}
