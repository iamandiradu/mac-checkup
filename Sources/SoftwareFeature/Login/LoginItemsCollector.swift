import Foundation
import AppKit
import CheckupCore

enum LoginKind: String, Codable, CaseIterable, Sendable {
    case openAtLogin, userAgent, globalAgent, daemon, appHelper, cron, loginHook

    var group: LoginGroup {
        switch self {
        case .openAtLogin: return .apps
        case .userAgent, .globalAgent, .appHelper: return .agents
        case .daemon: return .daemons
        case .cron, .loginHook: return .legacy
        }
    }

    var whereText: String {
        switch self {
        case .openAtLogin: return L.s("soft.login.w.open", "Login Items (opened at login)")
        case .userAgent: return L.s("soft.login.w.user", "Your LaunchAgents")
        case .globalAgent: return L.s("soft.login.w.global", "LaunchAgents for all users")
        case .daemon: return L.s("soft.login.w.daemon", "LaunchDaemons (system)")
        case .appHelper: return L.s("soft.login.w.helper", "Background item of an app")
        case .cron: return L.s("soft.login.w.cron", "Scheduled task (cron)")
        case .loginHook: return L.s("soft.login.w.hook", "Login hook")
        }
    }
}

enum LoginGroup: String, CaseIterable, Sendable {
    case apps, agents, daemons, legacy
    var title: String {
        switch self {
        case .apps: return L.s("soft.login.g.apps", "Open at login")
        case .agents: return L.s("soft.login.g.agents", "Background agents")
        case .daemons: return L.s("soft.login.g.daemons", "Daemons")
        case .legacy: return L.s("soft.login.g.legacy", "Older mechanisms")
        }
    }
}

enum ImpactLevel: String, Codable, Comparable, Sendable {
    case unknown, low, medium, high
    static func < (a: ImpactLevel, b: ImpactLevel) -> Bool { a.rank < b.rank }
    private var rank: Int { switch self { case .unknown: return 0; case .low: return 1; case .medium: return 2; case .high: return 3 } }
    var title: String {
        switch self {
        case .unknown: return L.s("soft.impact.unknown", "Impact unknown")
        case .low: return L.s("soft.impact.low", "Low impact")
        case .medium: return L.s("soft.impact.medium", "Medium impact")
        case .high: return L.s("soft.impact.high", "High impact")
        }
    }
    var severity: Severity {
        switch self { case .unknown: return .notTested; case .low: return .ok; case .medium: return .info; case .high: return .warning }
    }
}

/// One thing that starts at login or boot.
struct LoginEntry: Identifiable, Codable, Equatable, Sendable {
    var id: String
    var name: String
    var kind: LoginKind
    var path: String?               // app (open at login, helper) or program
    var program: String?
    var arguments: [String] = []
    var label: String?
    var plistPath: String?
    var enabled: Bool = true
    var runAtLoad: Bool = true
    var keepAlive: Bool = false
    var developer: String?
    var teamID: String?
    var broken: Bool = false
    var created: Date?
    var managed: Bool = false
    var hidden: Bool?
    var bundleSize: UInt64?
    var owningApp: String?
    var isApple: Bool = false
    var loaded: Bool = false

    /// The file whose processes are measured: the app bundle, else the program.
    var measuredPath: String? { owningApp ?? path ?? program }

    func isNew(now: Date, days: Int = 14) -> Bool {
        guard let c = created else { return false }
        return now.timeIntervalSince(c) <= Double(days) * 86400
    }

    var command: String? {
        if !arguments.isEmpty { return arguments.joined(separator: " ") }
        return program
    }

    var isSwitchable: Bool {
        switch kind {
        case .openAtLogin, .userAgent, .globalAgent, .daemon: return !managed && !isApple
        default: return false
        }
    }

