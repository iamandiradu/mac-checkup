import Foundation
import CheckupCore

enum ServiceProblems {
    /// Pure: problems of one job (missing program, crash loop, failing runs, unsigned, world-writable plist).
    static func evaluate(_ item: LaunchItem, fileExists: (String) -> Bool) -> [Problem] {
        var out: [Problem] = []
        let name = ServiceKnowledge.friendlyName(for: item)
        let target = JumpAction.page(PageID.backgroundItems.rawValue, target: item.label)
        if let exe = item.executable, exe.hasPrefix("/"), !fileExists(exe) {
            out.append(Problem(id: "soft.bg.missing.\(item.id)", severity: .warning,
                               title: L.s("soft.prob.missing", "{0}: its program no longer exists", name),
                               explanation: L.s("soft.prob.missing.e", "The file it should start ({0}) is missing, usually because the app was deleted. It does nothing and can be removed.", exe),
                               actionTitle: L.s("soft.prob.show", "Show"), action: target))
        }
        if let status = item.lastExitStatus, status != 0 {
            if item.keepAlive && !item.disabled {
                out.append(Problem(id: "soft.bg.loop.\(item.id)", severity: .warning,
                                   title: L.s("soft.prob.loop", "{0} keeps crashing", name),
                                   explanation: L.s("soft.prob.loop.e", "It ended with code {0} and macOS restarts it again and again. That wastes energy. Update or remove the app it belongs to.", status),
                                   actionTitle: L.s("soft.prob.show", "Show"), action: target))
            } else if !item.isApple {
                out.append(Problem(id: "soft.bg.failed.\(item.id)", severity: .info,
                                   title: L.s("soft.prob.failed", "{0} did not finish normally", name),
                                   explanation: status < 0
                                       ? L.s("soft.prob.signal.e", "Its last run was stopped by signal {0}.", -status)
                                       : L.s("soft.prob.failed.e", "Its last run ended with error code {0}.", status),
                                   actionTitle: L.s("soft.prob.show", "Show"), action: target))
            }
        }
        if !item.isApple, item.signature == .unsigned || item.signature == .invalid {
            out.append(Problem(id: "soft.bg.unsigned.\(item.id)", severity: .info,
                               title: L.s("soft.prob.unsigned", "{0} is not signed", name),
                               explanation: L.s("soft.prob.unsigned.e", "Its program has no valid developer signature. That is normal for scripts you added yourself; otherwise check where it came from."),
                               actionTitle: L.s("soft.prob.show", "Show"), action: target))
        }
        if item.plistWorldWritable {
            out.append(Problem(id: "soft.bg.writable.\(item.id)", severity: .warning,
                               title: L.s("soft.prob.writable", "{0}: settings file can be changed by anyone", name),
                               explanation: L.s("soft.prob.writable.e", "Its launchd file is writable by every user, so any program could change what it starts. Reinstall the app it belongs to."),
                               actionTitle: L.s("soft.prob.show", "Show"), action: target))
        }
        return out
    }
}

/// One grouped "recent problem" of a background service (from the unified log and crash reports).
struct ServiceIncident: Identifiable, Equatable, Sendable {
    enum Kind: String, Sendable { case crashed, didNotStart }
    var label: String
    var kind: Kind
    var count: Int
    var last: Date
    var id: String { "\(label)|\(kind.rawValue)" }
}

enum ServiceIncidents {
    /// Predicate for `log show` (matched loosely: the wording changes between releases). Normal exits
    /// (exit(0), SIGKILL/SIGTERM sent on purpose) are left out.
    static let logPredicate = "process == \"launchd\" AND ((eventMessage CONTAINS \"exited due to exit(\" AND NOT eventMessage CONTAINS \"exit(0)\") OR eventMessage CONTAINS \"exited due to SIGSEGV\" OR eventMessage CONTAINS \"exited due to SIGABRT\" OR eventMessage CONTAINS \"exited due to SIGBUS\" OR eventMessage CONTAINS \"exited due to SIGILL\" OR eventMessage CONTAINS \"exited due to SIGTRAP\" OR eventMessage CONTAINS \"exited with abnormal code\" OR eventMessage CONTAINS \"Pushing respawn out\" OR eventMessage CONTAINS \"Could not find and/or execute\" OR eventMessage CONTAINS \"Service could not initialize\")"

