import Foundation
import AppKit
import CheckupCore

/// Result of one system change requested from the UI.
enum ChangeOutcome: Equatable, Sendable {
    case done
    case cancelled                  // admin prompt dismissed: nothing changed, no error shown
    case refused(String)            // protected item; never attempted
    case failed(String)

    var isDone: Bool { self == .done }
}

/// launchd changes: start/stop, enable/disable, remove with backup, Undo. Every change that persists is
/// recorded in the ChangeJournal BEFORE it is applied (kind `software.launchd`).
@MainActor
struct ServiceController {
    nonisolated static let kind = "software.launchd"
    var runner: SoftCommandRunning = SystemCommandRunner()
    var journal: ChangeJournal = .shared
    var uid: uid_t = getuid()

    nonisolated static func journalKey(_ item: LaunchItem) -> String { "software.launchd.\(item.domain.rawValue)/\(item.label)" }
    nonisolated static func removalKey(_ item: LaunchItem) -> String { "software.launchd.removed.\(item.domain.rawValue)/\(item.label)" }

    func target(_ item: LaunchItem) -> String { "\(item.domain.launchctlDomain(uid: uid))/\(item.label)" }

    // MARK: Commands (pure, shown to the user before running)

    func enableCommands(_ item: LaunchItem, enabled: Bool) -> [[String]] {
        let domain = item.domain.launchctlDomain(uid: uid)
        if enabled {
            var c = [["/bin/launchctl", "enable", target(item)]]
            if let p = item.plistURL?.path { c.append(["/bin/launchctl", "bootstrap", domain, p]) }
            return c
        }
        return [["/bin/launchctl", "disable", target(item)], ["/bin/launchctl", "bootout", target(item)]]
    }

    func startCommands(_ item: LaunchItem) -> [[String]] {
        var c: [[String]] = []
        if !item.loaded, let p = item.plistURL?.path { c.append(["/bin/launchctl", "bootstrap", item.domain.launchctlDomain(uid: uid), p]) }
        c.append(["/bin/launchctl", "kickstart", target(item)])
        return c
    }

    func stopCommands(_ item: LaunchItem) -> [[String]] { [["/bin/launchctl", "kill", "SIGTERM", target(item)]] }

    func removeCommands(_ item: LaunchItem, backupFolder: URL) -> [[String]] {
        guard let p = item.plistURL?.path else { return [] }
        return [["/bin/launchctl", "bootout", target(item)],
                ["/bin/mkdir", "-p", backupFolder.path],
                ["/bin/mv", p, backupFolder.appendingPathComponent((p as NSString).lastPathComponent).path]]
    }

    /// Shell text of a command list. The first command must succeed; later bootout/bootstrap steps
    /// tolerate "not loaded" / "already loaded".
    nonisolated static func script(_ commands: [[String]], tolerant: Set<Int> = []) -> String {
        commands.enumerated().map { i, c in
            let line = CommandRunner.shellCommand(c[0], Array(c.dropFirst()))
            return tolerant.contains(i) ? "(\(line) || true)" : line
        }.joined(separator: " && ")
    }

    nonisolated static func display(_ commands: [[String]]) -> [String] {
        commands.map { CommandRunner.shellCommand($0[0], Array($0.dropFirst())) }
    }

    // MARK: Execution

    /// Runs commands unprivileged for agents, through one admin prompt for daemons.
    private func execute(_ commands: [[String]], admin: Bool, tolerant: Set<Int>, prompt: String) async -> ChangeOutcome {
        if admin {
            let r = await runner.runAdmin(script: Self.script(commands, tolerant: tolerant), prompt: prompt)
            if r.cancelledByUser { return .cancelled }
            return r.ok ? .done : .failed(Self.errorText(r))
        }
        for (i, c) in commands.enumerated() {
            let r = await runner.run(c[0], Array(c.dropFirst()), timeout: 30)
            if !r.ok && !tolerant.contains(i) { return .failed(Self.errorText(r)) }
        }
        return .done
    }

    nonisolated static func errorText(_ r: CommandResult) -> String {
        let t = (r.stderr.isEmpty ? r.stdout : r.stderr).trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? L.s("soft.err.exit", "The command ended with code {0}.", r.exitCode) : t
    }

