import Foundation
import CheckupCore

/// Command execution seam: production runs real tools, tests inject a fake so no command is ever executed.
protocol PowerShell: Sendable {
    func run(_ executable: String, _ arguments: [String], timeout: TimeInterval) async -> CommandResult
    func runAdmin(script: String, prompt: String?) async -> CommandResult
}

struct LivePowerShell: PowerShell {
    func run(_ executable: String, _ arguments: [String], timeout: TimeInterval) async -> CommandResult {
        await CommandRunner.run(executable, arguments, timeout: timeout)
    }
    func runAdmin(script: String, prompt: String?) async -> CommandResult {
        await CommandRunner.runAdmin(script: script, prompt: prompt)
    }
}

enum PowerEnvironment {
    /// Replaced by tests.
    nonisolated(unsafe) static var shell: PowerShell = LivePowerShell()
    nonisolated(unsafe) static var journal: ChangeJournal = .shared
    nonisolated(unsafe) static var activity: ActivityLog? = .shared
}

/// Outcome of a confirmed pmset change.
enum PowerApplyResult: Equatable, Sendable {
    case applied
    case cancelled
    case failed(String)

    var ok: Bool { self == .applied }
}

extension Pmset {
    static let journalKind = "power.pmset"

    static func read() async -> PowerSettings {
        let r = await PowerEnvironment.shell.run(path, ["-g", "custom"], timeout: 15)
        return r.ok ? parseCustom(r.stdout) : [:]
    }

    static func readCapabilities() async -> Set<String> {
        let r = await PowerEnvironment.shell.run(path, ["-g", "cap"], timeout: 15)
        return r.ok ? parseCapabilities(r.stdout) : []
    }

    static func readAssertions() async -> AssertionReport? {
        let r = await PowerEnvironment.shell.run(path, ["-g", "assertions"], timeout: 15)
        return r.ok ? parseAssertionReport(r.stdout) : nil
    }

    static func readSchedule() async -> [ScheduledEvent] {
        let r = await PowerEnvironment.shell.run(path, ["-g", "sched"], timeout: 15)
        return r.ok ? parseSchedule(r.stdout) : []
    }

    static func readBatteryLines() async -> [BatteryLine] {
        let r = await PowerEnvironment.shell.run(path, ["-g", "ps"], timeout: 15)
        return r.ok ? parseBatteryLines(r.stdout) : []
    }

    static func readStats() async -> [String: Int] {
        let r = await PowerEnvironment.shell.run(path, ["-g", "stats"], timeout: 15)
        return r.ok ? parseStats(r.stdout) : [:]
    }

    /// Single-key convenience (schema signature).
    static func set(_ key: String, value: String, source: PowerSource, title: String, temporary: Bool = false) async -> Bool {
        await apply([PmsetChange(source: source, key: key, value: value)], title: title, temporary: temporary) == .applied
    }