    /// LaunchItem view of a launchd-based entry (for ServiceController).
    var launchItem: LaunchItem? {
        guard let label, let plistPath else { return nil }
        let domain: LaunchDomain = kind == .daemon ? .globalDaemon : (kind == .globalAgent ? .globalAgent : .userAgent)
        var li = LaunchItem(label: label, domain: domain, plistURL: URL(fileURLWithPath: plistPath))
        li.program = program; li.arguments = arguments; li.runAtLoad = runAtLoad; li.keepAlive = keepAlive
        li.disabled = !enabled; li.loaded = loaded; li.isApple = isApple; li.owningApp = owningApp
        return li
    }
}

/// Measured facts of an entry's process in the current session.
struct LoginMeasure: Equatable, Sendable {
    var pid: Int32
    var cpuSeconds: Double?
    var footprintBytes: UInt64?
    var startDelay: TimeInterval?
}

enum LoginImpact {
    /// Pure: impact from what was measured this session (CPU seconds since login, memory footprint), else from the
    /// program's size.
    static func estimate(_ item: LoginEntry, sample: ProcessSample?, cpuSeconds: Double? = nil, footprintBytes: UInt64? = nil) -> ImpactLevel {
        if item.broken || !item.enabled { return .low }
        let mem = footprintBytes ?? sample?.footprintBytes
        if sample != nil || cpuSeconds != nil || mem != nil {
            let cpu = cpuSeconds ?? 0
            let m = mem ?? 0
            if cpu >= 30 || m >= 500_000_000 { return .high }
            if cpu >= 5 || m >= 150_000_000 { return .medium }
            return .low
        }
        guard let size = item.bundleSize else { return .unknown }
        if size >= 500_000_000 { return .high }
        if size >= 100_000_000 { return .medium }
        return .low
    }
}

/// Parser of `sfltool dumpbtm` (Background Task Management, needs root).
enum BTMParser {
    struct Item: Equatable, Sendable {
        var name: String?
        var developer: String?
        var teamID: String?
        var type: String?
        var enabled: Bool?
        var identifier: String?
        var url: String?
        var executable: String?
        var bundleID: String?
    }

    static func parse(_ text: String) -> [Item] {
        var out: [Item] = []
        var cur: Item?
        for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#"), line.hasSuffix(":"), Int(line.dropFirst().dropLast()) != nil {
                if let c = cur { out.append(c) }
                cur = Item()
                continue
            }
            guard cur != nil, let colon = line.range(of: ": ") else { continue }
            let key = String(line[..<colon.lowerBound])
            let value = String(line[colon.upperBound...]).trimmingCharacters(in: .whitespaces)
            switch key {
            case "Name": cur?.name = value
            case "Developer Name": cur?.developer = value
            case "Team Identifier": cur?.teamID = value
            case "Type": cur?.type = value
            case "Disposition":
                let flags = value.lowercased()
                cur?.enabled = flags.contains("disabled") ? false : (flags.contains("enabled") ? true : nil)
            case "Identifier": cur?.identifier = value
            case "URL": cur?.url = value
            case "Executable Path": cur?.executable = value
            case "Bundle Identifier": cur?.bundleID = value
            default: break
            }
        }
        if let c = cur { out.append(c) }
        return out
    }
}

/// Pure parsers for classic login items and crontab.
enum LoginParsers {
    /// One line per item: name \t path \t hidden.
    static func systemEvents(_ text: String) -> [(name: String, path: String, hidden: Bool)] {
        text.split(separator: "\n").compactMap { line in
            let p = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard p.count >= 2, !p[0].isEmpty else { return nil }
            return (p[0], p[1], p.count > 2 && p[2].trimmingCharacters(in: .whitespaces) == "true")
        }
    }

    /// Active (non-comment, non-variable) crontab lines.
    static func crontab(_ text: String) -> [String] {
        text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { line in
            guard !line.isEmpty, !line.hasPrefix("#") else { return false }
            if let eq = line.firstIndex(of: "="), !line[..<eq].contains(" ") { return false }   // VAR=value
            return true
        }
    }

