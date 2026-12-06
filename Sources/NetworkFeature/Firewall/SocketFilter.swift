import Foundation
import CheckupCore

/// macOS Application Firewall state (filters INCOMING connections per app only).
struct FirewallStatus: Equatable {
    var enabled: Bool?
    var blockAll: Bool?
    var allowBuiltIn: Bool?
    var allowDownloaded: Bool?
    var stealth: Bool?
    var managed = false
}

struct FirewallAppRule: Identifiable, Equatable {
    var path: String
    var allowed: Bool
    var id: String { path }
    var name: String { ((path as NSString).lastPathComponent as NSString).deletingPathExtension }
    var bundlePath: String? {
        if let r = path.range(of: ".app/", options: .backwards) { return String(path[..<r.lowerBound]) + ".app" }
        return path.hasSuffix(".app") ? path : nil
    }
}

/// Reads and changes the Application Firewall through /usr/libexec/ApplicationFirewall/socketfilterfw.
/// Reads are unprivileged; changes need one admin prompt each (journalled, revertible).
enum SocketFilter {
    static let tool = "/usr/libexec/ApplicationFirewall/socketfilterfw"
    static let journalKind = "network.firewall"

    /// Pure parser of `--getglobalstate --getblockall --getallowsigned --getstealthmode`.
    static func parseStatus(_ text: String) -> FirewallStatus {
        var s = FirewallStatus()
        for raw in text.split(separator: "\n") {
            let l = raw.lowercased()
            if l.contains("firewall is enabled") || l.contains("state = 1") || l.contains("state = 2") { s.enabled = true }
            else if l.contains("firewall is disabled") || l.contains("state = 0") { s.enabled = false }
            if l.contains("block all") { s.blockAll = l.contains("enabled") }
            if l.contains("built-in signed") { s.allowBuiltIn = l.contains("enabled") }
            if l.contains("downloaded signed") { s.allowDownloaded = l.contains("enabled") }
            if l.contains("stealth mode") { s.stealth = l.contains(" on") || l.contains("enabled") }
            if l.contains("managed") || l.contains("configuration profile") { s.managed = true }
        }
        return s
    }

