import Foundation
import AppKit
import CheckupCore

/// TRIM status, First Aid (diskutil verifyVolume / repairVolume), disk sleep, local snapshot thinning.
public enum Maintenance {

    /// TRIM line for one disk: internal Apple SSDs always trim; externals show what macOS reports.
    public static func trim(_ d: PhysicalDisk) -> (severity: Severity, text: String)? {
        guard d.isSolidState else { return nil }
        if d.kind == .appleInternal || (d.isInternal && d.trimSupported != false) {
            return (.ok, L.s("storage.trim.internal", "TRIM is always on for the internal SSD. macOS trims continuously; there is no manual re-trim on a Mac."))
        }
        switch d.trimSupported {
        case .some(true): return (.ok, L.s("storage.trim.on", "TRIM is on for this drive."))
        case .some(false): return (.info, L.s("storage.trim.off", "TRIM is off. For third-party SSDs macOS enables it only with the trimforce command, a system change you make yourself in Terminal (sudo trimforce enable) after reading its warning."))
        case .none: return (.notTested, L.s("storage.trim.unknown", "macOS does not say whether TRIM is used for this drive (common for USB enclosures)."))
        }
    }

    /// Pure: `pmset -g custom` / `pmset -g` → disk sleep minutes (first value found; 0 = never).
    public static func diskSleepMinutes(_ pmset: String) -> Int? {
        for line in pmset.split(separator: "\n") {
            let p = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            if p.count >= 2, p[0] == "disksleep", let v = Int(p[1]) { return v }
        }
        return nil
    }

    public static func readDiskSleep() async -> Int? {
        let r = await CommandRunner.run("/usr/bin/pmset", ["-g"], timeout: 10)
        return diskSleepMinutes(r.stdout)
    }

    /// Pure summary of diskutil verify/repair output.
    public static func summarize(_ lines: [String]) -> (ok: Bool?, text: String) {
        let all = lines.joined(separator: "\n").lowercased()
        if all.contains("appears to be ok") || (all.contains("exit code is 0") && !all.contains("corrupt")) {
            return (true, L.s("storage.firstaid.ok", "No problems found. The file system is consistent."))
        }
        if all.contains("corrupt") || all.contains("needs to be repaired") || all.contains("exit code is 8") || all.contains("error: ") {
            return (false, L.s("storage.firstaid.bad", "Problems were found in the file system. Back up first, then repair (for the startup disk: from macOS Recovery with Disk Utility)."))
        }
        if all.contains("unable to unmount") || all.contains("permission") || all.contains("not privileged") {
            return (nil, L.s("storage.firstaid.denied", "The check could not run on this volume without administrator rights. Use Disk Utility > First Aid instead."))
        }
        return (nil, L.s("storage.firstaid.unclear", "The check finished without a clear result. See the details."))
    }

    public static func openDiskUtility() {
        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Disk Utility.app"))
    }

    /// Asks macOS to delete local Time Machine snapshots (admin). Not revertible: snapshots are gone.
    public static func thinSnapshots() async -> CommandResult {
        let script = CommandRunner.shellCommand("/usr/bin/tmutil", ["thinlocalsnapshots", "/", "999999999999", "4"])
        return await CommandRunner.runAdmin(script: script, prompt: L.s("storage.snap.prompt", "Mac Checkup needs your password to delete local Time Machine snapshots."))
    }
}

/// First Aid runner (one at a time), with streamed output and Stop.
@MainActor
public final class FirstAid: ObservableObject {
    public static let shared = FirstAid()
    public enum State: Equatable {
        case idle
        case running(volume: String)
        case finished(volume: String, ok: Bool?, summary: String)
    }
    @Published public private(set) var state: State = .idle
    @Published public private(set) var lines: [String] = []
    private var task: Task<Void, Never>?

    public var isRunning: Bool { if case .running = state { return true }; return false }

    public func verify(_ v: VolumeInfo) { run(v, repair: false) }

    /// Repair: only for non-boot volumes, after a strong confirmation by the caller. Logged in ActivityLog.
    public func repair(_ v: VolumeInfo) { run(v, repair: true) }

    private func run(_ v: VolumeInfo, repair: Bool) {
        guard !isRunning, v.id.hasPrefix("disk"), v.id.allSatisfy({ $0.isLetter || $0.isNumber }) else { return }
        lines = []
        state = .running(volume: v.name)
        let verb = repair ? "repairVolume" : "verifyVolume"
        task = Task {
            for await line in CommandRunner.stream("/usr/sbin/diskutil", [verb, v.id], timeout: 1800) {
                lines.append(line)
                if lines.count > 2000 { lines.removeFirst(lines.count - 2000) }
            }
            let s = Maintenance.summarize(lines)
            state = .finished(volume: v.name, ok: s.ok, summary: s.text)
            ActivityLog.shared.add(tool: repair ? "First Aid repair" : "First Aid verify", note: "\(v.name) (\(v.id))",
                                   kind: s.ok == false ? .warn : .ok)
        }
    }

    public func stop() {
        task?.cancel()
        task = nil
        if case .running(let name) = state {
            state = .finished(volume: name, ok: nil, summary: L.s("storage.firstaid.stopped", "Check stopped."))
        }
    }
}
