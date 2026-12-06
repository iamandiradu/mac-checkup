import Foundation
import CheckupCore

/// A curated one-click command: fixed absolute executable and argument array (no shell).
public struct ShellAction: Identifiable {
    public var id: String
    public var title: String
    public var explanation: String
    public var executable: String
    public var arguments: [String]
    public var needsAdmin: Bool
    public var changesSystem: Bool
    /// Inverse command for changing actions (journalled).
    public var inverse: [String]? = nil
    public var commandLine: String { ([executable] + arguments).joined(separator: " ") }
}

public enum ShellActions {
    static let shellMetacharacters: Set<Character> = [";", "|", "&", "$", "`", ">", "<", "(", ")", "{", "}", "*", "?", "!", "\\", "\n"]

    public static var catalogue: [ShellAction] {
        let home = NSHomeDirectory()
        return [
            ShellAction(id: "uptime", title: L.s("diag.sh.uptime", "Uptime and load"), explanation: L.s("diag.sh.uptime.x", "How long the Mac has been running and how busy it is."),
                        executable: "/usr/bin/uptime", arguments: [], needsAdmin: false, changesSystem: false),
            ShellAction(id: "version", title: L.s("diag.sh.version", "macOS and kernel version"), explanation: L.s("diag.sh.version.x", "Exact macOS build and kernel version."),
                        executable: "/usr/bin/sw_vers", arguments: [], needsAdmin: false, changesSystem: false),
            ShellAction(id: "kernel", title: L.s("diag.sh.kernel", "Kernel details"), explanation: L.s("diag.sh.kernel.x", "The kernel build string, useful when reporting a panic."),
                        executable: "/usr/bin/uname", arguments: ["-a"], needsAdmin: false, changesSystem: false),
            ShellAction(id: "ports", title: L.s("diag.sh.ports", "Apps listening for connections"), explanation: L.s("diag.sh.ports.x", "Programs of yours that accept network connections (open ports)."),
                        executable: "/usr/sbin/lsof", arguments: ["-nP", "-iTCP", "-sTCP:LISTEN"], needsAdmin: false, changesSystem: false),
            ShellAction(id: "largest", title: L.s("diag.sh.largest", "Largest folders in your home"), explanation: L.s("diag.sh.largest.x", "Size of each folder in your home folder (can take a minute)."),
                        executable: "/usr/bin/du", arguments: ["-h", "-d", "1", home], needsAdmin: false, changesSystem: false),
            ShellAction(id: "disk", title: L.s("diag.sh.disk", "Free space on all volumes"), explanation: L.s("diag.sh.disk.x", "Used and free space of every mounted volume."),
                        executable: "/bin/df", arguments: ["-h"], needsAdmin: false, changesSystem: false),
            ShellAction(id: "memory", title: L.s("diag.sh.memory", "Memory statistics"), explanation: L.s("diag.sh.memory.x", "Raw memory counters (pages free, compressed, swapped)."),
                        executable: "/usr/bin/vm_stat", arguments: [], needsAdmin: false, changesSystem: false),
            ShellAction(id: "updates", title: L.s("diag.sh.updates", "List available software updates"), explanation: L.s("diag.sh.updates.x", "Asks Apple which macOS updates are available (uses the internet)."),
                        executable: "/usr/sbin/softwareupdate", arguments: ["--list"], needsAdmin: false, changesSystem: false),
            ShellAction(id: "wifi", title: L.s("diag.sh.wifi", "Wi-Fi details"), explanation: L.s("diag.sh.wifi.x", "Current Wi-Fi network, signal and channel."),
                        executable: "/usr/sbin/system_profiler", arguments: ["SPAirPortDataType"], needsAdmin: false, changesSystem: false),
            ShellAction(id: "battery", title: L.s("diag.sh.battery", "Battery cycle count and condition"), explanation: L.s("diag.sh.battery.x", "Battery health as reported by macOS."),
                        executable: "/usr/sbin/system_profiler", arguments: ["SPPowerDataType"], needsAdmin: false, changesSystem: false),
            ShellAction(id: "purge", title: L.s("diag.sh.purge", "Free inactive memory (purge)"), explanation: L.s("diag.sh.purge.x", "Empties disk caches held in memory. macOS manages memory well on its own, so this rarely helps; apps may feel slower for a moment."),
                        executable: "/usr/sbin/purge", arguments: [], needsAdmin: true, changesSystem: true),
            ShellAction(id: "hidden-files", title: L.s("diag.sh.hidden", "Show hidden files in Finder"), explanation: L.s("diag.sh.hidden.x", "Finder shows files whose names start with a dot. Undo puts it back."),
                        executable: "/usr/bin/defaults", arguments: ["write", "com.apple.finder", "AppleShowAllFiles", "-bool", "true"], needsAdmin: false, changesSystem: true,
                        inverse: ["delete", "com.apple.finder", "AppleShowAllFiles"]),
            ShellAction(id: "terminal", title: L.s("diag.sh.terminal", "Open Terminal in your home folder"), explanation: L.s("diag.sh.terminal.x", "Opens the Terminal app."),
                        executable: "/usr/bin/open", arguments: ["-a", "Terminal", home], needsAdmin: false, changesSystem: false),
        ]
    }

