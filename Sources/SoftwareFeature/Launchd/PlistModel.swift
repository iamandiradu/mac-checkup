import Foundation
import CheckupCore

/// Where a launchd job lives. `system*` are Apple's own jobs under /System (read-only, SIP).
enum LaunchDomain: String, Codable, CaseIterable, Sendable {
    case userAgent, globalAgent, globalDaemon, systemAgent, systemDaemon

    var directory: String {
        switch self {
        case .userAgent: return NSHomeDirectory() + "/Library/LaunchAgents"
        case .globalAgent: return "/Library/LaunchAgents"
        case .globalDaemon: return "/Library/LaunchDaemons"
        case .systemAgent: return "/System/Library/LaunchAgents"
        case .systemDaemon: return "/System/Library/LaunchDaemons"
        }
    }

    var isDaemon: Bool { self == .globalDaemon || self == .systemDaemon }
    /// Apple's own read-only jobs.
    var isSystem: Bool { self == .systemAgent || self == .systemDaemon }
    /// Changing a job here needs the administrator password.
    var needsAdmin: Bool { isDaemon }

    /// launchctl domain target ("gui/501" for agents, "system" for daemons).
    func launchctlDomain(uid: uid_t = getuid()) -> String { isDaemon ? "system" : "gui/\(uid)" }

    var title: String {
        switch self {
        case .userAgent: return L.s("soft.domain.userAgent", "Your account (agent)")
        case .globalAgent: return L.s("soft.domain.globalAgent", "All users (agent)")
        case .globalDaemon: return L.s("soft.domain.globalDaemon", "System (daemon)")
        case .systemAgent: return L.s("soft.domain.systemAgent", "macOS (agent)")
        case .systemDaemon: return L.s("soft.domain.systemDaemon", "macOS (daemon)")
        }
    }
}

/// One launchd job read from its plist, merged with runtime state from launchctl.
struct LaunchItem: Identifiable, Codable, Equatable, Sendable {
    var id: String { "\(domain.rawValue)/\(label)" }
    var label: String
    var domain: LaunchDomain
    var plistURL: URL?
    var program: String?
    var arguments: [String] = []
    var runAtLoad: Bool = false
    var keepAlive: Bool = false
    /// `Disabled` key of the plist, or the launchd disabled database when it has an entry.
    var disabled: Bool = false
    var pid: Int32?
    var lastExitStatus: Int32?
    var vendor: String?
    var isApple: Bool = false

    // Extra detail for the card.
    var plistDisabledKey: Bool = false
    var startInterval: Int?
    var hasCalendarInterval: Bool = false
    var watchPaths: [String] = []
    var queueDirectories: [String] = []
    var machServices: [String] = []
    var hasSockets: Bool = false
    var associatedBundleIDs: [String] = []
    var loaded: Bool = false
    var runs: Int?
    var teamID: String?
    var signature: SignatureKind?
    var owningApp: String?
    var plistWorldWritable: Bool = false
    var plistCreated: Date?

    /// Executable that launchd starts: Program, else ProgramArguments[0].
    var executable: String? { program ?? arguments.first }
    var isRunning: Bool { (pid ?? 0) > 0 }
}

/// Runtime facts of one job from `launchctl print <domain>/<label>`.
struct ServiceRuntime: Equatable, Sendable {
    var state: String?
    var pid: Int32?
    var lastExitCode: Int32?
    var lastSignal: String?
    var runs: Int?
    var program: String?
    var path: String?
    var spawnType: String?
}

enum LaunchPlist {
    /// Pure: builds a LaunchItem from plist data. nil when the data is not a launchd job (no Label).
    static func parse(_ data: Data, url: URL, domain: LaunchDomain) -> LaunchItem? {
        guard let obj = try? PropertyListSerialization.propertyList(from: data, format: nil),
              let d = obj as? [String: Any] else { return nil }
        return parse(dictionary: d, url: url, domain: domain)
    }