    /// Pure parser of `--listapps`.
    static func parseApps(_ text: String) -> [FirewallAppRule] {
        var out: [FirewallAppRule] = []
        var pendingPath: String?
        for raw in text.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if let colon = line.range(of: " : "), Int(line[..<colon.lowerBound].trimmingCharacters(in: .whitespaces)) != nil {
                pendingPath = String(line[colon.upperBound...]).trimmingCharacters(in: .whitespaces)
                continue
            }
            if let p = pendingPath, line.hasPrefix("(") {
                out.append(FirewallAppRule(path: p, allowed: !line.lowercased().contains("block")))
                pendingPath = nil
            }
        }
        return out
    }

    static func readStatus() async -> FirewallStatus {
        let r = await CommandRunner.run(tool, ["--getglobalstate", "--getblockall", "--getallowsigned", "--getstealthmode"], timeout: 10)
        var s = parseStatus(r.stdout + "\n" + r.stderr)
        if r.launchFailed { s.enabled = nil }
        return s
    }

    static func readApps() async -> [FirewallAppRule]? {
        let r = await CommandRunner.run(tool, ["--listapps"], timeout: 15)
        guard !r.launchFailed else { return nil }
        return parseApps(r.stdout)
    }

    /// Current rule of one path: "allow", "block" or "absent".
    static func ruleState(_ path: String, in rules: [FirewallAppRule]) -> String {
        guard let r = rules.first(where: { $0.path == path || $0.bundlePath == path }) else { return "absent" }
        return r.allowed ? "allow" : "block"
    }

    /// Commands that bring one app to a rule state. Pure (unit-tested).
    static func commands(path: String, to state: String) -> [String] {
        switch state {
        case "block": return [CommandRunner.shellCommand(tool, ["--add", path]), CommandRunner.shellCommand(tool, ["--blockapp", path])]
        case "allow": return [CommandRunner.shellCommand(tool, ["--add", path]), CommandRunner.shellCommand(tool, ["--unblockapp", path])]
        default: return [CommandRunner.shellCommand(tool, ["--remove", path])]
        }
    }

    /// Sets incoming connections of one app to allow / block (confirmed, journalled, verified, logged).
    @MainActor static func setApp(path: String, block: Bool) async -> Bool {
        let rules = await readApps() ?? []
        let original = ruleState(path, in: rules)
        let target = block ? "block" : "allow"
        let cmds = commands(path: path, to: target)
        let name = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        guard Confirm.ask(title: block ? L.s("net.fw.blockTitle", "Block incoming connections for {0}?", name) : L.s("net.fw.allowTitle", "Allow incoming connections for {0}?", name),
                          message: L.s("net.fw.changeMsg", "The macOS Application Firewall controls incoming connections only. macOS asks for an administrator password. You can undo this in Network > Firewall or Tools > History."),
                          details: cmds, confirmTitle: block ? L.s("net.fw.block", "Block incoming") : L.s("net.fw.allow", "Allow incoming"),
                          destructive: block) else { return false }
        let key = "network.firewall.app:\(path)"
        _ = ChangeJournal.shared.record(ChangeRecord(key: key, module: NetworkModule.id, kind: journalKind,
                                                     title: (block ? L.s("net.fw.block", "Block incoming") : L.s("net.fw.allow", "Allow incoming")) + ": " + name,
                                                     detail: path, original: .object(["path": .string(path), "state": .string(original)]),
                                                     applied: .object(["path": .string(path), "state": .string(target)]), needsAdmin: true))
        let r = await CommandRunner.runAdmin(script: cmds.joined(separator: " && "), prompt: L.s("net.fw.prompt", "Mac Checkup wants to change the Application Firewall."))
        if r.cancelledByUser { ChangeJournal.shared.forget(key: key); return false }
        let after = ruleState(path, in: await readApps() ?? [])
        if after != target {
            if after == original { ChangeJournal.shared.forget(key: key) }
            Confirm.inform(title: L.s("net.fw.failedTitle", "The firewall rule was not changed"),
                           message: L.s("net.fw.failed", "macOS did not accept the change. A firewall managed by your organisation (MDM) cannot be changed here.") + (r.stderr.isEmpty ? "" : "\n\n" + r.stderr))
            ActivityLog.shared.add(tool: L.s("net.tab.firewall", "Firewall"), note: name, kind: .warn)
            return false
        }
        if after == original { ChangeJournal.shared.forget(key: key) }
        ActivityLog.shared.add(tool: L.s("net.tab.firewall", "Firewall"), note: (block ? L.s("net.fw.block", "Block incoming") : L.s("net.fw.allow", "Allow incoming")) + ": " + name)
        return true
    }

    /// Global switches of the Application Firewall that can be changed from Mac Checkup.
    enum Option: String, CaseIterable {
        case global, stealth, blockAll

        /// socketfilterfw flag that sets this option.
        var flag: String {
            switch self {
            case .global: "--setglobalstate"
            case .stealth: "--setstealthmode"
            case .blockAll: "--setblockall"
            }
        }

        func current(_ s: FirewallStatus) -> Bool? {
            switch self {
            case .global: s.enabled
            case .stealth: s.stealth
            case .blockAll: s.blockAll
            }
        }
    }

    /// Command that sets one option. Pure (unit-tested).
    static func command(_ option: Option, on: Bool) -> String {
        CommandRunner.shellCommand(tool, [option.flag, on ? "on" : "off"])
    }

    /// Turns the firewall on or off (confirmed, journalled).
    @MainActor static func setEnabled(_ on: Bool) async -> Bool { await setOption(.global, on: on) }

    /// Changes one global option (confirmed, journalled, verified, logged).
    @MainActor static func setOption(_ option: Option, on: Bool) async -> Bool {
        let before = await readStatus()
        let cmd = command(option, on: on)
        let title: String, message: String, button: String, done: String
        switch option {
        case .global:
            title = on ? L.s("net.fw.onTitle", "Turn the firewall on?") : L.s("net.fw.offTitle", "Turn the firewall off?")
            message = on ? L.s("net.fw.onMsg", "Incoming connections to apps that are not allowed will be blocked.")
                         : L.s("net.fw.offMsg", "Every app will accept incoming connections from the network. Not recommended on public networks.")
            button = on ? L.s("net.fw.turnOn", "Turn on") : L.s("net.fw.turnOff", "Turn off")
            done = on ? L.s("net.fw.turnedOn", "Firewall turned on") : L.s("net.fw.turnedOff", "Firewall turned off")
        case .stealth:
            title = on ? L.s("net.fw.stealthOnTitle", "Turn stealth mode on?") : L.s("net.fw.stealthOffTitle", "Turn stealth mode off?")
            message = on ? L.s("net.fw.stealthOnMsg", "This Mac will stop answering pings and connection probes from other devices. Apps you allowed keep working.")
                         : L.s("net.fw.stealthOffMsg", "This Mac will answer pings and tell other devices when a port is closed. This makes it easier to find on the network.")
            button = on ? L.s("net.fw.turnOn", "Turn on") : L.s("net.fw.turnOff", "Turn off")
            done = on ? L.s("net.fw.stealthOnDone", "Stealth mode turned on") : L.s("net.fw.stealthOffDone", "Stealth mode turned off")
        case .blockAll:
            title = on ? L.s("net.fw.blockAllOnTitle", "Block all incoming connections?") : L.s("net.fw.blockAllOffTitle", "Stop blocking all incoming connections?")
            message = on ? L.s("net.fw.blockAllOnMsg", "Only basic services (DHCP, Bonjour, IPsec) get through. Screen Sharing, File Sharing and AirPlay to this Mac stop working.")
                         : L.s("net.fw.blockAllOffMsg", "Apps you allowed can accept incoming connections again.")
            button = on ? L.s("net.fw.turnOn", "Turn on") : L.s("net.fw.turnOff", "Turn off")
            done = on ? L.s("net.fw.blockAllOnDone", "Blocking all incoming connections") : L.s("net.fw.blockAllOffDone", "No longer blocking all incoming connections")
        }
        let weakens = (option == .global && !on) || (option == .stealth && !on)
        guard Confirm.ask(title: title, message: message + "\n\n" + L.s("net.fw.adminNote", "macOS asks for an administrator password. You can undo this in Network > Firewall or Tools > History."),
                          details: [cmd], confirmTitle: button, destructive: weakens) else { return false }
        let key = "network.firewall.\(option.rawValue)"
        let original = option.current(before).map { $0 ? "on" : "off" } ?? (on ? "off" : "on")
        _ = ChangeJournal.shared.record(ChangeRecord(key: key, module: NetworkModule.id, kind: journalKind, title: done,
                                                     original: .object(["option": .string(option.rawValue), "value": .string(original)]),
                                                     applied: .object(["option": .string(option.rawValue), "value": .string(on ? "on" : "off")]), needsAdmin: true))
        let r = await CommandRunner.runAdmin(script: cmd, prompt: L.s("net.fw.prompt", "Mac Checkup wants to change the Application Firewall."))
        if r.cancelledByUser { ChangeJournal.shared.forget(key: key); return false }
        let after = await readStatus()
        if option.current(after) != on {
            ChangeJournal.shared.forget(key: key)
            Confirm.inform(title: L.s("net.fw.failedTitle", "The firewall rule was not changed"),
                           message: L.s("net.fw.failed", "macOS did not accept the change. A firewall managed by your organisation (MDM) cannot be changed here.") + (r.stderr.isEmpty ? "" : "\n\n" + r.stderr))
            ActivityLog.shared.add(tool: L.s("net.tab.firewall", "Firewall"), note: done, kind: .warn)
            return false
        }
        if original == (on ? "on" : "off") { ChangeJournal.shared.forget(key: key) }
        ActivityLog.shared.add(tool: L.s("net.tab.firewall", "Firewall"), note: done)
        return true
    }

    /// Reverter for kind "network.firewall".
    static func revert(_ record: ChangeRecord) async -> Bool {
        // global options (older records stored {"global": "on"})
        let optionValue: (Option, String)? = {
            if let g = record.original["global"]?.stringValue { return (.global, g) }
            if let o = record.original["option"]?.stringValue.flatMap(Option.init(rawValue:)), let v = record.original["value"]?.stringValue { return (o, v) }
            return nil
        }()
        if let (option, value) = optionValue {
            let r = await CommandRunner.runAdmin(script: command(option, on: value == "on"),
                                                 prompt: L.s("net.fw.prompt", "Mac Checkup wants to change the Application Firewall."))
            if r.ok { ActivityLog.shared.add(tool: L.s("net.tab.firewall", "Firewall"), note: L.s("net.fw.reverted", "Firewall setting restored")) }
            return r.ok
        }
        guard let path = record.original["path"]?.stringValue, let state = record.original["state"]?.stringValue else { return false }
        let r = await CommandRunner.runAdmin(script: commands(path: path, to: state).joined(separator: " && "),
                                             prompt: L.s("net.fw.prompt", "Mac Checkup wants to change the Application Firewall."))
        if r.ok { ActivityLog.shared.add(tool: L.s("net.tab.firewall", "Firewall"), note: L.s("net.fw.reverted", "Firewall setting restored")) }
        return r.ok
    }

    /// Packet filter (pf): read-only, needs one admin prompt.
    static func readPF() async -> CommandResult {
        let script = [CommandRunner.shellCommand("/sbin/pfctl", ["-s", "info"]), CommandRunner.shellCommand("/sbin/pfctl", ["-s", "Anchors"]),
                      CommandRunner.shellCommand("/sbin/pfctl", ["-s", "rules"])].map { $0 + " 2>&1" }.joined(separator: "; echo; ")
        return await CommandRunner.runAdmin(script: script, prompt: L.s("net.fw.pfPrompt", "Mac Checkup wants to read the packet filter rules (read only)."))
    }
}