    /// Writes several pmset values with ONE admin prompt. The caller has already confirmed with the user
    /// (`PowerActions.confirmAndApply`). Journals each key before applying, verifies by reading back, and
    /// forgets records whose value did not change.
    /// Main actor: ChangeJournal publishes its records synchronously only on the main thread, so journal
    /// reads right after a write (and back-to-back writes) are only consistent there.
    @MainActor
    static func apply(_ changes: [PmsetChange], title: String, temporary: Bool = false) async -> PowerApplyResult {
        guard !changes.isEmpty else { return .applied }
        let journal = PowerEnvironment.journal
        let before = await read()
        // Without the value in force now the change could not be undone exactly: refuse it.
        let unreadable = changes.filter { before[$0.source]?[$0.key] == nil }.map(\.key)
        guard unreadable.isEmpty else {
            return .failed(L.s("power.apply.unreadable", "The current value of {0} could not be read, so the change could not be undone later. Nothing was changed.",
                               unreadable.joined(separator: ", ")))
        }
        var previous: [String: ChangeRecord] = [:]
        for c in changes {
            if let existing = journal.record(forKey: c.journalKey) { previous[c.journalKey] = existing }
            let original: JSONValue = .string(before[c.source]?[c.key] ?? "")
            journal.record(ChangeRecord(key: c.journalKey, module: PowerModule.id, kind: journalKind, title: title,
                                        detail: c.command, original: original, applied: .string(c.value),
                                        temporary: temporary, needsAdmin: true))
        }
        let script = changes.map(\.command).joined(separator: " && ")
        let r = await PowerEnvironment.shell.runAdmin(script: script, prompt: L.s("power.admin.prompt", "Mac Checkup wants to change energy settings."))
        let after = await read()
        var failed: [String] = []
        for c in changes {
            let now = after[c.source]?[c.key]
            let rec = journal.record(forKey: c.journalKey)
            if now == c.value {
                // Back at the original value: nothing left to undo.
                if rec?.original == .string(c.value) { journal.forget(key: c.journalKey) }
                continue
            }
            failed.append(c.key)
            if let prev = previous[c.journalKey] { journal.record(prev) } else { journal.forget(key: c.journalKey) }
        }
        if r.cancelledByUser { return .cancelled }
        if failed.isEmpty {
            PowerEnvironment.activity?.add(tool: title, note: script, kind: .ok)
            return .applied
        }
        let msg = r.ok ? L.s("power.apply.notTaken", "macOS did not accept: {0}", failed.joined(separator: ", ")) : (r.stderr.isEmpty ? r.stdout : r.stderr)
        PowerEnvironment.activity?.add(tool: title, note: msg, kind: .warn)
        return .failed(msg)
    }

    /// Shell script that puts every given pmset record back (one admin prompt for many keys).
    /// Commands are separated by ";" so one key macOS refuses does not stop the others; callers verify
    /// every key by reading the values back.
    static func revertScript(for records: [ChangeRecord]) -> String? {
        let cmds: [String] = records.compactMap { rec in
            guard rec.kind == journalKind, let (source, key) = PmsetChange.parse(journalKey: rec.key),
                  let value = rec.original.stringValue, !value.isEmpty else { return nil }
            return PmsetChange(source: source, key: key, value: value).command
        }
        return cmds.isEmpty ? nil : cmds.joined(separator: "; ")
    }

    /// Journal records whose pmset key is back at its original value in `settings` (pure).
    static func restoredRecords(_ records: [ChangeRecord], settings: PowerSettings) -> [ChangeRecord] {
        records.filter { rec in
            guard rec.kind == journalKind, let (s, k) = PmsetChange.parse(journalKey: rec.key) else { return false }
            return settings[s]?[k] == rec.original.stringValue
        }
    }

    /// Reverter registered for kind `power.pmset`.
    static func revert(_ record: ChangeRecord) async -> Bool {
        guard let script = revertScript(for: [record]),
              let (source, key) = PmsetChange.parse(journalKey: record.key) else { return false }
        let r = await PowerEnvironment.shell.runAdmin(script: script, prompt: L.s("power.admin.prompt", "Mac Checkup wants to change energy settings."))
        guard !r.cancelledByUser else { return false }
        let after = await read()
        return after[source]?[key] == record.original.stringValue
    }
}

/// Other privileged power changes (scheduled wake cancel, AutoBoot) share the same journal flow.
enum PowerJournal {
    static let scheduleKind = "power.schedule"
    static let nvramKind = "power.nvram"

    /// `pmset schedule cancel <type> "<MM/dd/yy HH:mm:ss>" <owner>`.
    static func cancelArguments(_ e: ScheduledEvent) -> [String]? {
        guard let date = e.date, let owner = e.owner else { return nil }
        return ["schedule", "cancel", e.type, Pmset.schedFormatters[1].string(from: date), owner]
    }

    static func scheduleArguments(type: String, date: Date, owner: String) -> [String] {
        ["schedule", type, Pmset.schedFormatters[1].string(from: date), owner]
    }

