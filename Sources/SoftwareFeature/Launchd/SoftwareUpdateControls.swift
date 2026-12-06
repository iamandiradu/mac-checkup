import Foundation
import AppKit
import CheckupCore

/// Current automatic-update configuration (the "Windows Update blocking" analog).
struct UpdateSettingsState: Equatable, Sendable {
    /// Keys of /Library/Preferences/com.apple.SoftwareUpdate this control manages. nil = key absent (macOS default).
    var values: [String: Bool] = [:]
    var appStoreAutoUpdate: Bool?
    var scheduleOn: Bool?
    var managed = false
    var ddmEnforced = false
    var pendingProducts: [String] = []
    var majorUpgradeOffered: String?

    static let systemKeys = ["AutomaticCheckEnabled", "AutomaticDownload", "AutomaticallyInstallMacOSUpdates"]
    static let securityKeys = ["ConfigDataInstall", "CriticalUpdateInstall"]

    /// macOS defaults when a key is absent: checking and downloading on, installing off, security on.
    static func effective(_ key: String, _ v: Bool?) -> Bool {
        if let v { return v }
        return key != "AutomaticallyInstallMacOSUpdates"
    }

    /// "On" means macOS checks for updates by itself.
    var automaticOn: Bool {
        (scheduleOn ?? Self.effective("AutomaticCheckEnabled", values["AutomaticCheckEnabled"]))
            || Self.effective("AutomaticDownload", values["AutomaticDownload"])
    }
    var securityOn: Bool { Self.securityKeys.allSatisfy { Self.effective($0, values[$0]) } }
    var isReadOnly: Bool { managed || ddmEnforced }
}

enum UpdateControl {
    static let prefsPath = "/Library/Preferences/com.apple.SoftwareUpdate"
    static let commercePath = "/Library/Preferences/com.apple.commerce"
    static let stateFolder = "/Library/Application Support/Mac Checkup"
    static var originalStatePath: String { stateFolder + "/software-update-original.json" }
    static var restoreScriptPath: String { stateFolder + "/restore-macos-updates.command" }
    static let journalKey = "software.updates.automatic"
    static let kind = "software.defaults"

    /// Pure: interprets the SoftwareUpdate preferences dictionary.
    static func parse(prefs: [String: Any], commerce: [String: Any], scheduleText: String, profilesText: String, currentMajor: Int) -> UpdateSettingsState {
        var s = UpdateSettingsState()
        for k in UpdateSettingsState.systemKeys + UpdateSettingsState.securityKeys {
            if let b = prefs[k] as? Bool { s.values[k] = b } else if let n = prefs[k] as? NSNumber { s.values[k] = n.boolValue }
        }
        s.appStoreAutoUpdate = (commerce["AutoUpdate"] as? NSNumber)?.boolValue
        s.scheduleOn = parseSchedule(scheduleText)
        s.managed = parseMDMEnrolled(profilesText)
        s.ddmEnforced = prefs.keys.contains { $0.hasPrefix("DDMPastDue") || $0.hasPrefix("DDMEnforced") || $0 == "DDMPersistedErrorKey" }
        s.pendingProducts = (prefs["AutoInstallProductKeys"] as? [String]) ?? []
        if let offers = prefs["FirstOfferDateDictionary"] as? [String: Any] {
            s.majorUpgradeOffered = majorOffer(in: Array(offers.keys), currentMajor: currentMajor)
        }
        return s
    }

    /// Pure: "Automatic checking for updates is turned on|off".
    static func parseSchedule(_ text: String) -> Bool? {
        let t = text.lowercased()
        if t.contains("turned on") { return true }
        if t.contains("turned off") { return false }
        return nil
    }

    /// Pure: `profiles status -type enrollment` → "MDM enrollment: Yes".
    static func parseMDMEnrolled(_ text: String) -> Bool {
        for line in text.split(separator: "\n") where line.lowercased().hasPrefix("mdm enrollment:") {
            return line.lowercased().contains("yes")
        }
        return false
    }

    /// Pure: newest offered major version above the running one ("MSU_UPDATE_26A428_patch_27.0_major" → "27.0").
    static func majorOffer(in keys: [String], currentMajor: Int) -> String? {
        var best: String?
        for k in keys where k.hasSuffix("_major") {
            let parts = k.split(separator: "_")
            guard parts.count >= 2 else { continue }
            let version = String(parts[parts.count - 2])
            if let major = Int(version.split(separator: ".").first ?? ""), major > currentMajor { best = version }
        }
        return best
    }