    /// Automation was refused ("Not authorized to send Apple events", -1743).
    static func isAutomationDenied(_ r: CommandResult) -> Bool {
        r.stderr.contains("-1743") || r.stderr.lowercased().contains("not authorized") || r.stderr.lowercased().contains("not allowed")
    }
}

enum AutomationState: Equatable { case unknown, ok, denied, failed(String) }

enum LoginItemsCollector {
    static let systemEventsScript = """
    set out to ""
    tell application "System Events"
        repeat with i in (every login item)
            set out to out & (name of i) & tab & (path of i) & tab & ((hidden of i) as text) & linefeed
        end repeat
    end tell
    return out
    """

    /// Classic "Open at login" apps through System Events (Automation consent).
    static func openAtLogin() async -> ([LoginEntry], AutomationState) {
        let r = await CommandRunner.runAppleScript(systemEventsScript, timeout: 30)
        if LoginParsers.isAutomationDenied(r) { return ([], .denied) }
        guard r.ok else { return ([], .failed(ServiceController.errorText(r))) }
        let fm = FileManager.default
        let entries = LoginParsers.systemEvents(r.stdout).map { item -> LoginEntry in
            var e = LoginEntry(id: "open:" + item.path, name: item.name, kind: .openAtLogin, path: item.path)
            e.hidden = item.hidden
            e.broken = !item.path.isEmpty && !fm.fileExists(atPath: item.path)
            let sig = CodeSigning.info(path: item.path)
            e.developer = sig.developer; e.teamID = sig.teamID
            e.isApple = sig.kind == .apple
            e.created = (try? fm.attributesOfItem(atPath: item.path))?[.creationDate] as? Date
            return e
        }
        return (entries, .ok)
    }

    /// LaunchAgents / LaunchDaemons that start by themselves (RunAtLoad or KeepAlive), outside /System.
    static func launchdEntries(items: [LaunchItem]) -> [LoginEntry] {
        let fm = FileManager.default
        return items.filter { !$0.domain.isSystem && ($0.runAtLoad || $0.keepAlive) }.map { li in
            let kind: LoginKind = li.domain == .userAgent ? .userAgent : (li.domain == .globalAgent ? .globalAgent : .daemon)
            var e = LoginEntry(id: "\(kind.rawValue):\(li.label)", name: ServiceKnowledge.friendlyName(for: li), kind: kind,
                               path: li.executable, program: li.program ?? li.arguments.first, arguments: li.arguments,
                               label: li.label, plistPath: li.plistURL?.path)
            e.enabled = !li.disabled
            e.runAtLoad = li.runAtLoad; e.keepAlive = li.keepAlive
            e.developer = li.vendor; e.teamID = li.teamID
            e.owningApp = li.owningApp
            e.isApple = li.isApple
            e.loaded = li.loaded
            e.managed = ServiceKnowledge.isManaged(li.label)
            if let exe = li.executable, exe.hasPrefix("/") { e.broken = !fm.fileExists(atPath: exe) }
            e.created = li.plistCreated
            return e
        }
    }

