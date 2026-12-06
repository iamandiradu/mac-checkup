import Foundation
import CheckupCore

/// "Sleep image" row (Hibernate analog): pmset hibernatemode 0 / 3 / 25.
enum Hibernate {
    static let journalKind = "diagnostics-tools.hibernate"
    static let journalKey = "diagnostics-tools.pmset.hibernatemode"

    /// Pure: hibernatemode from `pmset -g`.
    static func parseMode(_ text: String) -> Int? {
        for raw in text.split(separator: "\n") {
            let parts = raw.split(separator: " ", omittingEmptySubsequences: true)
            if parts.count >= 2, parts[0] == "hibernatemode", let v = Int(parts[1]) { return v }
        }
        return nil
    }

    static func describe(_ mode: Int) -> String {
        switch mode {
        case 0: return L.s("diag.hib.0", "Memory is kept powered only (fast wake, nothing written to disk)")
        case 3: return L.s("diag.hib.3", "Safe sleep: memory is also saved to disk")
        case 25: return L.s("diag.hib.25", "Hibernate: memory is saved to disk and power is removed")
        default: return L.s("diag.hib.other", "Custom mode {0}", mode)
        }
    }

    static func read() async -> (mode: Int?, imageBytes: UInt64?) {
        let out = await CommandRunner.run("/usr/bin/pmset", ["-g"], timeout: 10).stdout
        let size = (try? FileManager.default.attributesOfItem(atPath: "/private/var/vm/sleepimage")[.size] as? NSNumber)?.uint64Value
        return (parseMode(out), size)
    }

    /// Changes the mode with the journal (original kept once), one admin prompt, verified by reading back.
    @MainActor
    static func set(_ mode: Int, current: Int) async -> Bool? {
        let cmd = CommandRunner.shellCommand("/usr/bin/pmset", ["-a", "hibernatemode", String(mode)])
        // An existing record holds the value from before Mac Checkup first changed it: never drop it on failure.
        let hadRecord = ChangeJournal.shared.record(forKey: journalKey) != nil
        ChangeJournal.shared.record(ChangeRecord(key: journalKey, module: DiagnosticsModule.id, kind: journalKind,
                                                 title: L.s("diag.hib.title", "Sleep image mode"), detail: cmd,
                                                 original: .number(Double(current)), applied: .number(Double(mode)), needsAdmin: true))
        let r = await CommandRunner.runAdmin(script: cmd, prompt: L.s("diag.hib.prompt", "Mac Checkup wants to change how the Mac sleeps."))
        if r.cancelledByUser {
            if !hadRecord { ChangeJournal.shared.forget(key: journalKey) }
            return nil
        }
        let now = await read().mode
        if now == mode {
            if let rec = ChangeJournal.shared.record(forKey: journalKey), rec.original == .number(Double(mode)) { ChangeJournal.shared.forget(key: journalKey) }
            ActivityLog.shared.add(tool: L.s("diag.hib.title", "Sleep image mode"), note: describe(mode), kind: .ok)
            return true
        }
        if !hadRecord { ChangeJournal.shared.forget(key: journalKey) }
        return false
    }

    /// Reverter: puts the saved mode back and confirms it by reading `pmset -g` again.
    static func revert(_ rec: ChangeRecord) async -> Bool {
        guard let v = rec.original.doubleValue else { return false }
        let r = await CommandRunner.runAdmin(script: CommandRunner.shellCommand("/usr/bin/pmset", ["-a", "hibernatemode", String(Int(v))]),
                                             prompt: L.s("diag.hib.prompt", "Mac Checkup wants to change how the Mac sleeps."))
        guard r.ok else { return false }
        return await read().mode == Int(v)
    }
}