    public static let journalKind = "diagnostics-tools.shell"
    public static func journalKey(_ id: String) -> String { "diagnostics-tools.shell.\(id)" }

    /// Preference touched by a changing action with a clean inverse (domain, key).
    static func preference(of a: ShellAction) -> (domain: String, key: String)? {
        guard a.executable == "/usr/bin/defaults", a.arguments.count >= 3, a.arguments[0] == "write" else { return nil }
        return (a.arguments[1], a.arguments[2])
    }

    /// Runs a catalogue action. Changing `defaults` actions are journalled first (original kept for Undo).
    static func execute(_ a: ShellAction, backend: PreferencesBackend = CFPreferencesBackend.shared) async -> CommandResult {
        var hadRecord = false
        if a.changesSystem, let pref = preference(of: a) {
            let original: JSONValue = backend.read(pref.domain, pref.key)?.json ?? .null
            hadRecord = await MainActor.run { ChangeJournal.shared.record(forKey: journalKey(a.id)) != nil }
            await MainActor.run {
                _ = ChangeJournal.shared.record(ChangeRecord(key: journalKey(a.id), module: DiagnosticsModule.id, kind: journalKind,
                                                             title: a.title, detail: a.commandLine,
                                                             original: .object(["domain": .string(pref.domain), "key": .string(pref.key), "value": original]),
                                                             applied: .bool(true)))
            }
        }
        let r: CommandResult
        if a.needsAdmin {
            r = await CommandRunner.runAdmin(script: CommandRunner.shellCommand(a.executable, a.arguments), timeout: 120)
        } else {
            r = await CommandRunner.run(a.executable, a.arguments, timeout: 120)
        }
        if a.changesSystem, preference(of: a) != nil {
            // A failed run keeps an older record: it still holds the value from before the first change.
            if !r.ok && !hadRecord { await MainActor.run { ChangeJournal.shared.forget(key: journalKey(a.id)) } }
            else if let agent = a.id == "hidden-files" ? "Finder" : nil { _ = await CommandRunner.run("/usr/bin/killall", [agent], timeout: 10) }
        }
        return r
    }

    /// Reverter for `diagnostics-tools.shell`: puts the preference back exactly (deletes it when it did not exist).
    static func revert(_ rec: ChangeRecord, backend: PreferencesBackend = CFPreferencesBackend.shared) async -> Bool {
        guard let o = rec.original.objectValue, let domain = o["domain"]?.stringValue, let key = o["key"]?.stringValue else { return false }
        let ok: Bool
        if let v = PrefValue.from(json: o["value"]) { ok = backend.write(domain, key, v) } else { ok = backend.delete(domain, key) }
        if ok && domain == "com.apple.finder" { _ = await CommandRunner.run("/usr/bin/killall", ["Finder"], timeout: 10) }
        return ok
    }

    /// Catalogue sanity (tests): absolute paths, no shell metacharacters in any argument.
    static func isSafe(_ a: ShellAction) -> Bool {
        a.executable.hasPrefix("/") && !a.executable.contains(" ")
            && a.arguments.allSatisfy { arg in !arg.contains(where: { shellMetacharacters.contains($0) }) }
    }
}

/// User-editable commands (shell_commands.json), run through zsh after showing the exact command.
public struct ShellCommand: Codable, Identifiable, Equatable, Sendable {
    public var id = UUID()
    public var name: String
    public var command: String
    public var asAdmin = false
}

public final class ShellCommandStore: ObservableObject {
    public static let shared = ShellCommandStore(url: AppPaths.file("shell_commands.json"))
    @Published public private(set) var commands: [ShellCommand]
    private let url: URL

    public init(url: URL) {
        self.url = url
        if let saved = AppPaths.readJSON([ShellCommand].self, from: url) { commands = saved } else { commands = Self.defaults }
    }

    static let defaults: [ShellCommand] = [
        ShellCommand(name: "Uptime", command: "uptime"),
        ShellCommand(name: "Largest folders in Home", command: "du -hd 1 ~ 2>/dev/null | sort -hr | head -15"),
        ShellCommand(name: "Wi-Fi details", command: "system_profiler SPAirPortDataType | head -40"),
        ShellCommand(name: "Battery cycle count", command: "system_profiler SPPowerDataType | grep -E 'Cycle Count|Condition|Maximum Capacity'"),
    ]

    public func save(_ c: ShellCommand) {
        if let i = commands.firstIndex(where: { $0.id == c.id }) { commands[i] = c } else { commands.append(c) }
        persist()
    }
    public func delete(_ id: UUID) { commands.removeAll { $0.id == id }; persist() }
    private func persist() { try? AppPaths.writeJSON(commands, to: url) }

    static func run(_ c: ShellCommand) async -> CommandResult {
        if c.asAdmin { return await CommandRunner.runAdmin(script: "/bin/zsh -lc " + CommandRunner.shellQuote(c.command), timeout: 120) }
        return await CommandRunner.run("/bin/zsh", ["-lc", c.command], timeout: 120)
    }
}