    /// Helpers embedded in apps (SMAppService): listed when launchd has them loaded or they run.
    static func embeddedHelpers(loadedLabels: Set<String>, runningPaths: Set<String>) -> [LoginEntry] {
        let fm = FileManager.default
        var out: [LoginEntry] = []
        let apps = ((try? fm.contentsOfDirectory(atPath: "/Applications")) ?? []).filter { $0.hasSuffix(".app") }.map { "/Applications/" + $0 }
        for app in apps {
            let lib = app + "/Contents/Library"
            for sub in ["LaunchAgents", "LaunchDaemons"] {
                for f in (try? fm.contentsOfDirectory(atPath: lib + "/" + sub)) ?? [] where f.hasSuffix(".plist") {
                    let url = URL(fileURLWithPath: lib + "/" + sub + "/" + f)
                    guard let data = try? Data(contentsOf: url),
                          let li = LaunchPlist.parse(data, url: url, domain: sub == "LaunchDaemons" ? .globalDaemon : .userAgent),
                          loadedLabels.contains(li.label) else { continue }
                    var e = LoginEntry(id: "helper:\(li.label)", name: ((app as NSString).lastPathComponent as NSString).deletingPathExtension,
                                       kind: .appHelper, path: li.executable, program: li.executable, label: li.label)
                    e.owningApp = app
                    e.loaded = true
                    let sig = CodeSigning.info(path: app)
                    e.developer = sig.developer; e.teamID = sig.teamID
                    out.append(e)
                }
            }
            for f in (try? fm.contentsOfDirectory(atPath: lib + "/LoginItems")) ?? [] where f.hasSuffix(".app") {
                let helper = lib + "/LoginItems/" + f
                guard runningPaths.contains(where: { $0.hasPrefix(helper + "/") }) else { continue }
                var e = LoginEntry(id: "helper:" + helper, name: ((app as NSString).lastPathComponent as NSString).deletingPathExtension,
                                   kind: .appHelper, path: helper)
                e.owningApp = app
                let sig = CodeSigning.info(path: app)
                e.developer = sig.developer; e.teamID = sig.teamID
                out.append(e)
            }
        }
        return out
    }

    static func cronEntries() async -> [LoginEntry] {
        let r = await CommandRunner.run("/usr/bin/crontab", ["-l"], timeout: 10)
        guard r.ok else { return [] }
        return LoginParsers.crontab(r.stdout).enumerated().map { i, line in
            var e = LoginEntry(id: "cron:\(i)", name: L.s("soft.login.cronName", "Scheduled command"), kind: .cron, program: line)
            e.arguments = [line]
            return e
        }
    }

    static func loginHooks() -> [LoginEntry] {
        let d = (NSDictionary(contentsOfFile: "/Library/Preferences/com.apple.loginwindow.plist") as? [String: Any]) ?? [:]
        var out: [LoginEntry] = []
        for key in ["LoginHook", "LogoutHook"] {
            if let p = d[key] as? String, !p.isEmpty {
                var e = LoginEntry(id: "hook:\(key)", name: key, kind: .loginHook, path: p, program: p)
                e.broken = !FileManager.default.fileExists(atPath: p)
                out.append(e)
            }
        }
        return out
    }

    /// "Reopen windows when logging back in" (TALLogoutSavesState).
    static func reopenWindows() -> Bool? {
        CFPreferencesCopyAppValue("TALLogoutSavesState" as CFString, "com.apple.loginwindow" as CFString) as? Bool
    }

    /// BTM entries (sfltool dumpbtm) mapped to entries; only the ones not already listed are added by the store.
    static func btmEntries(_ items: [BTMParser.Item]) -> [LoginEntry] {
        items.compactMap { b in
            let t = (b.type ?? "").lowercased()
            guard !t.contains("developer"), !(b.developer ?? "").isEmpty || !(b.name ?? "").isEmpty else { return nil }
            let path = b.executable ?? b.url.flatMap { URL(string: $0)?.path }
            var e = LoginEntry(id: "btm:" + (b.identifier ?? b.name ?? UUID().uuidString), name: b.name ?? (b.identifier ?? "?"),
                               kind: t.contains("daemon") ? .daemon : (t.contains("app") || t.contains("login item") ? .appHelper : .userAgent),
                               path: path, program: b.executable, label: t.contains("agent") || t.contains("daemon") ? b.identifier : nil)
            e.developer = b.developer; e.teamID = b.teamID
            e.enabled = b.enabled ?? true
            if t.contains("legacy") { e.kind = t.contains("daemon") ? .daemon : .userAgent }
            return e
        }
    }
}