    static func read() async -> UpdateSettingsState {
        let prefs = (NSDictionary(contentsOfFile: prefsPath + ".plist") as? [String: Any]) ?? [:]
        let commerce = (NSDictionary(contentsOfFile: commercePath + ".plist") as? [String: Any]) ?? [:]
        async let sched = CommandRunner.run("/usr/sbin/softwareupdate", ["--schedule"], timeout: 20)
        async let prof = CommandRunner.run("/usr/bin/profiles", ["status", "-type", "enrollment"], timeout: 15)
        let (sr, pr) = await (sched, prof)
        var s = parse(prefs: prefs, commerce: commerce, scheduleText: sr.stdout + sr.stderr, profilesText: pr.stdout,
                      currentMajor: ProcessInfo.processInfo.operatingSystemVersion.majorVersion)
        if CFPreferencesAppValueIsForced("AutomaticDownload" as CFString, "com.apple.SoftwareUpdate" as CFString) { s.managed = true }
        return s
    }

    /// Original values to save once (nil = the key was absent).
    static func snapshot(_ s: UpdateSettingsState) -> [String: Bool?] {
        var d: [String: Bool?] = [:]
        for k in UpdateSettingsState.systemKeys + UpdateSettingsState.securityKeys { d[k] = s.values[k] }
        d["commerce.AutoUpdate"] = s.appStoreAutoUpdate
        d["schedule"] = s.scheduleOn
        return d
    }

    /// Pure: shell lines that set one preference key, or delete it when the original was absent.
    static func setLines(_ values: [String: Bool?]) -> [String] {
        var lines: [String] = []
        for k in values.keys.sorted() {
            let v = values[k] ?? nil
            if k == "schedule" {
                if let v { lines.append(CommandRunner.shellCommand("/usr/sbin/softwareupdate", ["--schedule", v ? "on" : "off"])) }
                continue
            }
            let (domain, key) = k.hasPrefix("commerce.") ? (commercePath, String(k.dropFirst("commerce.".count))) : (prefsPath, k)
            if let v {
                lines.append(CommandRunner.shellCommand("/usr/bin/defaults", ["write", domain, key, "-bool", v ? "true" : "false"]))
            } else {
                lines.append("(" + CommandRunner.shellCommand("/usr/bin/defaults", ["delete", domain, key]) + " 2>/dev/null || true)")
            }
        }
        return lines
    }

    /// Values applied when automatic updates are turned off.
    static func offValues(includeSecurity: Bool) -> [String: Bool?] {
        var d: [String: Bool?] = ["AutomaticCheckEnabled": false, "AutomaticDownload": false,
                                  "AutomaticallyInstallMacOSUpdates": false, "commerce.AutoUpdate": false, "schedule": false]
        if includeSecurity { d["ConfigDataInstall"] = false; d["CriticalUpdateInstall"] = false }
        return d
    }

    /// Pure: standalone restore script (works without the app; asks for the admin password through sudo).
    static func restoreScript(original: [String: Bool?]) -> String {
        var s = "#!/bin/bash\n"
        s += "# Restores the macOS automatic update settings saved by Mac Checkup before it turned them off.\n"
        s += "# Double-click it in Finder; Terminal asks for your administrator password.\n"
        s += "set -e\n"
        s += "echo \"Restoring macOS automatic update settings...\"\n"
        s += setLines(original).map { "sudo /bin/sh -c " + CommandRunner.shellQuote($0) }.joined(separator: "\n") + "\n"
        s += "echo \"Done. Automatic update settings are back to how they were.\"\n"
        return s
    }

