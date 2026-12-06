import Foundation
import AppKit
import CheckupCore

/// Enable / disable / remove for startup entries. Classic login items are removed through System Events while
/// their {path, hidden} is saved in the journal, so Enable (or Undo) re-adds them exactly.
@MainActor
struct LoginItemActions {
    static let kind = "software.login-item"
    var journal: ChangeJournal = .shared
    var runner: SoftCommandRunning = SystemCommandRunner()

    nonisolated static func key(path: String) -> String { "software.login-item.\(path)" }

    nonisolated static func deleteScript(name: String) -> String {
        "tell application \"System Events\" to delete login item \"\(CommandRunner.appleScriptQuote(name))\""
    }

    nonisolated static func addScript(path: String, hidden: Bool) -> String {
        "tell application \"System Events\" to make login item at end with properties {path:\"\(CommandRunner.appleScriptQuote(path))\", hidden:\(hidden ? "true" : "false")}"
    }

    /// Turns an entry off (or removes it when `remove`). Launchd entries go through ServiceController.
    func disable(_ e: LoginEntry, remove: Bool = false) async -> ChangeOutcome {
        if e.managed { return .refused(L.s("soft.login.managedNo", "Managed by your organisation. It cannot be changed here.")) }
        switch e.kind {
        case .openAtLogin:
            guard let path = e.path else { return .failed(L.s("soft.login.noPath", "This item has no file path.")) }
            let key = Self.key(path: path)
            let title = remove ? L.s("soft.login.removed", "Removed {0} from Login Items", e.name) : L.s("soft.login.disabled", "Turned off {0} at login", e.name)
            journal.record(ChangeRecord(key: key, module: SoftwareModule.id, kind: Self.kind, title: title,
                                        detail: Self.deleteScript(name: e.name),
                                        original: .object(["path": .string(path), "hidden": .bool(e.hidden ?? false), "name": .string(e.name),
                                                           "action": .string(remove ? "remove" : "disable")]),
                                        applied: .object(["enabled": .bool(false)])))
            let r = await CommandRunner.runAppleScript(Self.deleteScript(name: e.name), timeout: 30)
            if LoginParsers.isAutomationDenied(r) { journal.forget(key: key); return .failed(L.s("soft.login.automation", "Mac Checkup is not allowed to control System Events. Allow it under Privacy & Security > Automation.")) }
            guard r.ok else { journal.forget(key: key); return .failed(ServiceController.errorText(r)) }
            ActivityLog.shared.add(tool: L.s("soft.login.tool", "Startup"), note: title)
            return .done
        case .userAgent, .globalAgent, .daemon:
            guard let li = e.launchItem else { return .failed(L.s("soft.bg.noPlist", "This item has no settings file to move.")) }
            return remove ? await ServiceController().remove(li) : await ServiceController().setEnabled(li, enabled: false)
        case .appHelper:
            SettingsPane.open(SettingsPane.loginItems)
            return .refused(L.s("soft.login.helperNo", "Only you can switch this item, in System Settings > General > Login Items & Extensions."))
        case .cron, .loginHook:
            return .refused(L.s("soft.login.legacyNo", "This older start mechanism is not switched from here. Ask a technician to remove it."))
        }
    }

    func enable(_ e: LoginEntry) async -> ChangeOutcome {
        switch e.kind {
        case .openAtLogin:
            guard let path = e.path else { return .failed(L.s("soft.login.noPath", "This item has no file path.")) }
            let key = Self.key(path: path)
            let r = await CommandRunner.runAppleScript(Self.addScript(path: path, hidden: e.hidden ?? false), timeout: 30)
            if LoginParsers.isAutomationDenied(r) { return .failed(L.s("soft.login.automation", "Mac Checkup is not allowed to control System Events. Allow it under Privacy & Security > Automation.")) }
            guard r.ok else { return .failed(ServiceController.errorText(r)) }
            journal.forget(key: key)
            ActivityLog.shared.add(tool: L.s("soft.login.tool", "Startup"), note: L.s("soft.login.enabled", "Turned on {0} at login", e.name))
            return .done
        case .userAgent, .globalAgent, .daemon:
            guard let li = e.launchItem else { return .failed(L.s("soft.bg.noPlist", "This item has no settings file to move.")) }
            return await ServiceController().setEnabled(li, enabled: true)
        case .appHelper:
            SettingsPane.open(SettingsPane.loginItems)
            return .refused(L.s("soft.login.helperNo", "Only you can switch this item, in System Settings > General > Login Items & Extensions."))
        case .cron, .loginHook:
            return .refused(L.s("soft.login.legacyNo", "This older start mechanism is not switched from here. Ask a technician to remove it."))
        }
    }

    /// Reverter for `software.login-item`: re-adds the saved login item.
    nonisolated static func revert(_ record: ChangeRecord) async -> Bool {
        guard let path = record.original["path"]?.stringValue else { return false }
        let hidden = record.original["hidden"]?.boolValue ?? false
        let r = await CommandRunner.runAppleScript(addScript(path: path, hidden: hidden), timeout: 30)
        return r.ok
    }

    /// Entries turned off from Mac Checkup (they no longer appear in System Events' list).
    static func disabledFromApp(journal: ChangeJournal = .shared) -> [LoginEntry] {
        journal.records(module: SoftwareModule.id).filter { $0.kind == kind }.compactMap { r in
            guard let path = r.original["path"]?.stringValue else { return nil }
            var e = LoginEntry(id: "open:" + path, name: r.original["name"]?.stringValue ?? (path as NSString).lastPathComponent,
                               kind: .openAtLogin, path: path)
            e.enabled = false
            e.hidden = r.original["hidden"]?.boolValue
            e.broken = !FileManager.default.fileExists(atPath: path)
            return e
        }
    }
}
