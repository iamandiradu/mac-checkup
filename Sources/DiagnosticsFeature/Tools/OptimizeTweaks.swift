import Foundation
import CheckupCore

/// A preference value with an explicit type so a revert writes back exactly what was there.
public enum PrefValue: Equatable, Sendable {
    case bool(Bool), int(Int), double(Double), string(String)

    var any: Any {
        switch self { case .bool(let b): return b; case .int(let i): return i; case .double(let d): return d; case .string(let s): return s }
    }

    static func from(_ v: Any?) -> PrefValue? {
        guard let v else { return nil }
        if let n = v as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return .bool(n.boolValue) }
            if CFNumberIsFloatType(n) { return .double(n.doubleValue) }
            return .int(n.intValue)
        }
        if let b = v as? Bool { return .bool(b) }
        if let i = v as? Int { return .int(i) }
        if let d = v as? Double { return .double(d) }
        if let s = v as? String { return .string(s) }
        return nil
    }

    var json: JSONValue {
        switch self {
        case .bool(let b): return .object(["type": .string("bool"), "value": .bool(b)])
        case .int(let i): return .object(["type": .string("int"), "value": .number(Double(i))])
        case .double(let d): return .object(["type": .string("double"), "value": .number(d)])
        case .string(let s): return .object(["type": .string("string"), "value": .string(s)])
        }
    }

    static func from(json: JSONValue?) -> PrefValue? {
        guard let o = json?.objectValue, let t = o["type"]?.stringValue else { return nil }
        switch t {
        case "bool": return o["value"]?.boolValue.map { .bool($0) }
        case "int": return o["value"]?.doubleValue.map { .int(Int($0)) }
        case "double": return o["value"]?.doubleValue.map { .double($0) }
        case "string": return o["value"]?.stringValue.map { .string($0) }
        default: return nil
        }
    }

    /// `defaults write` type flag and value (admin scripts).
    var defaultsArgs: [String] {
        switch self {
        case .bool(let b): return ["-bool", b ? "true" : "false"]
        case .int(let i): return ["-int", String(i)]
        case .double(let d): return ["-float", String(d)]
        case .string(let s): return ["-string", s]
        }
    }
}

/// Reads and writes per-user preferences. The real one uses CFPreferences; tests use `InMemoryPreferences`.
public protocol PreferencesBackend: AnyObject {
    func read(_ domain: String, _ key: String) -> PrefValue?
    func write(_ domain: String, _ key: String, _ value: PrefValue) -> Bool
    func delete(_ domain: String, _ key: String) -> Bool
    func isForced(_ domain: String, _ key: String) -> Bool
}

public final class CFPreferencesBackend: PreferencesBackend {
    public static let shared = CFPreferencesBackend()
    func app(_ domain: String) -> CFString { domain == "NSGlobalDomain" ? kCFPreferencesAnyApplication : domain as CFString }

    public func read(_ domain: String, _ key: String) -> PrefValue? {
        CFPreferencesAppSynchronize(app(domain))
        return PrefValue.from(CFPreferencesCopyAppValue(key as CFString, app(domain)))
    }
    public func write(_ domain: String, _ key: String, _ value: PrefValue) -> Bool {
        CFPreferencesSetAppValue(key as CFString, value.any as CFPropertyList, app(domain))
        // Protected domains (for example com.apple.universalaccess without the right entitlement) refuse to
        // synchronise; the cached value would read back fine, so the sync result decides.
        guard CFPreferencesAppSynchronize(app(domain)) else { return false }
        return read(domain, key) == value
    }
    public func delete(_ domain: String, _ key: String) -> Bool {
        CFPreferencesSetAppValue(key as CFString, nil, app(domain))
        guard CFPreferencesAppSynchronize(app(domain)) else { return false }
        return read(domain, key) == nil
    }
    public func isForced(_ domain: String, _ key: String) -> Bool { CFPreferencesAppValueIsForced(key as CFString, app(domain)) }
}

public final class InMemoryPreferences: PreferencesBackend {
    public var store: [String: PrefValue] = [:]
    public var refuseWrites = Set<String>()
    public init() {}
    public func read(_ domain: String, _ key: String) -> PrefValue? { store["\(domain)|\(key)"] }
    public func write(_ domain: String, _ key: String, _ value: PrefValue) -> Bool {
        if refuseWrites.contains(domain) { return false }
        store["\(domain)|\(key)"] = value; return true
    }
    public func delete(_ domain: String, _ key: String) -> Bool { store.removeValue(forKey: "\(domain)|\(key)"); return true }
    public func isForced(_ domain: String, _ key: String) -> Bool { false }
}

