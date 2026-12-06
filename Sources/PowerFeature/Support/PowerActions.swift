import SwiftUI
import AppKit
import CheckupCore

/// Plain-language names for pmset keys and values.
enum PowerKeys {
    static func label(_ key: String) -> String {
        switch key {
        case "displaysleep": return L.s("power.key.displaysleep", "Turn the display off after")
        case "sleep": return L.s("power.key.sleep", "Put the Mac to sleep after")
        case "disksleep": return L.s("power.key.disksleep", "Put hard disks to sleep after")
        case "powernap": return L.s("power.key.powernap", "Power Nap")
        case "womp": return L.s("power.key.womp", "Wake for network access")
        case "tcpkeepalive": return L.s("power.key.tcpkeepalive", "Keep network connections alive during sleep")
        case "powermode": return L.s("power.key.powermode", "Energy mode")
        case "lowpowermode": return L.s("power.key.lowpowermode", "Low Power Mode")
        case "highpowermode": return L.s("power.key.highpowermode", "High Power Mode")
        case "lessbright": return L.s("power.key.lessbright", "Slightly dim the display on battery")
        case "autorestart": return L.s("power.key.autorestart", "Start up automatically after a power failure")
        case "standby": return L.s("power.key.standby", "Deep sleep (standby)")
        case "hibernatemode": return L.s("power.key.hibernatemode", "Hibernation")
        case "lidwake": return L.s("power.key.lidwake", "Wake when the lid opens")
        case "proximitywake": return L.s("power.key.proximitywake", "Wake for nearby devices")
        case "networkoversleep": return L.s("power.key.networkoversleep", "Keep network reachable over sleep")
        case "ttyskeepawake": return L.s("power.key.ttyskeepawake", "Stay awake during remote terminal sessions")
        case "Sleep On Power Button": return L.s("power.key.powerbutton", "Power button puts the Mac to sleep")
        default: return key
        }
    }

    static let minuteKeys: Set<String> = ["displaysleep", "sleep", "disksleep"]

    static func valueText(_ key: String, _ value: String) -> String {
        if minuteKeys.contains(key), let n = Int(value) {
            return n == 0 ? L.s("power.value.never", "Never") : minutes(n)
        }
        if key == "powermode" || key == "lowpowermode" || key == "highpowermode", let n = Int(value) {
            if key == "lowpowermode" { return n == 1 ? EnergyMode.low.title : EnergyMode.automatic.title }
            if key == "highpowermode" { return n == 1 ? EnergyMode.high.title : EnergyMode.automatic.title }
            return (EnergyMode(rawValue: n) ?? .automatic).title
        }
        if value == "1" { return L.s("power.value.on", "On") }
        if value == "0" { return L.s("power.value.off", "Off") }
        return value
    }

    static func minutes(_ n: Int) -> String {
        if n < 60 { return L.s("power.value.min", "{0} min", n) }
        if n % 60 == 0 { return n == 60 ? L.s("power.value.hour", "1 hour") : L.s("power.value.hours", "{0} hours", n / 60) }
        return L.s("power.value.hm", "{0} h {1} min", n / 60, n % 60)
    }

    static func describe(_ c: PmsetChange, current: String?) -> String {
        let from = current.map { valueText(c.key, $0) } ?? "?"
        return "\(c.source.title): \(label(c.key)) \(from) → \(valueText(c.key, c.value))   (\(c.command))"
    }
}

/// Energy mode (Windows power plan analog): pmset powermode 1 / 0 / 2.
enum EnergyMode: Int, CaseIterable, Sendable {
    case low = 1, automatic = 0, high = 2

    static let ordered: [EnergyMode] = [.low, .automatic, .high]

    var title: String {
        switch self {
        case .low: return L.s("power.mode.low", "Low Power")
        case .automatic: return L.s("power.mode.auto", "Automatic")
        case .high: return L.s("power.mode.high", "High Power")
        }
    }
    var subtitle: String {
        switch self {
        case .low: return L.s("power.mode.lowSub", "Cool and quiet: lower peak speed, longer battery life")
        case .automatic: return L.s("power.mode.autoSub", "Normal: full speed when needed, efficient when idle")
        case .high: return L.s("power.mode.highSub", "Full speed: fans may run more to sustain heavy work")
        }
    }
    /// Blocks lit on the dial (SMD Win: Saver 4, Balanced 7, High 10 of 14).
    var blocks: Int { switch self { case .low: 4; case .automatic: 7; case .high: 10 } }