    /// Enables or disables a job. Records the original state first (the journal keeps the first original).
    func setEnabled(_ item: LaunchItem, enabled: Bool) async -> ChangeOutcome {
        if !enabled && ServiceKnowledge.isProtected(item) {
            return .refused(L.s("soft.bg.protected", "macOS needs this service, so Mac Checkup does not turn it off."))
        }
        if item.domain.isSystem { return .refused(L.s("soft.bg.readOnly", "Items that are part of macOS cannot be changed.")) }
        let key = Self.journalKey(item)
        let original: JSONValue = .object(["enabled": .bool(!item.disabled), "loaded": .bool(item.loaded),
                                           "label": .string(item.label), "domain": .string(item.domain.rawValue),
                                           "plist": .string(item.plistURL?.path ?? ""), "action": .string("enable")])
        let name = ServiceKnowledge.friendlyName(for: item)
        let title = enabled ? L.s("soft.bg.change.enable", "Turned on {0}", name) : L.s("soft.bg.change.disable", "Turned off {0}", name)
        let commands = enableCommands(item, enabled: enabled)
        let hadRecord = journal.record(forKey: key) != nil
        _ = journal.record(ChangeRecord(key: key, module: SoftwareModule.id, kind: Self.kind, title: title,
                                        detail: Self.display(commands).joined(separator: "\n"),
                                        original: original, applied: .object(["enabled": .bool(enabled)]),
                                        needsAdmin: item.domain.needsAdmin))
        let outcome = await execute(commands, admin: item.domain.needsAdmin, tolerant: [1],
                                    prompt: L.s("soft.bg.adminPrompt", "Mac Checkup wants to change a background service."))
        if outcome.isDone {
            let nowDisabled = await isDisabled(item)
            if let nowDisabled, nowDisabled == enabled {
                if !hadRecord { journal.forget(key: key) }
                return .failed(L.s("soft.bg.verifyFailed", "The change did not take effect."))
            }
            // Back at the state from before Mac Checkup first touched it: nothing left to undo.
            if let orig = journal.record(forKey: key)?.original["enabled"]?.boolValue, orig == enabled { journal.forget(key: key) }
            ActivityLog.shared.add(tool: L.s("soft.bg.tool", "Background services"), note: title)
        } else if !hadRecord {
            journal.forget(key: key)
        }
        return outcome
    }

    /// Reads back the launchd disabled database for the job's domain.
    func isDisabled(_ item: LaunchItem) async -> Bool? {
        let r = await runner.run("/bin/launchctl", ["print-disabled", item.domain.launchctlDomain(uid: uid)], timeout: 10)
        guard r.ok else { return nil }
        return LaunchctlParser.printDisabled(r.stdout)[item.label]
    }

    func start(_ item: LaunchItem) async -> ChangeOutcome {
        if item.domain.isSystem { return .refused(L.s("soft.bg.readOnly", "Items that are part of macOS cannot be changed.")) }
        let c = startCommands(item)
        let outcome = await execute(c, admin: item.domain.needsAdmin, tolerant: c.count > 1 ? [0] : [],
                                    prompt: L.s("soft.bg.adminPrompt", "Mac Checkup wants to change a background service."))
        if outcome.isDone { ActivityLog.shared.add(tool: L.s("soft.bg.tool", "Background services"), note: L.s("soft.bg.started", "Started {0}", item.label)) }
        return outcome
    }

    func stop(_ item: LaunchItem) async -> ChangeOutcome {
        if ServiceKnowledge.isProtected(item) { return .refused(L.s("soft.bg.protected", "macOS needs this service, so Mac Checkup does not turn it off.")) }
        let outcome = await execute(stopCommands(item), admin: item.domain.needsAdmin, tolerant: [],
                                    prompt: L.s("soft.bg.adminPrompt", "Mac Checkup wants to change a background service."))
        if outcome.isDone { ActivityLog.shared.add(tool: L.s("soft.bg.tool", "Background services"), note: L.s("soft.bg.stopped", "Stopped {0}", item.label)) }
        return outcome
    }