public struct DefaultsSetting: Sendable, Equatable {
    public var domain: String
    public var key: String
    public var value: PrefValue
}

public enum TweakGroup: String, CaseIterable, Sendable {
    case performance, privacy, interface
    var title: String {
        switch self {
        case .performance: return L.s("diag.opt.group.performance", "Performance")
        case .privacy: return L.s("diag.opt.group.privacy", "Privacy")
        case .interface: return L.s("diag.opt.group.interface", "Interface")
        }
    }
}

/// One selectable optimisation. `read` returns the value(s) to save as the original; `revert` restores them exactly.
public struct Tweak: Identifiable {
    public var id: String
    public var title: String
    public var explanation: String
    public var risk: Severity
    public var needsAdmin: Bool
    public var group: TweakGroup = .interface
    /// Agent to restart so the change shows (asked first).
    public var restartAgent: String?
    public var available: Bool = true
    /// Exact list shown in the confirmation.
    public var changes: [String] = []
    public var read: () async -> JSONValue
    public var isApplied: () async -> Bool
    public var apply: () async -> Bool
    public var revert: (JSONValue) async -> Bool
    /// Root-only tweaks expose their shell lines so Apply can batch them into one prompt.
    public var applyScript: String?
    public var revertScript: ((JSONValue) -> String?)?
}

public enum OptimizeTweaks {
    public static let journalKind = "diagnostics-tools.tweak"
    public static func journalKey(_ id: String) -> String { "diagnostics-tools.tweak.\(id)" }

    /// Every tweak for this Mac (texts translated now: build when rendering).
    public static var all: [Tweak] { make(backend: CFPreferencesBackend.shared, includeSystem: true) }

