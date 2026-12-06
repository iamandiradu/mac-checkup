import Foundation
import CheckupCore

/// "Full power for the test": temporarily turns Low Power Mode off (or High Power Mode on, on Macs that have it) with
/// one admin `pmset` call, journals the original values per power source and puts them back after the run, on cancel,
/// at quit and at the next launch after a crash. The closest Apple silicon analog of SMD Win's "Turbo for the test".
enum EnergyMode {
    static let kind = "benchmark-memory.energy-mode"
    static let journalKey = "benchmark-memory.energy-mode"
    static let pmset = "/usr/bin/pmset"

    struct Plan: Equatable, Sendable {
        /// pmset key ("powermode" or "lowpowermode").
        var key: String
        /// Value set for the test (powermode 2 = High Power, 0 = automatic; lowpowermode 0 = off).
        var target: Int
        /// Original value per source flag ("-c" charger, "-b" battery).
        var original: [String: Int]
        var highPower: Bool
    }

    /// Capability names from `pmset -g cap`. Pure.
    static func parseCapabilities(_ text: String) -> Set<String> {
        var out = Set<String>()
        for line in text.split(separator: "\n") where line.hasPrefix(" ") || line.hasPrefix("\t") {
            let t = line.trimmingCharacters(in: .whitespaces)
            if !t.isEmpty, !t.contains(" ") { out.insert(t) }
        }
        return out
    }

    /// Per-source settings from `pmset -g custom` ("Battery Power:" / "AC Power:" blocks). Pure.
    static func parseCustom(_ text: String) -> [String: [String: String]] {
        var out: [String: [String: String]] = [:]
        var current: String?
        for raw in text.split(separator: "\n") {
            let line = String(raw)
            if !line.hasPrefix(" ") && line.hasSuffix(":") {
                if line.hasPrefix("AC Power") { current = "-c" }
                else if line.hasPrefix("Battery Power") { current = "-b" }
                else if line.hasPrefix("UPS Power") { current = "-u" }
                else { current = nil }
                continue
            }
            guard let src = current else { continue }
            let parts = line.trimmingCharacters(in: .whitespaces).split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
            if parts.count == 2 { out[src, default: [:]][String(parts[0])] = parts[1].trimmingCharacters(in: .whitespaces) }
        }
        return out
    }

    /// What the switch would do on this Mac. nil = nothing to raise (already at full power, or not supported). Pure.
    static func plan(capabilities: Set<String>, custom: [String: [String: String]], lowPowerOn: Bool) -> Plan? {
        let key = custom.values.contains { $0["powermode"] != nil } ? "powermode" : (custom.values.contains { $0["lowpowermode"] != nil } ? "lowpowermode" : nil)
        guard let key else { return nil }
        var original: [String: Int] = [:]
        for (src, kv) in custom where src != "-u" { if let v = kv[key].flatMap({ Int($0) }) { original[src] = v } }
        guard !original.isEmpty else { return nil }
        if capabilities.contains("highpowermode") && key == "powermode" {
            guard original.values.contains(where: { $0 != 2 }) else { return nil }
            return Plan(key: key, target: 2, original: original, highPower: true)
        }
        guard lowPowerOn || original.values.contains(where: { $0 == 1 }) else { return nil }
        return Plan(key: key, target: 0, original: original, highPower: false)
    }

    /// Shell script that applies the plan to every source (one admin prompt).
    static func applyScript(_ p: Plan) -> String {
        CommandRunner.shellCommand(pmset, ["-a", p.key, String(p.target)])
    }

    /// Shell script that restores the original per-source values.
    static func revertScript(key: String, original: [String: Int]) -> String {
        original.keys.sorted().map { CommandRunner.shellCommand(pmset, [$0, key, String(original[$0]!)]) }.joined(separator: " && ")
    }

    static func readPlan() async -> Plan? {
        let cap = await CommandRunner.run(pmset, ["-g", "cap"], timeout: 10)
        let custom = await CommandRunner.run(pmset, ["-g", "custom"], timeout: 10)
        guard cap.ok, custom.ok else { return nil }
        return plan(capabilities: parseCapabilities(cap.stdout), custom: parseCustom(custom.stdout),
                    lowPowerOn: ProcessInfo.processInfo.isLowPowerModeEnabled)
    }

