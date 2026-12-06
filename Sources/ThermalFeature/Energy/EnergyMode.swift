import Foundation
import AppKit
import CheckupCore

/// Energy mode is the Apple silicon analog of SMD Win's Turbo Boost switch: the chip manages its own speed;
/// Low Power Mode makes it run cooler and quieter, High Power Mode (on some Macs) lets it run faster and louder.
public enum EnergyModeValue: Int, Codable, CaseIterable, Sendable {
    case automatic = 0, lowPower = 1, highPower = 2

    var label: String {
        switch self {
        case .automatic: L.s("thermal.energy.automatic", "Automatic")
        case .lowPower: L.s("thermal.energy.low", "Low Power")
        case .highPower: L.s("thermal.energy.high", "High Power")
        }
    }
}

public enum EnergyMode {
    public static let journalKind = "thermal-stress.energy-mode"
    static let sources = ["AC Power", "Battery Power"]

    static func journalKey(source: String) -> String {
        "thermal-stress.energy-mode." + (source == "Battery Power" ? "battery" : "ac")
    }
    /// pmset flag for one power source.
    static func flag(source: String) -> String { source == "Battery Power" ? "-b" : "-c" }

    /// Pure parser of `pmset -g custom`: "AC Power"/"Battery Power" → mode. `powermode` wins over `lowpowermode`.
    public static func parse(pmsetCustom text: String) -> [String: EnergyModeValue] {
        var result: [String: EnergyModeValue] = [:]
        var section: String?
        var lowPower: [String: Int] = [:]
        var powerMode: [String: Int] = [:]
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasSuffix(":") && !raw.hasPrefix(" ") {
                let name = String(line.dropLast())
                section = sources.contains(name) ? name : nil
                continue
            }
            guard let s = section else { continue }
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard parts.count >= 2, let v = Int(parts[1]) else { continue }
            if parts[0] == "lowpowermode" { lowPower[s] = v }
            if parts[0] == "powermode" { powerMode[s] = v }
        }
        for s in sources {
            if let p = powerMode[s] { result[s] = EnergyModeValue(rawValue: p) ?? .automatic }
            else if let l = lowPower[s] { result[s] = l == 1 ? .lowPower : .automatic }
        }
        return result
    }

    /// Pure: does `pmset -g cap` list a High Power capable key?
    static func parseSupportsHighPower(cap text: String) -> Bool {
        text.lowercased().contains("highpowermode") || text.components(separatedBy: .newlines).contains { $0.trimmingCharacters(in: .whitespaces) == "powermode" }
    }

    /// Pure: does this Mac use `powermode` (vs the older `lowpowermode` key)?
    static func usesPowerModeKey(custom text: String) -> Bool {
        text.contains(" powermode") || text.contains("\tpowermode")
    }

    public static func current() async -> [String: EnergyModeValue] {
        parse(pmsetCustom: await customText())
    }

    static func customText() async -> String {
        await CommandRunner.run("/usr/bin/pmset", ["-g", "custom"], timeout: 5).stdout
    }

    public static func supportsHighPower() async -> Bool {
        parseSupportsHighPower(cap: await CommandRunner.run("/usr/bin/pmset", ["-g", "cap"], timeout: 5).stdout)
    }

    /// Exact command used to set a mode (shown in the confirmation).
    static func command(_ mode: EnergyModeValue, source: String, usesPowerMode: Bool) -> String {
        if usesPowerMode {
            return CommandRunner.shellCommand("/usr/bin/pmset", [flag(source: source), "powermode", String(mode.rawValue)])
        }
        return CommandRunner.shellCommand("/usr/bin/pmset", [flag(source: source), "lowpowermode", mode == .lowPower ? "1" : "0"])
    }

    /// Records the original value in the journal, applies with one admin prompt, verifies by reading back.
    /// Returns false when cancelled or when the value did not change.
    public static func set(_ mode: EnergyModeValue, source: String, temporary: Bool) async -> Bool {
        let text = await customText()
        let before = parse(pmsetCustom: text)
        let original = before[source] ?? .automatic
        guard original != mode else { return true }
        let cmd = command(mode, source: source, usesPowerMode: usesPowerModeKey(custom: text))
        let key = journalKey(source: source)
        let title = L.s("thermal.energy.journal", "Energy mode ({0}): {1}", sourceLabel(source), mode.label)
        await MainActor.run {
            _ = ChangeJournal.shared.record(ChangeRecord(key: key, module: ThermalModule.id, kind: journalKind, title: title, detail: cmd,
                                                         original: .object(["source": .string(source), "mode": .number(Double(original.rawValue))]),
                                                         applied: .object(["source": .string(source), "mode": .number(Double(mode.rawValue))]),
                                                         temporary: temporary, needsAdmin: true))
        }
        let r = await CommandRunner.runAdmin(script: cmd, prompt: L.s("thermal.energy.prompt", "Mac Checkup wants to change the energy mode."))
        let after = await current()[source]
        let ok = after == mode
        await MainActor.run {
            if !ok {
                // Nothing changed: drop the record unless an earlier change is still active.
                if let rec = ChangeJournal.shared.record(forKey: key), rec.applied["mode"]?.doubleValue == Double(mode.rawValue),
                   before[source] == EnergyModeValue(rawValue: Int(rec.original["mode"]?.doubleValue ?? -1)) {
                    ChangeJournal.shared.forget(key: key)
                }
            } else if let rec = ChangeJournal.shared.record(forKey: key),
                      Int(rec.original["mode"]?.doubleValue ?? -1) == mode.rawValue {
                // Back at the original value: nothing left to revert.
                ChangeJournal.shared.forget(key: key)
            } else if !temporary, let rec = ChangeJournal.shared.record(forKey: key), rec.temporary {
                // A permanent choice replaces a temporary one: keep the record for Undo, but not auto-restore.
                ChangeJournal.shared.forget(key: key)
                var p = rec; p.temporary = false; p.applied = .object(["source": .string(source), "mode": .number(Double(mode.rawValue))])
                _ = ChangeJournal.shared.record(p)
            }
            if !r.cancelledByUser {
                ActivityLog.shared.add(tool: L.s("thermal.energy.tool", "Energy mode"), note: title, kind: ok ? .ok : .warn)
            }
        }
        return ok
    }

    /// Reverter registered in onLaunch: sets the original mode back.
    static func revert(_ record: ChangeRecord) async -> Bool {
        guard let source = record.original["source"]?.stringValue,
              let raw = record.original["mode"]?.doubleValue, let mode = EnergyModeValue(rawValue: Int(raw)) else { return false }
        let text = await customText()
        if parse(pmsetCustom: text)[source] == mode { return true }
        let cmd = command(mode, source: source, usesPowerMode: usesPowerModeKey(custom: text))
        _ = await CommandRunner.runAdmin(script: cmd, prompt: L.s("thermal.energy.prompt.restore", "Mac Checkup wants to restore the previous energy mode."))
        let ok = await current()[source] == mode
        if ok {
            await MainActor.run {
                ActivityLog.shared.add(tool: L.s("thermal.energy.tool", "Energy mode"),
                                       note: L.s("thermal.energy.restored", "Restored {0} for {1}", mode.label, sourceLabel(source)))
            }
        }
        return ok
    }

    static func sourceLabel(_ source: String) -> String {
        source == "Battery Power" ? L.s("thermal.energy.battery", "On battery") : L.s("thermal.energy.adapter", "On power adapter")
    }
}