    static func make(backend: PreferencesBackend, includeSystem: Bool) -> [Tweak] {
        let home = NSHomeDirectory()
        var list: [Tweak] = [
            defaults("reduce-motion", .interface, L.s("diag.opt.reduceMotion", "Reduce motion"),
                     L.s("diag.opt.reduceMotion.x", "Replaces sliding and zooming effects with simple fades. Feels faster on any Mac."),
                     [DefaultsSetting(domain: "com.apple.universalaccess", key: "reduceMotion", value: .bool(true))], backend: backend),
            defaults("reduce-transparency", .interface, L.s("diag.opt.reduceTransparency", "Reduce transparency"),
                     L.s("diag.opt.reduceTransparency.x", "Makes window backgrounds solid. Slightly less work for the graphics chip and easier to read."),
                     [DefaultsSetting(domain: "com.apple.universalaccess", key: "reduceTransparency", value: .bool(true))], backend: backend),
            defaults("faster-animations", .interface, L.s("diag.opt.fastAnim", "Faster Dock and window animations"),
                     L.s("diag.opt.fastAnim.x", "Turns off the bouncing app icon and the window opening animation, and uses the quicker Scale effect when minimising."),
                     [DefaultsSetting(domain: "com.apple.dock", key: "launchanim", value: .bool(false)),
                      DefaultsSetting(domain: "com.apple.dock", key: "mineffect", value: .string("scale")),
                      DefaultsSetting(domain: "NSGlobalDomain", key: "NSAutomaticWindowAnimationsEnabled", value: .bool(false))], agent: "Dock", backend: backend),
            defaults("faster-mission-control", .interface, L.s("diag.opt.fastMC", "Faster Mission Control"),
                     L.s("diag.opt.fastMC.x", "Shortens the Mission Control animation."),
                     [DefaultsSetting(domain: "com.apple.dock", key: "expose-animation-duration", value: .double(0.1))], agent: "Dock", backend: backend),
            defaults("dock-autohide-delay", .interface, L.s("diag.opt.dockDelay", "No delay when showing a hidden Dock"),
                     L.s("diag.opt.dockDelay.x", "When the Dock hides automatically, it appears at once instead of after a short pause."),
                     [DefaultsSetting(domain: "com.apple.dock", key: "autohide-delay", value: .double(0))], agent: "Dock", backend: backend),
            defaults("hide-recents", .interface, L.s("diag.opt.hideRecents", "Hide recent apps in the Dock"),
                     L.s("diag.opt.hideRecents.x", "Removes the section of recently used and suggested apps from the Dock."),
                     [DefaultsSetting(domain: "com.apple.dock", key: "show-recents", value: .bool(false))], agent: "Dock", backend: backend),
            defaults("no-reopen-windows", .interface, L.s("diag.opt.noReopen", "Do not reopen windows at login"),
                     L.s("diag.opt.noReopen.x", "Starting up is quicker because apps are not reopened with all their windows."),
                     [DefaultsSetting(domain: "com.apple.loginwindow", key: "TALLogoutSavesState", value: .bool(false))], backend: backend),
            defaults("show-extensions", .interface, L.s("diag.opt.showExt", "Show all file name extensions"),
                     L.s("diag.opt.showExt.x", "Finder shows endings like .pdf or .app, which makes disguised files easier to spot."),
                     [DefaultsSetting(domain: "NSGlobalDomain", key: "AppleShowAllExtensions", value: .bool(true))], agent: "Finder", backend: backend),
            defaults("no-ds-store", .performance, L.s("diag.opt.noDSStore", "No .DS_Store files on network and USB drives"),
                     L.s("diag.opt.noDSStore.x", "Finder stops writing its hidden view-settings files on shared and removable drives, which speeds up browsing them."),
                     [DefaultsSetting(domain: "com.apple.desktopservices", key: "DSDontWriteNetworkStores", value: .bool(true)),
                      DefaultsSetting(domain: "com.apple.desktopservices", key: "DSDontWriteUSBStores", value: .bool(true))], backend: backend),
            defaults("expanded-save", .interface, L.s("diag.opt.expandedSave", "Open save dialogs expanded"),
                     L.s("diag.opt.expandedSave.x", "Save dialogs show the full folder browser straight away."),
                     [DefaultsSetting(domain: "NSGlobalDomain", key: "NSNavPanelExpandedStateForSaveMode", value: .bool(true)),
                      DefaultsSetting(domain: "NSGlobalDomain", key: "NSNavPanelExpandedStateForSaveMode2", value: .bool(true))], backend: backend),
            defaults("screenshot-folder", .interface, L.s("diag.opt.screenshots", "Save screenshots to a Screenshots folder"),
                     L.s("diag.opt.screenshots.x", "New screenshots go to Pictures/Screenshots instead of the Desktop, which keeps it tidy."),
                     [DefaultsSetting(domain: "com.apple.screencapture", key: "location", value: .string(home + "/Pictures/Screenshots"))],
                     agent: "SystemUIServer", backend: backend, prepare: {
                         try? FileManager.default.createDirectory(atPath: home + "/Pictures/Screenshots", withIntermediateDirectories: true)
                     }),
            defaults("personalised-ads", .privacy, L.s("diag.opt.ads", "Turn off personalised ads"),
                     L.s("diag.opt.ads.x", "Apple's apps stop using your activity to choose the ads they show."),
                     [DefaultsSetting(domain: "com.apple.AdLib", key: "allowApplePersonalizedAdvertising", value: .bool(false))], backend: backend),
            defaults("siri-sharing", .privacy, L.s("diag.opt.siri", "Do not share Siri and Dictation recordings"),
                     L.s("diag.opt.siri.x", "Stops sharing audio recordings with Apple to improve Siri."),
                     [DefaultsSetting(domain: "com.apple.assistant.support", key: "Siri Data Sharing Opt-In Status", value: .int(2))], backend: backend),
            defaults("lookup-suggestions", .privacy, L.s("diag.opt.lookup", "Turn off Look Up and Spotlight suggestions from the internet"),
                     L.s("diag.opt.lookup.x", "What you type in Look Up is not sent to Apple to fetch suggestions."),
                     [DefaultsSetting(domain: "com.apple.lookup.shared", key: "LookupSuggestionsDisabled", value: .bool(true))], backend: backend),
            defaults("limit-recent", .privacy, L.s("diag.opt.recent", "Do not keep recent documents"),
                     L.s("diag.opt.recent.x", "Apps stop listing recently opened files (the activity history analog)."),
                     [DefaultsSetting(domain: "NSGlobalDomain", key: "NSRecentDocumentsLimit", value: .int(0))], backend: backend),
        ]
        if includeSystem { list += systemTweaks() }
        return list
    }