    /// Reads the mode of one source from pmset values (powermode on current macOS, lowpowermode/highpowermode before).
    static func read(_ values: [String: String]?) -> EnergyMode? {
        guard let v = values else { return nil }
        if let p = v["powermode"].flatMap(Int.init) { return EnergyMode(rawValue: p) ?? .automatic }
        if v["highpowermode"] == "1" { return .high }
        if let l = v["lowpowermode"] { return l == "1" ? .low : .automatic }
        return nil
    }

    /// pmset changes that select this mode on one source.
    static func changes(to mode: EnergyMode, source: PowerSource, values: [String: String]?) -> [PmsetChange] {
        let v = values ?? [:]
        if v["powermode"] != nil || (v["lowpowermode"] == nil && v["highpowermode"] == nil) {
            return [PmsetChange(source: source, key: "powermode", value: "\(mode.rawValue)")]
        }
        var out = [PmsetChange(source: source, key: "lowpowermode", value: mode == .low ? "1" : "0")]
        if v["highpowermode"] != nil { out.append(PmsetChange(source: source, key: "highpowermode", value: mode == .high ? "1" : "0")) }
        return out
    }

    /// High Power Mode is offered only where macOS lists it.
    /// `pmset -g cap` lists "highpowermode" only on Macs that have it, even where the setting itself is the
    /// shared "powermode" key (current macOS), so "powermode" alone does not mean High Power is available.
    static func highSupported(capabilities: Set<String>) -> Bool {
        capabilities.contains("highpowermode")
    }
}

@MainActor
enum PowerActions {
    /// Confirm → journal → one admin prompt → verify → refresh. The confirmation lists every change and command.
    @discardableResult
    static func confirmAndApply(_ changes: [PmsetChange], title: String, message: String, temporary: Bool = false) async -> PowerApplyResult {
        let store = PowerStore.shared
        let details = changes.map { PowerKeys.describe($0, current: store.value($0.key, $0.source)) }
        let msg = message + "\n\n" + L.s("power.confirm.admin", "macOS asks for an administrator password once. You can undo this later on the card or in Tools > History.")
        guard Confirm.ask(title: title, message: msg, details: details, confirmTitle: L.s("power.confirm.change", "Change")) else { return .cancelled }
        let r = await Pmset.apply(changes, title: title, temporary: temporary)
        if case .failed(let m) = r {
            Confirm.inform(title: L.s("power.apply.failed", "The setting was not changed"), message: m)
        }
        await store.refresh()
        return r
    }

    /// Reverts several pmset records with one admin prompt.
    static func undo(_ records: [ChangeRecord]) async {
        guard !records.isEmpty else { return }
        let titles = records.map(\.title)
        guard Confirm.ask(title: L.s("power.undo.title", "Put the original settings back?"),
                          message: L.s("power.undo.message", "These changes made by Mac Checkup will be undone:"),
                          details: Array(Set(titles)).sorted(), confirmTitle: L.s("power.undo.confirm", "Undo")) else { return }
        let pmsetRecs = records.filter { $0.kind == Pmset.journalKind }
        if let script = Pmset.revertScript(for: pmsetRecs) {
            let r = await PowerEnvironment.shell.runAdmin(script: script, prompt: L.s("power.admin.prompt", "Mac Checkup wants to change energy settings."))
            if !r.cancelledByUser {
                let after = await Pmset.read()
                let restored = Pmset.restoredRecords(pmsetRecs, settings: after)
                for rec in restored {
                    ChangeJournal.shared.forget(key: rec.key)
                    ActivityLog.shared.add(tool: rec.title, note: L.s("core.journal.reverted", "Put back to the original value"), kind: .info)
                }
                if restored.count < pmsetRecs.count {
                    let left = pmsetRecs.filter { r in !restored.contains { $0.key == r.key } }.map(\.title)
                    Confirm.inform(title: L.s("power.undo.partial", "Some settings could not be put back"),
                                   message: L.s("power.undo.partialText", "macOS did not accept these values. They stay listed so you can try again:") + "\n" + Array(Set(left)).sorted().joined(separator: "\n"))
                }
            }
        }
        for rec in records where rec.kind != Pmset.journalKind { _ = await ChangeJournal.shared.revert(rec.id) }
        await PowerStore.shared.refresh()
    }