    /// Pure: parses `log show --style ndjson` output into grouped incidents, newest first.
    /// The job is named in the `subsystem` field ("gui/501/com.vendor.agent [123]", "system/label", "pid/42/label").
    static func parse(_ ndjson: String) -> [ServiceIncident] {
        var groups: [String: ServiceIncident] = [:]
        for o in NDJSON.objects(ndjson) {
            guard let msg = o["eventMessage"] as? String, let ts = o["timestamp"] as? String,
                  let date = NDJSON.logDate(ts), let kind = classify(msg) else { continue }
            let subsystem = o["subsystem"] as? String
            // pid/<n>/… are per-process XPC services (e.g. WebKit helpers named with a UUID), not launchd jobs
            // anyone can manage; they exit with code 1 routinely on macOS 27, so they are left out.
            if subsystem?.hasPrefix("pid/") == true { continue }
            let label = subsystem.flatMap(labelFromServiceName) ?? extractLabel(msg)
            guard let label else { continue }
            let key = "\(label)|\(kind.rawValue)"
            var g = groups[key] ?? ServiceIncident(label: label, kind: kind, count: 0, last: date)
            g.count += 1
            g.last = max(g.last, date)
            groups[key] = g
        }
        return groups.values.sorted { $0.last > $1.last }
    }

    static let normalSignals = ["SIGKILL", "SIGTERM", "SIGHUP", "SIGINT", "SIGPIPE"]

    /// Pure: kind of one launchd message; nil for normal exits.
    static func classify(_ msg: String) -> ServiceIncident.Kind? {
        let lower = msg.lowercased()
        if lower.contains("could not find and/or execute") || lower.contains("could not initialize") { return .didNotStart }
        if lower.contains("pushing respawn out") || lower.contains("exited with abnormal code") { return .crashed }
        if let r = msg.range(of: "exited due to ") {
            let rest = msg[r.upperBound...]
            if rest.hasPrefix("exit(") {
                let code = rest.dropFirst(5).prefix { $0 != ")" }
                return code == "0" ? nil : .crashed
            }
            let sig = rest.prefix { $0.isLetter || $0.isNumber }
            return normalSignals.contains(String(sig)) ? nil : .crashed
        }
        return nil
    }

    /// Pure: "gui/501/com.vendor.agent [123]" -> "com.vendor.agent"; "system/x.y" -> "x.y"; "pid/42/x.y [7]" -> "x.y".
    static func labelFromServiceName(_ s: String) -> String? {
        var t = s.trimmingCharacters(in: .whitespaces)
        if t.hasSuffix(":") { t.removeLast() }
        if let sp = t.range(of: " [") { t = String(t[..<sp.lowerBound]) }
        let parts = t.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 2 else { return nil }
        let label: String
        switch parts[0] {
        case "system": label = parts[1...].joined(separator: "/")
        case "gui", "user", "pid", "login": guard parts.count >= 3 else { return nil }; label = parts[2...].joined(separator: "/")
        default: return nil
        }
        return label.isEmpty ? nil : label
    }

    /// Fallback for the compact text format: "[gui/501/com.vendor.agent [123]:] exited due to …".
    static func extractLabel(_ msg: String) -> String? {
        guard msg.hasPrefix("["), let end = msg.range(of: ":]") else { return nil }
        return labelFromServiceName(String(msg[msg.index(after: msg.startIndex)..<end.lowerBound]))
    }

    /// Crash reports from the last `days` days whose process name matches a job's executable.
    static func crashReports(programNames: Set<String>, days: Int = 7, now: Date = Date()) -> [String: (count: Int, last: Date)] {
        let dirs = [NSHomeDirectory() + "/Library/Logs/DiagnosticReports", "/Library/Logs/DiagnosticReports"]
        var out: [String: (count: Int, last: Date)] = [:]
        let cutoff = now.addingTimeInterval(-Double(days) * 86400)
        for dir in dirs {
            guard let files = try? FileManager.default.contentsOfDirectory(atPath: dir) else { continue }
            for f in files where f.hasSuffix(".ips") || f.hasSuffix(".crash") {
                guard let proc = reportProcessName(f), programNames.contains(proc) else { continue }
                let attrs = try? FileManager.default.attributesOfItem(atPath: dir + "/" + f)
                guard let d = attrs?[.modificationDate] as? Date, d >= cutoff else { continue }
                var e = out[proc] ?? (0, d)
                e.count += 1; e.last = max(e.last, d)
                out[proc] = e
            }
        }
        return out
    }