    /// Builds a defaults-based tweak with an exact, typed backup of every key (including "did not exist").
    static func defaults(_ id: String, _ group: TweakGroup, _ title: String, _ explanation: String, _ settings: [DefaultsSetting],
                         agent: String? = nil, backend: PreferencesBackend, prepare: (() -> Void)? = nil) -> Tweak {
        let changes = settings.map { s in "defaults write \(s.domain) \"\(s.key)\" \(s.value.defaultsArgs.joined(separator: " "))" }
        return Tweak(id: id, title: title, explanation: explanation, risk: .ok, needsAdmin: false, group: group, restartAgent: agent,
                     changes: changes,
                     read: {
                         .array(settings.map { s in
                             var o: [String: JSONValue] = ["domain": .string(s.domain), "key": .string(s.key)]
                             if let v = backend.read(s.domain, s.key) { o["existed"] = .bool(true); o["value"] = v.json } else { o["existed"] = .bool(false) }
                             return .object(o)
                         })
                     },
                     isApplied: { settings.allSatisfy { backend.read($0.domain, $0.key) == $0.value } },
                     apply: {
                         prepare?()
                         var ok = true
                         for s in settings where !backend.write(s.domain, s.key, s.value) { ok = false }
                         return ok && settings.allSatisfy { backend.read($0.domain, $0.key) == $0.value }
                     },
                     revert: { original in
                         guard let list = original.arrayValue else { return false }
                         var ok = true
                         for item in list {
                             guard let d = item["domain"]?.stringValue, let k = item["key"]?.stringValue else { ok = false; continue }
                             if item["existed"]?.boolValue == true, let v = PrefValue.from(json: item["value"]) {
                                 if !backend.write(d, k, v) { ok = false }
                             } else {
                                 if !backend.delete(d, k) { ok = false }
                             }
                         }
                         return ok
                     })
    }

    static let crashReporterPlist = "/Library/Application Support/CrashReporter/DiagnosticMessagesHistory"