    /// Moves the plist into the backup folder after bootout. Undo moves it back and bootstraps it.
    func remove(_ item: LaunchItem, backupFolder: URL = SoftFiles.launchdBackupFolder()) async -> ChangeOutcome {
        if ServiceKnowledge.isProtected(item) || item.domain.isSystem {
            return .refused(L.s("soft.bg.protected", "macOS needs this service, so Mac Checkup does not turn it off."))
        }
        guard let plist = item.plistURL?.path else { return .failed(L.s("soft.bg.noPlist", "This item has no settings file to move.")) }
        let backup = backupFolder.appendingPathComponent((plist as NSString).lastPathComponent).path
        let key = Self.removalKey(item)
        let commands = removeCommands(item, backupFolder: backupFolder)
        let name = ServiceKnowledge.friendlyName(for: item)
        _ = journal.record(ChangeRecord(key: key, module: SoftwareModule.id, kind: Self.kind,
                                        title: L.s("soft.bg.change.remove", "Removed {0}", name),
                                        detail: Self.display(commands).joined(separator: "\n"),
                                        original: .object(["action": .string("remove"), "plist": .string(plist), "backup": .string(backup),
                                                           "label": .string(item.label), "domain": .string(item.domain.rawValue),
                                                           "loaded": .bool(item.loaded), "name": .string(name)]),
                                        applied: .object(["removed": .bool(true)]), needsAdmin: item.domain.needsAdmin))
        let outcome: ChangeOutcome
        if item.domain.needsAdmin || item.domain == .globalAgent {
            outcome = await execute(commands, admin: true, tolerant: [0], prompt: L.s("soft.bg.adminPrompt", "Mac Checkup wants to change a background service."))
        } else {
            _ = await runner.run(commands[0][0], Array(commands[0].dropFirst()), timeout: 20)
            do {
                try FileManager.default.createDirectory(at: backupFolder, withIntermediateDirectories: true)
                try FileManager.default.moveItem(atPath: plist, toPath: backup)
                outcome = .done
            } catch {
                outcome = .failed(error.localizedDescription)
            }
        }
        if outcome.isDone {
            ActivityLog.shared.add(tool: L.s("soft.bg.tool", "Background services"), note: L.s("soft.bg.change.remove", "Removed {0}", name))
        } else {
            journal.forget(key: key)
        }
        return outcome
    }

    /// Reverts one journal record of kind `software.launchd`.
    func revert(_ record: ChangeRecord) async -> Bool {
        let o = record.original
        guard let label = o["label"]?.stringValue, let domainRaw = o["domain"]?.stringValue,
              let domain = LaunchDomain(rawValue: domainRaw) else { return false }
        let plist = o["plist"]?.stringValue ?? ""
        let domainTarget = domain.launchctlDomain(uid: uid)
        if o["action"]?.stringValue == "remove" {
            guard let backup = o["backup"]?.stringValue else { return false }
            let cmds: [[String]] = [["/bin/mv", backup, plist], ["/bin/launchctl", "bootstrap", domainTarget, plist]]
            if domain.needsAdmin || domain == .globalAgent {
                let r = await runner.runAdmin(script: Self.script(cmds, tolerant: [1]), prompt: L.s("soft.bg.adminPrompt", "Mac Checkup wants to change a background service."))
                return r.ok
            }
            do { try FileManager.default.moveItem(atPath: backup, toPath: plist) } catch { AppLog.swallowed(error); return false }
            if o["loaded"]?.boolValue == true { _ = await runner.run(cmds[1][0], Array(cmds[1].dropFirst()), timeout: 20) }
            return true
        }
        let enabled = o["enabled"]?.boolValue ?? true
        var item = LaunchItem(label: label, domain: domain, plistURL: plist.isEmpty ? nil : URL(fileURLWithPath: plist))
        item.loaded = !enabled
        var cmds = enableCommands(item, enabled: enabled)
        if enabled && o["loaded"]?.boolValue == false { cmds = [cmds[0]] }   // was enabled but not loaded: only clear the flag
        let outcome = await execute(cmds, admin: domain.needsAdmin, tolerant: [1], prompt: L.s("soft.bg.adminPrompt", "Mac Checkup wants to change a background service."))
        return outcome.isDone
    }
}

// MARK: - Change list ("Changed from Mac Checkup")

extension ServiceController {
    /// Journal records of this module that concern launchd jobs, newest first.
    nonisolated static func changes(in journal: ChangeJournal = .shared) -> [ChangeRecord] {
        journal.records(module: SoftwareModule.id).filter { $0.kind == kind }.sorted { $0.date > $1.date }
    }
}