    /// Current values per source for a key.
    static func readValues(key: String) async -> [String: Int] {
        let r = await CommandRunner.run(pmset, ["-g", "custom"], timeout: 10)
        var out: [String: Int] = [:]
        for (src, kv) in parseCustom(r.stdout) where src != "-u" { if let v = kv[key].flatMap({ Int($0) }) { out[src] = v } }
        return out
    }

    /// Confirm → journal → apply → verify → log. Returns true when the mode was raised.
    @MainActor
    static func raise(_ p: Plan) async -> Bool {
        let what = p.highPower
            ? L.s("bench.energy.confirm.high", "High Power Mode will be turned on for the benchmark and put back to how it is now when the test ends.")
            : L.s("bench.energy.confirm.low", "Low Power Mode will be turned off for the benchmark and put back on when the test ends.")
        guard Confirm.ask(title: L.s("bench.energy.confirm.title", "Full power for the test?"),
                          message: what + " " + L.s("bench.energy.confirm.admin", "macOS asks for an administrator password once now and once to put it back."),
                          details: [applyScript(p)],
                          confirmTitle: L.s("bench.energy.confirm.button", "Change for the test")) else { return false }
        var originalObj: [String: JSONValue] = [:]
        for (k, v) in p.original { originalObj[k] = .number(Double(v)) }
        _ = ChangeJournal.shared.record(ChangeRecord(
            key: journalKey, module: BenchmarkMemoryModule.id, kind: kind,
            title: L.s("bench.energy.journal", "Energy mode for the benchmark"),
            detail: "pmset \(p.key) → \(p.target)",
            original: .object(["key": .string(p.key), "values": .object(originalObj)]),
            applied: .number(Double(p.target)), temporary: true, needsAdmin: true))
        let r = await CommandRunner.runAdmin(script: applyScript(p), prompt: L.s("bench.energy.prompt", "Mac Checkup wants to change the energy mode for the benchmark."))
        let now = await readValues(key: p.key)
        let applied = !now.isEmpty && now.values.allSatisfy { $0 == p.target }
        if !applied {
            ChangeJournal.shared.forget(key: journalKey)
            if !r.cancelledByUser {
                Confirm.inform(title: L.s("bench.energy.failed", "The energy mode could not be changed"),
                               message: L.s("bench.energy.failed.detail", "The benchmark runs anyway; the result notes the energy mode.") + (r.stderr.isEmpty ? "" : "\n\n" + r.stderr))
            }
            return false
        }
        ActivityLog.shared.add(tool: L.s("bench.energy.journal", "Energy mode for the benchmark"), note: "pmset \(p.key) \(p.target)", kind: .ok)
        return true
    }

    /// Original values from a journal record.
    static func original(from record: ChangeRecord) -> (key: String, values: [String: Int])? {
        guard let key = record.original["key"]?.stringValue, let vals = record.original["values"]?.objectValue else { return nil }
        var out: [String: Int] = [:]
        for (k, v) in vals where k == "-c" || k == "-b" { if let d = v.doubleValue { out[k] = Int(d) } }
        guard ["powermode", "lowpowermode"].contains(key), !out.isEmpty else { return nil }
        return (key, out)
    }

    /// Reverter registered with the journal (one admin prompt). Forgets the record when the values are back.
    static func revert(_ record: ChangeRecord) async -> Bool {
        guard let o = original(from: record) else { return false }
        let r = await CommandRunner.runAdmin(script: revertScript(key: o.key, original: o.values),
                                             prompt: L.s("bench.energy.promptRevert", "Mac Checkup wants to put the energy mode back to how it was before the benchmark."))
        let now = await readValues(key: o.key)
        let ok = now == o.values || (r.ok && !now.isEmpty)
        if ok {
            await MainActor.run {
                ChangeJournal.shared.forget(key: journalKey)
                ActivityLog.shared.add(tool: L.s("bench.energy.journal", "Energy mode for the benchmark"), note: L.s("bench.energy.restored", "Put back"), kind: .ok)
            }
        }
        return ok
    }

    /// Synchronous restore at quit (osascript admin prompt; blocks the quitting main thread briefly).
    static func revertAtQuit() {
        guard let rec = ChangeJournal.shared.record(forKey: journalKey), let o = original(from: rec) else { return }
        let source = "do shell script \(CommandRunner.appleScriptQuote(revertScript(key: o.key, original: o.values))) with administrator privileges"
        let r = CommandRunner.runSync("/usr/bin/osascript", ["-e", source], timeout: 120)
        if r.ok { ChangeJournal.shared.forget(key: journalKey) }
    }
}