    static func systemTweaks() -> [Tweak] {
        var list: [Tweak] = []
        // Analytics sharing (root-owned plist).
        let keys = ["AutoSubmit", "ThirdPartyDataSubmit"]
        func readAnalytics() -> JSONValue {
            let d = NSDictionary(contentsOfFile: crashReporterPlist + ".plist") as? [String: Any] ?? [:]
            var o: [String: JSONValue] = [:]
            for k in keys { o[k] = PrefValue.from(d[k])?.json ?? .null }
            return .object(o)
        }
        let analyticsApply = keys.map { CommandRunner.shellCommand("/usr/bin/defaults", ["write", crashReporterPlist, $0, "-bool", "false"]) }.joined(separator: "; ")
        let analyticsRevert: (JSONValue) -> String? = { orig in
            keys.map { k -> String in
                if let v = PrefValue.from(json: orig[k]) { return CommandRunner.shellCommand("/usr/bin/defaults", ["write", crashReporterPlist, k] + v.defaultsArgs) }
                return CommandRunner.shellCommand("/usr/bin/defaults", ["delete", crashReporterPlist, k]) + " 2>/dev/null; true"
            }.joined(separator: "; ")
        }
        list.append(Tweak(id: "analytics", title: L.s("diag.opt.analytics", "Stop sharing Mac Analytics with Apple and developers"),
                          explanation: L.s("diag.opt.analytics.x", "Crash and usage reports stay on this Mac (the telemetry analog). Needs an administrator password."),
                          risk: .ok, needsAdmin: true, group: .privacy, changes: [analyticsApply],
                          read: { readAnalytics() },
                          isApplied: { let o = readAnalytics(); return keys.allSatisfy { PrefValue.from(json: o[$0]) == .bool(false) } },
                          apply: { await CommandRunner.runAdmin(script: analyticsApply).ok },
                          revert: { orig in guard let s = analyticsRevert(orig) else { return false }; return await CommandRunner.runAdmin(script: s).ok },
                          applyScript: analyticsApply, revertScript: analyticsRevert))
        // Spotlight indexing of the startup disk.
        let mdOff = CommandRunner.shellCommand("/usr/bin/mdutil", ["-i", "off", "/"])
        list.append(Tweak(id: "spotlight-off", title: L.s("diag.opt.spotlight", "Turn off Spotlight indexing"),
                          explanation: L.s("diag.opt.spotlight.x", "Saves processor and disk work on slow Macs, but Spotlight, Mail search and many apps then cannot find files. Only for Macs that really struggle."),
                          risk: .warning, needsAdmin: true, group: .performance, changes: [mdOff],
                          read: { .string(await spotlightEnabled() ? "on" : "off") },
                          isApplied: { await !spotlightEnabled() },
                          apply: { await CommandRunner.runAdmin(script: mdOff).ok },
                          revert: { orig in
                              let on = orig.stringValue != "off"
                              return await CommandRunner.runAdmin(script: CommandRunner.shellCommand("/usr/bin/mdutil", ["-i", on ? "on" : "off", "/"])).ok
                          },
                          applyScript: mdOff,
                          revertScript: { orig in CommandRunner.shellCommand("/usr/bin/mdutil", ["-i", orig.stringValue == "off" ? "off" : "on", "/"]) }))
        // High Power Mode (only where pmset reports it).
        let hasHigh = highPowerCapable
        let hpApply = CommandRunner.shellCommand("/usr/bin/pmset", ["-a", "powermode", "2"])
        let hpRevert: (JSONValue) -> String? = { orig in
            var lines: [String] = []
            if let ac = orig["ac"]?.doubleValue { lines.append(CommandRunner.shellCommand("/usr/bin/pmset", ["-c", "powermode", String(Int(ac))])) }
            if let b = orig["battery"]?.doubleValue { lines.append(CommandRunner.shellCommand("/usr/bin/pmset", ["-b", "powermode", String(Int(b))])) }
            return lines.isEmpty ? nil : lines.joined(separator: "; ")
        }
        list.append(Tweak(id: "high-power", title: L.s("diag.opt.highPower", "High Power Mode"),
                          explanation: hasHigh ? L.s("diag.opt.highPower.x", "Lets the chip run at full speed for longer, with more fan noise and power use (the power plan analog). Low Power Mode on the Power page is the opposite switch.")
                                               : L.s("diag.opt.highPower.na", "Not available on this Mac: only some MacBook Pro and iMac models offer High Power Mode."),
                          risk: .info, needsAdmin: true, group: .performance, available: hasHigh, changes: [hpApply],
                          read: { await readPowerModes() },
                          isApplied: { let m = await readPowerModes(); return m["ac"]?.doubleValue == 2 && (m["battery"] == nil || m["battery"]?.doubleValue == 2) },
                          apply: { await CommandRunner.runAdmin(script: hpApply).ok },
                          revert: { orig in guard let s = hpRevert(orig) else { return false }; return await CommandRunner.runAdmin(script: s).ok },
                          applyScript: hpApply, revertScript: hpRevert))
        return list
    }

    /// Whether `pmset -g cap` lists High Power Mode. Read once (lazily, thread-safe) and cached, so building
    /// the tweak list again never runs pmset; the Optimize sheet builds the list off the main thread.
    static let highPowerCapable: Bool = parseHighPowerCapable(CommandRunner.runSync("/usr/bin/pmset", ["-g", "cap"], timeout: 5).stdout)

    /// Pure: `pmset -g cap` lists the setting names this Mac supports, one per line.
    static func parseHighPowerCapable(_ cap: String) -> Bool {
        cap.split(separator: "\n").contains { $0.trimmingCharacters(in: .whitespaces) == "highpowermode" }
    }

    static func spotlightEnabled() async -> Bool {
        let r = await CommandRunner.run("/usr/bin/mdutil", ["-s", "/"], timeout: 10)
        return !r.stdout.lowercased().contains("indexing disabled")
    }

    /// powermode per power source from `pmset -g custom`.
    static func readPowerModes() async -> JSONValue {
        let out = await CommandRunner.run("/usr/bin/pmset", ["-g", "custom"], timeout: 10).stdout
        return .object(parsePowerModes(out).mapValues { .number(Double($0)) })
    }

    /// Pure parser: {"ac": n, "battery": n}.
    static func parsePowerModes(_ text: String) -> [String: Int] {
        var out: [String: Int] = [:]
        var section: String?
        for raw in text.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("Battery Power") { section = "battery"; continue }
            if line.hasPrefix("AC Power") { section = "ac"; continue }
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            if parts.count >= 2, parts[0] == "powermode", let s = section, let v = Int(parts[1]) { out[s] = v }
        }
        return out
    }
}