    static func parse(dictionary d: [String: Any], url: URL?, domain: LaunchDomain) -> LaunchItem? {
        guard let label = d["Label"] as? String, !label.isEmpty else { return nil }
        var item = LaunchItem(label: label, domain: domain, plistURL: url)
        item.program = d["Program"] as? String
        item.arguments = (d["ProgramArguments"] as? [Any])?.compactMap { $0 as? String } ?? []
        item.runAtLoad = d["RunAtLoad"] as? Bool ?? false
        switch d["KeepAlive"] {
        case let b as Bool: item.keepAlive = b
        case let dict as [String: Any]: item.keepAlive = !dict.isEmpty
        default: item.keepAlive = false
        }
        item.plistDisabledKey = d["Disabled"] as? Bool ?? false
        item.disabled = item.plistDisabledKey
        item.startInterval = (d["StartInterval"] as? NSNumber)?.intValue
        item.hasCalendarInterval = d["StartCalendarInterval"] != nil
        item.watchPaths = (d["WatchPaths"] as? [Any])?.compactMap { $0 as? String } ?? []
        item.queueDirectories = (d["QueueDirectories"] as? [Any])?.compactMap { $0 as? String } ?? []
        item.machServices = (d["MachServices"] as? [String: Any]).map { Array($0.keys).sorted() } ?? []
        item.hasSockets = d["Sockets"] != nil
        if let a = d["AssociatedBundleIdentifiers"] as? [Any] {
            item.associatedBundleIDs = a.compactMap { $0 as? String }
        } else if let s = d["AssociatedBundleIdentifiers"] as? String {
            item.associatedBundleIDs = [s]
        }
        item.isApple = label.hasPrefix("com.apple.") || domain.isSystem
        item.owningApp = owningAppPath(executable: item.executable)
        return item
    }

    /// Pure: the outermost .app that contains the executable.
    static func owningAppPath(executable: String?) -> String? {
        guard let e = executable else { return nil }
        return ProcessSampler.appBundlePath(for: e)
    }
}

enum LaunchctlParser {
    /// `launchctl list`: "PID\tStatus\tLabel" lines; "-" = not running / never exited.
    static func list(_ text: String) -> [(pid: Int32?, status: Int32, label: String)] {
        var out: [(pid: Int32?, status: Int32, label: String)] = []
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard parts.count >= 3 else { continue }
            let pidText = parts[0].trimmingCharacters(in: .whitespaces)
            if pidText == "PID" { continue }
            let pid = Int32(pidText)
            let status = Int32(parts[1].trimmingCharacters(in: .whitespaces)) ?? 0
            let label = parts[2...].joined(separator: "\t").trimmingCharacters(in: .whitespaces)
            guard !label.isEmpty else { continue }
            out.append((pid.flatMap { $0 > 0 ? $0 : nil }, status, label))
        }
        return out
    }

    /// `launchctl print-disabled <domain>`: `"label" => disabled|enabled|true|false`.
    static func printDisabled(_ text: String) -> [String: Bool] {
        var out: [String: Bool] = [:]
        for line in text.split(separator: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            guard t.hasPrefix("\""), let arrow = t.range(of: "=>") else { continue }
            let label = t[..<arrow.lowerBound].trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            let value = t[arrow.upperBound...].trimmingCharacters(in: .whitespaces).lowercased()
            switch value {
            case "disabled", "true": out[label] = true
            case "enabled", "false": out[label] = false
            default: continue
            }
        }
        return out
    }

    /// `launchctl print <domain>/<label>`: top-level keys only. Nested blocks (environment, endpoints…)
    /// are skipped on purpose: environment blocks can hold secrets and are never read.
    static func printService(_ text: String) -> ServiceRuntime {
        var r = ServiceRuntime()
        var depth = 0
        for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasSuffix("{") { depth += 1; if depth > 1 { continue } ; continue }
            if line == "}" { depth = max(0, depth - 1); continue }
            guard depth == 1, let eq = line.range(of: " = ") else { continue }
            let key = String(line[..<eq.lowerBound])
            let value = String(line[eq.upperBound...])
            switch key {
            case "state": r.state = value
            case "pid": r.pid = Int32(value)
            case "runs": r.runs = Int(value)
            case "program": r.program = value
            case "path": r.path = value
            case "spawn type": r.spawnType = value
            case "last exit code":
                let lead = value.split(separator: ":").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
                r.lastExitCode = Int32(lead)
            case "last terminating signal": r.lastSignal = value
            default: break
            }
        }
        return r
    }

    /// Services table of `launchctl print system` / `print gui/<uid>`:
    /// "<pid>  <status>  <label>" where status is a number, "-" or "(pe)" and pid 0 = not running.
    static func domainServices(_ text: String) -> [(pid: Int32?, status: Int32?, label: String)] {
        var out: [(pid: Int32?, status: Int32?, label: String)] = []
        var inServices = false
        for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if !inServices {
                if line == "services = {" { inServices = true }
                continue
            }
            if line == "}" { break }
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard parts.count >= 3, let pid = Int32(parts[0]) else { continue }
            out.append((pid > 0 ? pid : nil, Int32(parts[1]), parts[2...].joined(separator: " ")))
        }
        return out
    }
}