    @MainActor
    static func cancel(_ e: ScheduledEvent) async -> PowerApplyResult {
        guard let args = cancelArguments(e), let date = e.date, let owner = e.owner else { return .failed("") }
        let key = "power.schedule.\(e.type).\(Int(date.timeIntervalSince1970)).\(owner)"
        let title = L.s("power.sched.cancelTitle", "Cancel scheduled wake by {0}", owner)
        let original = JSONValue.object(["type": .string(e.type), "date": .number(date.timeIntervalSince1970), "owner": .string(owner)])
        PowerEnvironment.journal.record(ChangeRecord(key: key, module: PowerModule.id, kind: scheduleKind, title: title,
                                                     detail: CommandRunner.shellCommand(Pmset.path, args),
                                                     original: original, applied: .string("cancelled"), needsAdmin: true))
        let r = await PowerEnvironment.shell.runAdmin(script: CommandRunner.shellCommand(Pmset.path, args), prompt: nil)
        let still = await Pmset.readSchedule().contains { $0.date == e.date && $0.owner == e.owner && $0.type == e.type }
        if r.cancelledByUser || still {
            PowerEnvironment.journal.forget(key: key)
            return r.cancelledByUser ? .cancelled : .failed(r.stderr)
        }
        PowerEnvironment.activity?.add(tool: title, note: CommandRunner.shellCommand(Pmset.path, args), kind: .ok)
        return .applied
    }

    /// Reverter for `power.schedule`: schedules the same event again when it is still in the future.
    static func revertSchedule(_ rec: ChangeRecord) async -> Bool {
        guard let type = rec.original["type"]?.stringValue, let t = rec.original["date"]?.doubleValue,
              let owner = rec.original["owner"]?.stringValue else { return false }
        let date = Date(timeIntervalSince1970: t)
        guard date > Date() else { return true }   // the event time has passed: nothing to put back
        let r = await PowerEnvironment.shell.runAdmin(script: CommandRunner.shellCommand(Pmset.path, scheduleArguments(type: type, date: date, owner: owner)), prompt: nil)
        return r.ok
    }

    /// `nvram AutoBoot=<value>` (Apple silicon notebooks: start when the lid opens or power is connected).
    @MainActor
    static func setAutoBoot(_ value: String, original: String?) async -> PowerApplyResult {
        let key = "power.nvram.AutoBoot"
        let title = L.s("power.autoboot.title", "Start up when the lid opens or power is connected")
        let cmd = CommandRunner.shellCommand("/usr/sbin/nvram", ["AutoBoot=\(value)"])
        PowerEnvironment.journal.record(ChangeRecord(key: key, module: PowerModule.id, kind: nvramKind, title: title, detail: cmd,
                                                     original: original.map(JSONValue.string) ?? .null, applied: .string(value), needsAdmin: true))
        let r = await PowerEnvironment.shell.runAdmin(script: cmd, prompt: nil)
        let now = await readNVRAM()["AutoBoot"]
        if r.cancelledByUser || now != value {
            PowerEnvironment.journal.forget(key: key)
            return r.cancelledByUser ? .cancelled : .failed(r.stderr)
        }
        if original == value { PowerEnvironment.journal.forget(key: key) }
        PowerEnvironment.activity?.add(tool: title, note: cmd, kind: .ok)
        return .applied
    }

    static func revertNVRAM(_ rec: ChangeRecord) async -> Bool {
        guard let v = rec.original.stringValue else { return false }
        let r = await PowerEnvironment.shell.runAdmin(script: CommandRunner.shellCommand("/usr/sbin/nvram", ["AutoBoot=\(v)"]), prompt: nil)
        return r.ok
    }

    static func readNVRAM() async -> [String: String] {
        let r = await PowerEnvironment.shell.run("/usr/sbin/nvram", ["-p"], timeout: 10)
        return r.ok ? Pmset.parseNVRAM(r.stdout) : [:]
    }
}