/// Applies tweaks with the journal: original saved once BEFORE the change, verified after, one admin prompt.
@MainActor
enum Optimizer {
    struct Outcome { var applied: [String] = []; var failed: [String] = []; var cancelled = false }

    static func apply(_ tweaks: [Tweak]) async -> Outcome {
        var out = Outcome()
        var adminLines: [String] = []
        var adminTweaks: [Tweak] = []
        // Tweaks that already had a journal record before this run: their saved original must survive a
        // failed or cancelled attempt, so they are never forgotten here.
        var hadRecord = Set<String>()
        for t in tweaks {
            let original = await t.read()
            if ChangeJournal.shared.record(forKey: OptimizeTweaks.journalKey(t.id)) != nil { hadRecord.insert(t.id) }
            ChangeJournal.shared.record(ChangeRecord(key: OptimizeTweaks.journalKey(t.id), module: DiagnosticsModule.id, kind: OptimizeTweaks.journalKind,
                                                     title: t.title, detail: t.changes.joined(separator: "\n"), original: original, applied: .bool(true),
                                                     needsAdmin: t.needsAdmin))
            if t.needsAdmin, let s = t.applyScript { adminLines.append(s); adminTweaks.append(t); continue }
            if await t.apply() { out.applied.append(t.id) } else {
                out.failed.append(t.id)
                if !hadRecord.contains(t.id) { await forgetIfUnchanged(t, original: original) }
            }
        }
        if !adminLines.isEmpty {
            let r = await CommandRunner.runAdmin(script: adminLines.joined(separator: "; "), prompt: L.s("diag.opt.adminPrompt", "Mac Checkup wants to change system settings you selected."))
            for t in adminTweaks {
                let keepRecord = hadRecord.contains(t.id)
                if r.cancelledByUser {
                    out.cancelled = true
                    if !keepRecord { ChangeJournal.shared.forget(key: OptimizeTweaks.journalKey(t.id)) }
                    continue
                }
                if await t.isApplied() { out.applied.append(t.id) } else {
                    out.failed.append(t.id)
                    if !keepRecord { ChangeJournal.shared.forget(key: OptimizeTweaks.journalKey(t.id)) }
                }
            }
        }
        if !out.applied.isEmpty {
            ActivityLog.shared.add(tool: L.s("diag.opt.tool", "Optimize"), note: L.s("diag.opt.appliedNote", "{0} applied, {1} failed", out.applied.count, out.failed.count),
                                   kind: out.failed.isEmpty ? .ok : .warn)
        }
        return out
    }

    private static func forgetIfUnchanged(_ t: Tweak, original: JSONValue) async {
        if await t.read() == original { ChangeJournal.shared.forget(key: OptimizeTweaks.journalKey(t.id)) }
    }

    /// Reverts every journalled tweak (one admin prompt for the root ones).
    static func revertAll(_ tweaks: [Tweak]) async -> Int {
        var n = 0
        var adminLines: [String] = []
        var adminIDs: [String] = []
        for t in tweaks {
            guard let rec = ChangeJournal.shared.record(forKey: OptimizeTweaks.journalKey(t.id)) else { continue }
            if t.needsAdmin, let s = t.revertScript?(rec.original) { adminLines.append(s); adminIDs.append(t.id); continue }
            if await ChangeJournal.shared.revert(rec.id) { n += 1 }
        }
        if !adminLines.isEmpty {
            let r = await CommandRunner.runAdmin(script: adminLines.joined(separator: "; "), prompt: L.s("diag.opt.adminPrompt", "Mac Checkup wants to change system settings you selected."))
            if !r.cancelledByUser {
                // Read back each one: the record is dropped only when the original value is really back.
                for id in adminIDs {
                    guard let t = tweaks.first(where: { $0.id == id }), let rec = ChangeJournal.shared.record(forKey: OptimizeTweaks.journalKey(id)) else { continue }
                    if await isRestored(t, original: rec.original) {
                        ChangeJournal.shared.forget(key: OptimizeTweaks.journalKey(id))
                        ActivityLog.shared.add(tool: rec.title, note: L.s("core.journal.reverted", "Put back to the original value"), kind: .info)
                        n += 1
                    }
                }
            }
        }
        return n
    }

    /// True when the tweak's current value matches the saved original.
    nonisolated static func isRestored(_ t: Tweak, original: JSONValue) async -> Bool {
        await t.read() == original
    }
}