    /// Pure: "Spotify-2026-12-01-101010.ips" -> "Spotify".
    static func reportProcessName(_ file: String) -> String? {
        let base = (file as NSString).deletingPathExtension
        guard let r = base.range(of: #"[-_]\d{4}-\d{2}-\d{2}-\d{6}"#, options: .regularExpression) else { return nil }
        return String(base[..<r.lowerBound])
    }
}

/// Reads every launchd job with its runtime state. Unprivileged.
enum LaunchdCollector {
    static func collect(includeSystem: Bool = true) async -> [LaunchItem] {
        let uid = getuid()
        async let guiPrint = CommandRunner.run("/bin/launchctl", ["print", "gui/\(uid)"], timeout: 20)
        async let sysPrint = CommandRunner.run("/bin/launchctl", ["print", "system"], timeout: 20)
        async let guiDisabled = CommandRunner.run("/bin/launchctl", ["print-disabled", "gui/\(uid)"], timeout: 10)
        async let sysDisabled = CommandRunner.run("/bin/launchctl", ["print-disabled", "system"], timeout: 10)
        async let userList = CommandRunner.run("/bin/launchctl", ["list"], timeout: 10)
        let (gp, sp, gd, sd, ul) = await (guiPrint, sysPrint, guiDisabled, sysDisabled, userList)
        return merge(items: readPlists(includeSystem: includeSystem),
                     guiServices: LaunchctlParser.domainServices(gp.stdout),
                     systemServices: LaunchctlParser.domainServices(sp.stdout),
                     guiDisabled: LaunchctlParser.printDisabled(gd.stdout),
                     systemDisabled: LaunchctlParser.printDisabled(sd.stdout),
                     userList: LaunchctlParser.list(ul.stdout))
    }

    static func readPlists(includeSystem: Bool) -> [LaunchItem] {
        var out: [LaunchItem] = []
        let fm = FileManager.default
        for domain in LaunchDomain.allCases where includeSystem || !domain.isSystem {
            guard let files = try? fm.contentsOfDirectory(atPath: domain.directory) else { continue }
            for f in files where f.hasSuffix(".plist") {
                let url = URL(fileURLWithPath: domain.directory).appendingPathComponent(f)
                guard let data = try? Data(contentsOf: url), var item = LaunchPlist.parse(data, url: url, domain: domain) else { continue }
                if let attrs = try? fm.attributesOfItem(atPath: url.path) {
                    if let perm = attrs[.posixPermissions] as? NSNumber { item.plistWorldWritable = perm.intValue & 0o002 != 0 }
                    item.plistCreated = attrs[.creationDate] as? Date
                }
                if !domain.isSystem, let exe = item.executable, exe.hasPrefix("/") {
                    let info = CodeSigning.info(path: item.owningApp ?? exe)
                    item.teamID = info.teamID
                    item.signature = info.kind
                    item.vendor = info.developer ?? ServiceKnowledge.vendor(fromLabel: item.label)
                    if info.kind == .apple { item.isApple = true }
                } else {
                    item.vendor = domain.isSystem ? "Apple" : ServiceKnowledge.vendor(fromLabel: item.label)
                }
                out.append(item)
            }
        }
        return out
    }

    /// Pure merge of plist items and launchctl state.
    static func merge(items: [LaunchItem],
                      guiServices: [(pid: Int32?, status: Int32?, label: String)],
                      systemServices: [(pid: Int32?, status: Int32?, label: String)],
                      guiDisabled: [String: Bool], systemDisabled: [String: Bool],
                      userList: [(pid: Int32?, status: Int32, label: String)]) -> [LaunchItem] {
        var gui: [String: (pid: Int32?, status: Int32?)] = [:]
        for s in guiServices { gui[s.label] = (s.pid, s.status) }
        for s in userList where gui[s.label] == nil { gui[s.label] = (s.pid, s.status) }
        var sys: [String: (pid: Int32?, status: Int32?)] = [:]
        for s in systemServices { sys[s.label] = (s.pid, s.status) }
        var seen = Set<String>()
        var out: [LaunchItem] = []
        for var item in items {
            guard !seen.contains(item.id) else { continue }
            seen.insert(item.id)
            let state = item.domain.isDaemon ? sys[item.label] : gui[item.label]
            if let state {
                item.loaded = true
                item.pid = state.pid
                item.lastExitStatus = state.status
            }
            let db = item.domain.isDaemon ? systemDisabled : guiDisabled
            if let d = db[item.label] { item.disabled = d }
            out.append(item)
        }
        return out
    }
}
