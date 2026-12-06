import Foundation
import CheckupCore

/// This module's files in the diagnostic package. Other modules add their own through their descriptors.
enum SystemInfoDiagnostics {
    static var all: [DiagnosticContribution] {
        [
            DiagnosticContribution(id: "system-info.hardware",
                                   title: { L.s("sysinfo.diag.hardware", "Hardware information") },
                                   detail: { L.s("sysinfo.diag.hardwareDetail", "Machine, chip, memory, storage, displays, ports and peripherals (hardware_info.txt, system-info.json)") },
                                   produce: { folder, _ in await hardware(folder) }),
            DiagnosticContribution(id: "system-info.profiler",
                                   title: { L.s("sysinfo.diag.profiler", "System profile") },
                                   detail: { L.s("sysinfo.diag.profilerDetail", "Apple's System Information report, short form (system_profiler.txt)") },
                                   produce: { folder, _ in await profiler(folder) }),
            DiagnosticContribution(id: "system-info.summary",
                                   title: { L.s("sysinfo.diag.summary", "System summary") },
                                   detail: { L.s("sysinfo.diag.summaryDetail", "macOS version, protections (SIP, FileVault, Gatekeeper, firewall) and installed apps") },
                                   produce: { folder, _ in await summary(folder) }),
            DiagnosticContribution(id: "system-info.raw",
                                   title: { L.s("sysinfo.diag.raw", "Raw diagnostic commands") },
                                   detail: { L.s("sysinfo.diag.rawDetail", "sysctl, diskutil, df, vm_stat, top, pmset: unedited output for manual review") },
                                   produce: { folder, _ in await raw(folder) }),
            DiagnosticContribution(id: "system-info.macos-logs",
                                   title: { L.s("sysinfo.diag.macosLogs", "macOS logs") },
                                   detail: { L.s("sysinfo.diag.macosLogsDetail", "End of the installer log and the recorded shutdown causes") },
                                   produce: { folder, _ in await macOSLogs(folder) }),
            DiagnosticContribution(id: "system-info.app-log",
                                   title: { L.s("sysinfo.diag.appLog", "Mac Checkup log and sensor history") },
                                   detail: { L.s("sysinfo.diag.appLogDetail", "The app's own log files of the last days and sensor CSV files") },
                                   produce: { folder, _ in appLogs(folder) }),
            DiagnosticContribution(id: "system-info.settings",
                                   title: { L.s("sysinfo.diag.settings", "Mac Checkup settings") },
                                   detail: { L.s("sysinfo.diag.settingsDetail", "The app's settings (settings.json)") },
                                   produce: { folder, _ in settings(folder) }),
            DiagnosticContribution(id: protectedID,
                                   title: { L.s("sysinfo.diag.protected", "Protected system data") },
                                   detail: { L.s("sysinfo.diag.protectedDetail", "Background items database, Wi-Fi log and system log, which only an administrator can read. Asks for your administrator password once.") },
                                   needsAdmin: true,
                                   produce: { folder, _ in await protectedData(folder) }),
        ]
    }

    // MARK: protected data (admin once)

    static let protectedID = "system-info.protected"

    /// Read-only commands run in ONE administrator prompt. Each output goes to its own file under protected/.
    static let protectedCommands: [(file: String, executable: String, arguments: [String])] = [
        ("background_items_dumpbtm.txt", "/usr/bin/sfltool", ["dumpbtm"]),
        ("wifi_log_tail.txt", "/usr/bin/tail", ["-n", "3000", "/var/log/wifi.log"]),
        ("system_log_tail.txt", "/usr/bin/tail", ["-n", "3000", "/var/log/system.log"]),
        ("diagnostic_reports_listing.txt", "/bin/ls", ["-la", "/Library/Logs/DiagnosticReports"]),
    ]

    static let fileMarker = "@@MACCHECKUP-FILE "