    static func quit(pid: Int32, name: String) async {
        guard let app = NSRunningApplication(processIdentifier: pid) else {
            Confirm.inform(title: L.s("power.quit.notApp", "{0} cannot be quit from here", name),
                           message: L.s("power.quit.notAppText", "It is a background process, not an app with a window. Quit it from the app that started it, or restart the Mac."))
            return
        }
        guard Confirm.ask(title: L.s("power.quit.title", "Quit {0}?", name),
                          message: L.s("power.quit.message", "Unsaved work in it may be lost. The app can be opened again at any time."),
                          confirmTitle: L.s("power.action.quit", "Quit app"), destructive: true) else { return }
        app.terminate()
        ActivityLog.shared.add(tool: L.s("power.quit.title", "Quit {0}?", name), note: "pid \(pid)", kind: .info)
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        await PowerStore.shared.refresh()
    }

    static func open(pid: Int32) {
        NSRunningApplication(processIdentifier: pid)?.activate()
    }

    static func restart() async {
        guard Confirm.ask(title: L.s("power.restart.title", "Restart the Mac now?"),
                          message: L.s("power.restart.message", "Save your work first. Apps that have unsaved documents may ask before closing."),
                          confirmTitle: L.s("power.action.restart", "Restart now"), destructive: true) else { return }
        let r = await CommandRunner.runAppleScript("tell application \"System Events\" to restart")
        if !r.ok {
            Confirm.inform(title: L.s("power.restart.failed", "The restart was not started"),
                           message: L.s("power.restart.failedText", "macOS did not allow Mac Checkup to control System Events. Allow it in Privacy & Security > Automation, or restart from the Apple menu."))
        }
    }

    static func sleepNow() async {
        guard Confirm.ask(title: L.s("power.sleepnow.title", "Put the Mac to sleep now?"),
                          message: L.s("power.sleepnow.message", "Running downloads and calls are paused until it wakes."),
                          confirmTitle: L.s("power.action.sleepNow", "Sleep now")) else { return }
        _ = await PowerEnvironment.shell.run(Pmset.path, ["sleepnow"], timeout: 10)
    }

    static func cancel(_ e: ScheduledEvent) async {
        guard let args = PowerJournal.cancelArguments(e) else { return }
        guard Confirm.ask(title: L.s("power.sched.cancelAsk", "Cancel this scheduled wake?"),
                          message: L.s("power.sched.cancelText", "{0} will no longer wake the Mac at that time. The app that set it may schedule a new one later.", e.owner ?? e.type),
                          details: [CommandRunner.shellCommand(Pmset.path, args)], confirmTitle: L.s("power.action.cancelWake", "Cancel")) else { return }
        let r = await PowerJournal.cancel(e)
        if case .failed(let m) = r { Confirm.inform(title: L.s("power.apply.failed", "The setting was not changed"), message: m) }
        await PowerStore.shared.refresh()
    }

    /// Runs a Power Check fix. Every variant confirms first.
    @discardableResult
    static func perform(_ fix: PowerFix, title: String) async -> Bool {
        switch fix {
        case .pmset(let changes):
            return await confirmAndApply(changes, title: title, message: L.s("power.fix.message", "This changes the following energy settings:")) == .applied
        case .quitApp(let pid, let name):
            await quit(pid: pid, name: name); return NSRunningApplication(processIdentifier: pid) == nil
        case .cancelSchedule(let e):
            await cancel(e); return true
        case .restart:
            await restart(); return false
        case .openURL(let u):
            SettingsPane.open(u); return true
        }
    }
}

/// "Undo" link shown on a card when Mac Checkup changed one of its settings.
struct UndoLink: View {
    let keys: [String]
    @ObservedObject private var journal = ChangeJournal.shared
    init(prefixes: [String]) { self.keys = prefixes }

    var body: some View {
        let recs = journal.records(module: PowerModule.id).filter { r in keys.contains { r.key.hasPrefix($0) } }
        if !recs.isEmpty {
            HStack(spacing: 6) {
                Image(systemName: "arrow.uturn.backward.circle").foregroundStyle(.secondary)
                Text(L.s("power.undo.changed", "Changed by Mac Checkup ({0})", recs.count)).font(.caption).foregroundStyle(.secondary)
                Button(L.s("power.undo.confirm", "Undo")) { Task { await PowerActions.undo(recs) } }
                    .buttonStyle(.accentLink).font(.caption)
            }
            .help(recs.map { "\($0.title): \($0.original.stringValue ?? "?") → \($0.applied.stringValue ?? "?")" }.joined(separator: "\n"))
        }
    }
}