/// Page-side state of the energy-mode control.
@MainActor
final class EnergyModeStore: ObservableObject {
    static let shared = EnergyModeStore()
    @Published private(set) var modes: [String: EnergyModeValue] = [:]
    @Published private(set) var supportsHighPower = false
    @Published private(set) var loaded = false
    @Published private(set) var busy = false
    @Published private(set) var lastFailed = false
    /// Sources changed "only for this test".
    private var forTest: Set<String> = []

    var hasBattery: Bool { MachineInfo.current.hasBattery }
    var sources: [String] { hasBattery ? ["AC Power", "Battery Power"] : ["AC Power"] }

    private var usesPowerModeKey = true

    func load() async {
        let text = await EnergyMode.customText()
        let hp = await EnergyMode.supportsHighPower()
        modes = EnergyMode.parse(pmsetCustom: text)
        usesPowerModeKey = EnergyMode.usesPowerModeKey(custom: text)
        supportsHighPower = hp; loaded = true
    }

    func isTemporary(_ source: String) -> Bool {
        ChangeJournal.shared.record(forKey: EnergyMode.journalKey(source: source))?.temporary ?? false
    }
    func hasRecord(_ source: String) -> Bool { ChangeJournal.shared.record(forKey: EnergyMode.journalKey(source: source)) != nil }

    enum Duration { case whileOpen, permanent, thisTest }

    /// Confirms, asks how long the change should stay, applies.
    func change(_ mode: EnergyModeValue, source: String) {
        let cmd = EnergyMode.command(mode, source: source, usesPowerMode: usesPowerModeKey)
        let alert = NSAlert()
        alert.messageText = L.s("thermal.energy.confirm.title", "Change the energy mode to {0}?", mode.label)
        alert.informativeText = L.s("thermal.energy.confirm.text", "{0}. macOS asks for an administrator password. How long should this setting stay?\n\nOnly while open: the previous mode comes back when Mac Checkup quits.\nPermanent: it stays after Mac Checkup quits.", EnergyMode.sourceLabel(source)) + "\n\n" + cmd
        alert.addButton(withTitle: L.s("thermal.energy.keep.session", "Only while open"))
        alert.addButton(withTitle: L.s("thermal.energy.keep.permanent", "Permanent"))
        if StressController.shared.isRunning { alert.addButton(withTitle: L.s("thermal.energy.keep.test", "Only for this test")) }
        alert.addButton(withTitle: L.s("core.cancel", "Cancel"))
        let resp = alert.runModal()
        let duration: Duration
        switch resp {
        case .alertFirstButtonReturn: duration = .whileOpen
        case .alertSecondButtonReturn: duration = .permanent
        case .alertThirdButtonReturn where StressController.shared.isRunning: duration = .thisTest
        default: return
        }
        busy = true
        Task {
            let ok = await EnergyMode.set(mode, source: source, temporary: duration != .permanent)
            if ok && duration == .thisTest { forTest.insert(source) }
            lastFailed = !ok
            await load()
            busy = false
        }
    }

    /// Restores sources changed "only for this test".
    func testEnded() {
        let list = forTest
        forTest = []
        for source in list {
            guard let rec = ChangeJournal.shared.record(forKey: EnergyMode.journalKey(source: source)) else { continue }
            Task {
                _ = await ChangeJournal.shared.revert(rec.id)
                await load()
            }
        }
    }

    func undo(_ source: String) {
        guard let rec = ChangeJournal.shared.record(forKey: EnergyMode.journalKey(source: source)) else { return }
        busy = true
        Task {
            _ = await ChangeJournal.shared.revert(rec.id)
            await load()
            busy = false
        }
    }
}