    static func encodeOriginal(_ d: [String: Bool?]) -> String {
        let obj = d.mapValues { $0.map { $0 as Any } ?? NSNull() }
        let data = (try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    static func decodeOriginal(_ v: JSONValue) -> [String: Bool?] {
        var d: [String: Bool?] = [:]
        for (k, x) in v.objectValue ?? [:] { d[k] = x.boolValue }
        return d
    }

    static func originalJSON(_ d: [String: Bool?]) -> JSONValue {
        .object(d.mapValues { $0.map(JSONValue.bool) ?? .null })
    }

    /// Pure: the ONE admin script that turns automatic updates off: saves the originals once (never overwrites),
    /// writes the restore script next to them, then applies every key.
    static func offScript(original: [String: Bool?], includeSecurity: Bool) -> String {
        var lines = [CommandRunner.shellCommand("/bin/mkdir", ["-p", stateFolder])]
        let json = encodeOriginal(original)
        lines.append("[ -f \(CommandRunner.shellQuote(originalStatePath)) ] || /usr/bin/printf '%s' \(CommandRunner.shellQuote(json)) > \(CommandRunner.shellQuote(originalStatePath))")
        lines.append("/usr/bin/printf '%s' \(CommandRunner.shellQuote(restoreScript(original: original))) > \(CommandRunner.shellQuote(restoreScriptPath))")
        lines.append(CommandRunner.shellCommand("/bin/chmod", ["755", restoreScriptPath]))
        lines += setLines(offValues(includeSecurity: includeSecurity))
        return lines.joined(separator: " && ")
    }

    static func onScript(original: [String: Bool?]) -> String {
        (setLines(original) + ["/bin/rm -f \(CommandRunner.shellQuote(originalStatePath))"]).joined(separator: " && ")
    }

    /// Turns automatic updates off (journal first, one admin prompt, read back).
    @MainActor
    static func turnOff(current: UpdateSettingsState, includeSecurity: Bool, runner: SoftCommandRunning = SystemCommandRunner(),
                        journal: ChangeJournal = .shared) async -> ChangeOutcome {
        if current.isReadOnly { return .refused(L.s("soft.upd.managed", "Updates are managed by your organisation.")) }
        let saved = journal.record(forKey: journalKey).map { decodeOriginal($0.original) } ?? snapshot(current)
        let hadRecord = journal.record(forKey: journalKey) != nil
        journal.record(ChangeRecord(key: journalKey, module: SoftwareModule.id, kind: kind,
                                    title: L.s("soft.upd.change.off", "Turned off automatic macOS updates"),
                                    detail: setLines(offValues(includeSecurity: includeSecurity)).joined(separator: "\n"),
                                    original: originalJSON(saved), applied: originalJSON(offValues(includeSecurity: includeSecurity)),
                                    needsAdmin: true))
        let r = await runner.runAdmin(script: offScript(original: saved, includeSecurity: includeSecurity),
                                      prompt: L.s("soft.upd.prompt", "Mac Checkup wants to change the automatic update settings."))
        if r.cancelledByUser { if !hadRecord { journal.forget(key: journalKey) }; return .cancelled }
        guard r.ok else { if !hadRecord { journal.forget(key: journalKey) }; return .failed(ServiceController.errorText(r)) }
        // Read back: automatic checking must now report "off".
        let check = await runner.run("/usr/sbin/softwareupdate", ["--schedule"], timeout: 20)
        if parseSchedule(check.stdout + check.stderr) == true {
            return .failed(L.s("soft.bg.verifyFailed", "The change did not take effect."))
        }
        ActivityLog.shared.add(tool: L.s("soft.upd.tool", "macOS updates"), note: L.s("soft.upd.change.off", "Turned off automatic macOS updates"))
        return .done
    }

    /// Restores exactly the saved values.
    @MainActor
    static func turnOn(runner: SoftCommandRunning = SystemCommandRunner(), journal: ChangeJournal = .shared) async -> ChangeOutcome {
        guard let rec = journal.record(forKey: journalKey) else {
            // No saved state: switch the defaults back on.
            let d: [String: Bool?] = ["AutomaticCheckEnabled": true, "AutomaticDownload": true, "commerce.AutoUpdate": true, "schedule": true]
            let r = await runner.runAdmin(script: setLines(d).joined(separator: " && "), prompt: L.s("soft.upd.prompt", "Mac Checkup wants to change the automatic update settings."))
            return r.cancelledByUser ? .cancelled : (r.ok ? .done : .failed(ServiceController.errorText(r)))
        }
        let ok = await revert(rec, runner: runner)
        if ok { journal.forget(key: journalKey) }
        return ok ? .done : .failed(L.s("soft.upd.restoreFailed", "The saved settings could not be restored."))
    }

    static func revert(_ record: ChangeRecord, runner: SoftCommandRunning = SystemCommandRunner()) async -> Bool {
        let r = await runner.runAdmin(script: onScript(original: decodeOriginal(record.original)),
                                      prompt: L.s("soft.upd.prompt", "Mac Checkup wants to change the automatic update settings."))
        return r.ok
    }

    /// Writes the restore script to a user-chosen place ("Save restore script").
    @MainActor
    static func exportRestoreScript(journal: ChangeJournal = .shared, current: UpdateSettingsState) -> URL? {
        let original = journal.record(forKey: journalKey).map { decodeOriginal($0.original) } ?? snapshot(current)
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "restore-macos-updates.command"
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        do {
            try restoreScript(original: original).write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
            return url
        } catch { AppLog.swallowed(error); return nil }
    }
}

// MARK: - Quick switches

enum SpotlightSwitch {
    static let journalKey = "software.spotlight./"
    static let kind = "software.switch"

    /// Pure: `mdutil -s /` → true (enabled) / false (disabled) / nil (unknown).
    static func parseStatus(_ text: String) -> Bool? {
        let t = text.lowercased()
        if t.contains("indexing enabled") { return true }
        if t.contains("indexing disabled") || t.contains("indexing and searching disabled") { return false }
        return nil
    }

    static func read() async -> Bool? {
        let r = await CommandRunner.run("/usr/bin/mdutil", ["-s", "/"], timeout: 15)
        return parseStatus(r.stdout + r.stderr)
    }

    static func command(on: Bool) -> [String] { ["/usr/bin/mdutil", "-i", on ? "on" : "off", "/"] }

    @MainActor
    static func set(_ on: Bool, current: Bool, runner: SoftCommandRunning = SystemCommandRunner(), journal: ChangeJournal = .shared) async -> ChangeOutcome {
        let hadRecord = journal.record(forKey: journalKey) != nil
        let c = command(on: on)
        journal.record(ChangeRecord(key: journalKey, module: SoftwareModule.id, kind: kind,
                                    title: on ? L.s("soft.qs.spotlight.on", "Turned on Spotlight indexing") : L.s("soft.qs.spotlight.off", "Turned off Spotlight indexing"),
                                    detail: CommandRunner.shellCommand(c[0], Array(c.dropFirst())),
                                    original: .object(["switch": .string("spotlight"), "on": .bool(current)]),
                                    applied: .object(["on": .bool(on)]), needsAdmin: true))
        let r = await runner.runAdmin(script: CommandRunner.shellCommand(c[0], Array(c.dropFirst())),
                                      prompt: L.s("soft.qs.prompt", "Mac Checkup wants to change a system setting."))
        if r.cancelledByUser { if !hadRecord { journal.forget(key: journalKey) }; return .cancelled }
        guard r.ok else { if !hadRecord { journal.forget(key: journalKey) }; return .failed(ServiceController.errorText(r)) }
        // Read back the indexing state of the startup volume.
        let check = await runner.run("/usr/bin/mdutil", ["-s", "/"], timeout: 15)
        if let now = parseStatus(check.stdout + check.stderr), now != on {
            if !hadRecord { journal.forget(key: journalKey) }
            return .failed(L.s("soft.bg.verifyFailed", "The change did not take effect."))
        }
        if let orig = journal.record(forKey: journalKey)?.original["on"]?.boolValue, orig == on { journal.forget(key: journalKey) }
        ActivityLog.shared.add(tool: L.s("soft.qs.tool", "Quick switches"), note: on ? L.s("soft.qs.spotlight.on", "Turned on Spotlight indexing") : L.s("soft.qs.spotlight.off", "Turned off Spotlight indexing"))
        return .done
    }

    static func revert(_ record: ChangeRecord, runner: SoftCommandRunning = SystemCommandRunner()) async -> Bool {
        guard let on = record.original["on"]?.boolValue else { return false }
        let c = command(on: on)
        return await runner.runAdmin(script: CommandRunner.shellCommand(c[0], Array(c.dropFirst())),
                                     prompt: L.s("soft.qs.prompt", "Mac Checkup wants to change a system setting.")).ok
    }
}

enum AnalyticsState {
    /// Pure: (share with Apple, share with app developers) from DiagnosticMessagesHistory.plist.
    static func parse(_ d: [String: Any]) -> (apple: Bool?, developers: Bool?) {
        ((d["AutoSubmit"] as? NSNumber)?.boolValue, (d["ThirdPartyDataSubmit"] as? NSNumber)?.boolValue)
    }
    static func read() -> (apple: Bool?, developers: Bool?) {
        let d = (NSDictionary(contentsOfFile: "/Library/Application Support/CrashReporter/DiagnosticMessagesHistory.plist") as? [String: Any]) ?? [:]
        return parse(d)
    }
}