    /// The shell script run with administrator privileges (read-only; each output capped so the total stays under
    /// the 8 MB output limit of `CommandRunner`).
    static var protectedScript: String {
        protectedCommands.map { c in
            "echo " + CommandRunner.shellQuote(fileMarker + c.file) + "; "
                + CommandRunner.shellCommand(c.executable, c.arguments) + " 2>&1 | /usr/bin/head -c 1500000; echo"
        }.joined(separator: "; ")
    }

    /// Commands as the user sees them in the package window.
    static var protectedCommandList: [String] {
        protectedCommands.map { ([$0.executable] + $0.arguments).joined(separator: " ") }
    }

    /// Pure: splits the combined admin output into (file name, content). `do shell script` returns CR line
    /// endings, which are turned back into LF.
    static func splitProtectedOutput(_ raw: String) -> [(file: String, text: String)] {
        let text = raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        var out: [(String, String)] = []
        var current: String?
        var lines: [Substring] = []
        func flush() {
            if let c = current { out.append((c, lines.joined(separator: "\n").trimmingCharacters(in: .newlines) + "\n")) }
            lines = []
        }
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix(fileMarker) {
                flush()
                let name = String(line.dropFirst(fileMarker.count)).trimmingCharacters(in: .whitespaces)
                // Only the names we asked for; never a path.
                current = protectedCommands.contains(where: { $0.file == name }) ? name : nil
            } else {
                lines.append(line)
            }
        }
        flush()
        return out
    }

    static func protectedData(_ folder: URL) async {
        let r = await CommandRunner.runAdmin(script: protectedScript,
                                             prompt: L.s("sysinfo.diag.protectedPrompt", "Mac Checkup wants to read protected logs for the diagnostic package."),
                                             timeout: 110)
        if r.cancelledByUser || !r.ok {
            let reason = r.cancelledByUser
                ? L.s("sysinfo.diag.protectedCancelled", "Skipped: needs administrator. The password prompt was cancelled.")
                : L.s("sysinfo.diag.protectedFailed", "Skipped: needs administrator. The protected data could not be read.")
            write(reason + "\n" + (r.stderr.isEmpty ? "" : "\n" + r.stderr + "\n"), folder, "protected/README.txt")
            return
        }
        let parts = splitProtectedOutput(r.stdout)
        if parts.isEmpty { write("(no output)\n", folder, "protected/README.txt") }
        for p in parts { write(p.text, folder, "protected/" + p.file) }
    }

    static func write(_ text: String, _ folder: URL, _ name: String) {
        let url = folder.appendingPathComponent(name)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        do { try text.write(to: url, atomically: true, encoding: .utf8) } catch { AppLog.swallowed(error) }
    }

    /// "$ command args" followed by its output (or the reason it could not run).
    static func commandBlock(_ exe: String, _ args: [String], timeout: TimeInterval = 30, maxBytes: Int = 4 * 1024 * 1024) async -> String {
        let r = await CommandRunner.run(exe, args, timeout: timeout, maxOutputBytes: maxBytes)
        var s = "$ " + ([exe] + args).joined(separator: " ") + "\n"
        if r.launchFailed { return s + "(not available on this Mac)\n\n" }
        s += r.stdout
        if !r.stderr.isEmpty { s += "\n[stderr]\n" + r.stderr }
        if r.timedOut { s += "\n(stopped after \(Int(timeout)) s)" }
        if r.truncated { s += "\n(output cut)" }
        return s + "\n\n"
    }

    static func hardware(_ folder: URL) async {
        let inv = await InventoryStore.shared.inventoryForReport()
        write(HardwareReport.plainText(inv, branding: .current), folder, "hardware_info.txt")
        do {
            let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]; enc.dateEncodingStrategy = .iso8601
            try enc.encode(inv).write(to: folder.appendingPathComponent("system-info.json"))
        } catch { AppLog.swallowed(error) }
    }

    static func profiler(_ folder: URL) async {
        write(await commandBlock("/usr/sbin/system_profiler", ["-detailLevel", "mini"], timeout: 90), folder, "system_profiler.txt")
    }

    static func summary(_ folder: URL) async {
        var s = ""
        s += await commandBlock("/usr/bin/sw_vers", [])
        s += await commandBlock("/usr/bin/csrutil", ["status"])
        s += await commandBlock("/usr/bin/fdesetup", ["status"])
        s += await commandBlock("/usr/sbin/spctl", ["--status"])
        s += await commandBlock("/usr/libexec/ApplicationFirewall/socketfilterfw", ["--getglobalstate"])
        s += await commandBlock("/usr/sbin/system_profiler", ["SPiBridgeDataType"], timeout: 30)
        let apps = ((try? FileManager.default.contentsOfDirectory(atPath: "/Applications")) ?? []).filter { $0.hasSuffix(".app") }.sorted()
        s += "Installed apps in /Applications (\(apps.count)):\n" + apps.map { "- " + $0 }.joined(separator: "\n") + "\n"
        write(s, folder, "system_summary.txt")
    }

    static func raw(_ folder: URL) async {
        var s = ""
        s += await commandBlock("/usr/sbin/sysctl", ["hw", "machdep.cpu", "kern.osversion", "kern.osproductversion", "kern.boottime"])
        s += await commandBlock("/usr/sbin/diskutil", ["list"])
        s += await commandBlock("/usr/sbin/diskutil", ["apfs", "list"])
        s += await commandBlock("/bin/df", ["-h"])
        s += await commandBlock("/usr/bin/vm_stat", [])
        s += await commandBlock("/usr/bin/top", ["-l", "1", "-n", "15", "-o", "cpu"], timeout: 20)
        s += await commandBlock("/usr/bin/pmset", ["-g"])
        s += await commandBlock("/usr/bin/pmset", ["-g", "assertions"])
        s += await commandBlock("/usr/bin/kmutil", ["showloaded"], timeout: 60)
        s += await commandBlock("/usr/bin/systemextensionsctl", ["list"])
        write(s, folder, "raw_commands.txt")
    }

    static func macOSLogs(_ folder: URL) async {
        // Last 2000 lines of the installer log (readable by every user).
        if let data = FileManager.default.contents(atPath: "/var/log/install.log"), let text = String(data: data.suffix(4 * 1024 * 1024), encoding: .utf8) {
            write(text.split(separator: "\n", omittingEmptySubsequences: false).suffix(2000).joined(separator: "\n"), folder, "macos_logs/install_log_tail.txt")
        } else {
            write("(install.log is not readable)\n", folder, "macos_logs/install_log_tail.txt")
        }
        let r = await CommandRunner.run("/usr/bin/pmset", ["-g", "log"], timeout: 60, maxOutputBytes: 32 * 1024 * 1024)
        let causes = shutdownCauses(r.stdout)
        write(causes.isEmpty ? "(no shutdown causes recorded)\n" : causes.joined(separator: "\n") + "\n", folder, "macos_logs/shutdown_causes.txt")
    }

    /// Pure: "Shutdown Cause" lines from `pmset -g log`.
    static func shutdownCauses(_ log: String) -> [String] {
        log.split(separator: "\n").filter { $0.localizedCaseInsensitiveContains("shutdown cause") }.suffix(50).map(String.init)
    }

    static func appLogs(_ folder: URL) {
        let fm = FileManager.default
        let dest = folder.appendingPathComponent("app_logs")
        try? fm.createDirectory(at: dest, withIntermediateDirectories: true)
        let files = ((try? fm.contentsOfDirectory(at: AppPaths.logs, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
            .filter { ["log", "csv", "txt"].contains($0.pathExtension.lowercased()) }
            .sorted { ((try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) > ((try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }
        for f in files.prefix(6) { try? fm.copyItem(at: f, to: dest.appendingPathComponent(f.lastPathComponent)) }
        if files.isEmpty { write("(no log files yet)\n", folder, "app_logs/README.txt") }
    }

    static func settings(_ folder: URL) {
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]; enc.dateEncodingStrategy = .iso8601
        if let data = try? enc.encode(SettingsStore.shared.settings) {
            try? data.write(to: folder.appendingPathComponent("settings.json"))
        }
    }
}
