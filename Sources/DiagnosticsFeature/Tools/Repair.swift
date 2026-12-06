import Foundation
import AppKit
import CheckupCore

public struct RepairOutcome: Equatable, Sendable {
    public var severity: Severity
    public var message: String
    public var raw: String
}

/// One row of the "Repair macOS" card.
public struct RepairAction: Identifiable {
    public var id: String
    public var title: String
    public var explanation: String
    public var duration: String
    public var needsAdmin: Bool
    /// Shown in the confirmation (exact commands).
    public var commands: [String]
    public var confirmText: String
    public var destructive = false
    /// Guidance-only rows (cannot be started from the app).
    public var guideOnly = false
    public var available = true
    public var run: ((@escaping @Sendable (String) -> Void) async -> RepairOutcome)?
}

public enum Repair {
    static let lsregister = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

    // MARK: Pure interpreters

    /// SIP + authenticated root + sealed snapshot → plain result.
    public static func interpretIntegrity(csrutil: String, authenticatedRoot: String, diskInfo: String) -> (Severity, String) {
        let sip = csrutil.lowercased().contains("status: enabled")
        let auth = authenticatedRoot.lowercased().contains("status: enabled")
        let sealed = diskInfo.range(of: #"Sealed:\s+Yes"#, options: .regularExpression) != nil
        if sip && auth && sealed { return (.ok, L.s("diag.repair.integrity.ok", "macOS system files are intact: the system volume is sealed and System Integrity Protection is on.")) }
        if !sealed && diskInfo.range(of: #"Sealed:\s+(No|Broken)"#, options: .regularExpression) != nil {
            return (.critical, L.s("diag.repair.integrity.broken", "The system seal is broken. Reinstall macOS from Recovery to restore the signed system (your files are kept)."))
        }
        if !sip || !auth { return (.warning, L.s("diag.repair.integrity.off", "System protections are turned off. Unless you turned them off on purpose, turn them back on from Recovery (csrutil enable).")) }
        return (.info, L.s("diag.repair.integrity.unknown", "The seal status could not be read. Protections are on."))
    }

    /// `diskutil verifyVolume` output → plain result.
    public static func interpretVerify(_ output: String, exitCode: Int32) -> (Severity, String) {
        let l = output.lowercased()
        if l.contains("appears to be ok") && exitCode == 0 { return (.ok, L.s("diag.repair.verify.ok", "The startup disk appears to be OK.")) }
        if l.contains("unable to unmount") || l.contains("resource busy") {
            return (.info, L.s("diag.repair.verify.busy", "The check could not finish while the disk is in use. Run First Aid from Recovery for a complete check."))
        }
        if exitCode != 0 || l.contains("error") || l.contains("corrupt") || l.contains("needs to be repaired") {
            return (.critical, L.s("diag.repair.verify.problems", "Problems were found. The startup disk can only be repaired from Recovery: shut down, hold the power button, choose Options, then Disk Utility > First Aid."))
        }
        return (.ok, L.s("diag.repair.verify.ok", "The startup disk appears to be OK."))
    }

    /// Progress percentage from a diskutil line such as "Progress: 45%" or "[ 45%..".
    public static func progress(in line: String) -> Int? {
        guard let m = PanicParser.firstMatch(#"(\d{1,3})\s?%"#, in: line), let v = Int(m[1]), v <= 100 else { return nil }
        return v
    }

    // MARK: Catalogue

    public static var actions: [RepairAction] {
        var list: [RepairAction] = []
        list.append(RepairAction(id: "integrity", title: L.s("diag.repair.integrity", "Check system integrity"),
                                 explanation: L.s("diag.repair.integrity.x", "Confirms macOS runs from its sealed, signed system and that System Integrity Protection is on (the 'check system files' analog)."),
                                 duration: L.s("diag.repair.secs", "a few seconds"), needsAdmin: false,
                                 commands: ["/usr/bin/csrutil status", "/usr/bin/csrutil authenticated-root status", "/usr/sbin/diskutil info /"],
                                 confirmText: "", run: { out in
            async let a = CommandRunner.run("/usr/bin/csrutil", ["status"], timeout: 15)
            async let b = CommandRunner.run("/usr/bin/csrutil", ["authenticated-root", "status"], timeout: 15)
            async let c = CommandRunner.run("/usr/sbin/diskutil", ["info", "/"], timeout: 20)
            let (r1, r2, r3) = await (a, b, c)
            let raw = [r1.stdout, r2.stdout, r3.stdout.split(separator: "\n").filter { $0.contains("Seal") || $0.contains("Snapshot") }.joined(separator: "\n")].joined(separator: "\n")
            out(raw)
            let (sev, msg) = interpretIntegrity(csrutil: r1.stdout, authenticatedRoot: r2.stdout, diskInfo: r3.stdout)
            return RepairOutcome(severity: sev, message: msg, raw: raw)
        }))
        list.append(RepairAction(id: "verify", title: L.s("diag.repair.verify", "Verify the startup disk (First Aid)"),
                                 explanation: L.s("diag.repair.verify.x", "Checks the file system of the startup disk while you keep working. The Mac may pause for a moment."),
                                 duration: L.s("diag.repair.mins", "1–5 minutes"), needsAdmin: false,
                                 commands: ["/usr/sbin/diskutil verifyVolume /"],
                                 confirmText: L.s("diag.repair.verify.confirm", "The check reads the whole file system. Other apps may freeze briefly. Nothing is changed."), run: { out in
            var lines: [String] = []
            for await line in CommandRunner.stream("/usr/sbin/diskutil", ["verifyVolume", "/"], timeout: 900) { lines.append(line); out(line) }
            let raw = lines.joined(separator: "\n")
            let failed = raw.lowercased().contains("error:") || raw.contains("exit code")
            let (sev, msg) = interpretVerify(raw, exitCode: failed ? 1 : 0)
            return RepairOutcome(severity: sev, message: msg, raw: raw)
        }))
        list.append(RepairAction(id: "reinstall", title: L.s("diag.repair.reinstall", "Reinstall macOS over the top"),
                                 explanation: L.s("diag.repair.reinstall.x", "Replaces the system with a fresh copy and keeps your files, apps and settings. Start it from Recovery: shut down, hold the power button until 'Loading startup options' appears, choose Options, then Reinstall macOS."),
                                 duration: L.s("diag.repair.hour", "about an hour"), needsAdmin: false, commands: [], confirmText: "", guideOnly: true))
        list.append(RepairAction(id: "icons", title: L.s("diag.repair.icons", "Rebuild icon and 'Open With' caches"),
                                 explanation: L.s("diag.repair.icons.x", "Fixes blank or wrong icons, duplicate apps in 'Open With' and files opening in the wrong app. Finder and the Dock restart; the icon cache is fully rebuilt after the next restart."),
                                 duration: L.s("diag.repair.minute", "about a minute"), needsAdmin: true,
                                 commands: ["\(lsregister) -r -f -domain local -domain system -domain user", "/bin/rm -rf /Library/Caches/com.apple.iconservices.store", "/usr/bin/qlmanage -r cache", "/usr/bin/killall Dock Finder"],
                                 confirmText: L.s("diag.repair.icons.confirm", "Finder and the Dock will restart. Windows of Finder close; nothing else is lost."), destructive: true, run: { out in
            let a = await CommandRunner.run(lsregister, ["-r", "-f", "-domain", "local", "-domain", "system", "-domain", "user"], timeout: 300)
            out(a.stdout + a.stderr)
            let b = await CommandRunner.runAdmin(script: "/bin/rm -rf /Library/Caches/com.apple.iconservices.store", prompt: L.s("diag.repair.adminPrompt", "Mac Checkup wants to run a repair step."))
            _ = await CommandRunner.run("/usr/bin/qlmanage", ["-r", "cache"], timeout: 30)
            _ = await CommandRunner.run("/usr/bin/killall", ["Dock", "Finder"], timeout: 10)
            if b.cancelledByUser { return RepairOutcome(severity: .info, message: L.s("diag.repair.icons.partial", "Launch Services was rebuilt; the icon cache was left alone because the administrator prompt was cancelled."), raw: a.stdout) }
            return RepairOutcome(severity: .ok, message: L.s("diag.repair.icons.ok", "Caches rebuilt. Restart the Mac to finish rebuilding icons."), raw: a.stdout + a.stderr)
        }))
        list.append(RepairAction(id: "spotlight", title: L.s("diag.repair.spotlight", "Rebuild the Spotlight index"),
                                 explanation: L.s("diag.repair.spotlight.x", "Use it when search finds nothing or is very slow. Indexing runs in the background for up to a few hours; it cannot be undone and does not need to be."),
                                 duration: L.s("diag.repair.hours", "minutes to hours in the background"), needsAdmin: true,
                                 commands: ["/usr/bin/mdutil -E /"], confirmText: L.s("diag.repair.spotlight.confirm", "Search results will be incomplete until indexing finishes."), run: { out in
            let r = await CommandRunner.runAdmin(script: "/usr/bin/mdutil -E /")
            out(r.stdout + r.stderr)
            return outcome(r, ok: L.s("diag.repair.spotlight.ok", "Spotlight is rebuilding its index in the background."))
        }))
        list.append(RepairAction(id: "softwareupdate", title: L.s("diag.repair.su", "Reset software update"),
                                 explanation: L.s("diag.repair.su.x", "For updates that hang or never appear: restarts the update service and checks again with Apple."),
                                 duration: L.s("diag.repair.minute", "about a minute"), needsAdmin: true,
                                 commands: ["/bin/launchctl kickstart -k system/com.apple.softwareupdated", "/usr/sbin/softwareupdate --list"],
                                 confirmText: "", run: { out in
            let r = await CommandRunner.runAdmin(script: "/bin/launchctl kickstart -k system/com.apple.softwareupdated")
            if r.cancelledByUser { return outcome(r, ok: "") }
            let l = await CommandRunner.run("/usr/sbin/softwareupdate", ["--list"], timeout: 180)
            out(l.stdout + l.stderr)
            return RepairOutcome(severity: .ok, message: L.s("diag.repair.su.ok", "The update service was restarted and the list of updates refreshed."), raw: l.stdout + l.stderr)
        }))
        list.append(RepairAction(id: "print", title: L.s("diag.repair.print", "Reset the print queue"),
                                 explanation: L.s("diag.repair.print.x", "Cancels every waiting print job and restarts the print service. Documents waiting to print are lost. Printers stay set up."),
                                 duration: L.s("diag.repair.secs", "a few seconds"), needsAdmin: true,
                                 commands: ["/usr/bin/cancel -a -x", "/bin/launchctl kickstart -k system/org.cups.cupsd"],
                                 confirmText: L.s("diag.repair.print.confirm", "Every waiting print job is deleted."), destructive: true, run: { out in
            let r = await CommandRunner.runAdmin(script: "/usr/bin/cancel -a -x; /bin/launchctl kickstart -k system/org.cups.cupsd")
            out(r.stdout + r.stderr)
            return outcome(r, ok: L.s("diag.repair.print.ok", "Print queue emptied and the print service restarted."))
        }))
        list.append(RepairAction(id: "dns", title: L.s("diag.repair.dns", "Flush DNS cache"),
                                 explanation: L.s("diag.repair.dns.x", "Clears saved web addresses. Helps when a site opens on other devices but not on this Mac."),
                                 duration: L.s("diag.repair.secs", "a few seconds"), needsAdmin: true,
                                 commands: ["/usr/bin/dscacheutil -flushcache", "/usr/bin/killall -HUP mDNSResponder"], confirmText: "", run: { out in
            let r = await CommandRunner.runAdmin(script: "/usr/bin/dscacheutil -flushcache; /usr/bin/killall -HUP mDNSResponder")
            out(r.stdout + r.stderr)
            return outcome(r, ok: L.s("diag.repair.dns.ok", "DNS cache flushed."))
        }))
        list.append(RepairAction(id: "fonts", title: L.s("diag.repair.fonts", "Reset the font cache"),
                                 explanation: L.s("diag.repair.fonts.x", "Fixes garbled or missing text in apps. Restart the Mac afterwards."),
                                 duration: L.s("diag.repair.secs", "a few seconds"), needsAdmin: false,
                                 commands: ["/usr/bin/atsutil databases -removeUser"],
                                 confirmText: L.s("diag.repair.fonts.confirm", "Your font cache is deleted and rebuilt at the next login. Fonts themselves are not removed."), destructive: true,
                                 available: FileManager.default.isExecutableFile(atPath: "/usr/bin/atsutil"), run: { out in
            let r = await CommandRunner.run("/usr/bin/atsutil", ["databases", "-removeUser"], timeout: 60)
            out(r.stdout + r.stderr)
            return outcome(r, ok: L.s("diag.repair.fonts.ok", "Font cache removed. Restart the Mac to finish."))
        }))
        list.append(RepairAction(id: "restart-ui", title: L.s("diag.repair.ui", "Restart Finder, Dock and menu bar"),
                                 explanation: L.s("diag.repair.ui.x", "Quick fix when the Dock, Finder or menu bar stop responding."),
                                 duration: L.s("diag.repair.secs", "a few seconds"), needsAdmin: false,
                                 commands: ["/usr/bin/killall Finder Dock SystemUIServer"], confirmText: "", run: { out in
            let r = await CommandRunner.run("/usr/bin/killall", ["Finder", "Dock", "SystemUIServer"], timeout: 10)
            out(r.stdout + r.stderr)
            return RepairOutcome(severity: .ok, message: L.s("diag.repair.ui.ok", "Finder, Dock and the menu bar were restarted."), raw: r.stdout)
        }))
        if FileManager.default.isExecutableFile(atPath: "/usr/sbin/periodic") {
            list.append(RepairAction(id: "periodic", title: L.s("diag.repair.periodic", "Run maintenance scripts"),
                                     explanation: L.s("diag.repair.periodic.x", "Runs the daily, weekly and monthly maintenance scripts now."),
                                     duration: L.s("diag.repair.minute", "about a minute"), needsAdmin: true,
                                     commands: ["/usr/sbin/periodic daily weekly monthly"], confirmText: "", run: { out in
                let r = await CommandRunner.runAdmin(script: "/usr/sbin/periodic daily weekly monthly")
                out(r.stdout + r.stderr)
                return outcome(r, ok: L.s("diag.repair.periodic.ok", "Maintenance scripts finished."))
            }))
        }
        return list
    }

    static func outcome(_ r: CommandResult, ok: String) -> RepairOutcome {
        if r.cancelledByUser { return RepairOutcome(severity: .info, message: L.s("diag.repair.cancelled", "Nothing was changed: the administrator prompt was cancelled."), raw: "") }
        if r.ok { return RepairOutcome(severity: .ok, message: ok, raw: r.stdout + r.stderr) }
        return RepairOutcome(severity: .warning, message: L.s("diag.repair.failed", "The step did not finish. Restart the Mac and try again; the tool output is below."), raw: r.stdout + r.stderr)
    }

    /// Removes the quarantine flag from an app the user picked, after a strong warning.
    @MainActor
    static func clearQuarantine() async -> RepairOutcome? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.message = L.s("diag.repair.quarantine.pick", "Choose the app that macOS says is damaged or cannot be opened")
        guard panel.runModal() == .OK, let app = panel.url else { return nil }
        guard Confirm.ask(title: L.s("diag.repair.quarantine.title", "Remove the download warning from {0}?", app.lastPathComponent),
                          message: L.s("diag.repair.quarantine.warn", "macOS checks downloaded apps before the first start. Removing this flag skips that check. Only do this for apps from a source you trust: a really damaged or harmful app will not be fixed by this."),
                          details: [CommandRunner.shellCommand("/usr/bin/xattr", ["-dr", "com.apple.quarantine", app.path])],
                          confirmTitle: L.s("diag.repair.quarantine.go", "Remove the flag"), destructive: true) else { return nil }
        var r = await CommandRunner.run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", app.path], timeout: 60)
        if !r.ok { r = await CommandRunner.runAdmin(script: CommandRunner.shellCommand("/usr/bin/xattr", ["-dr", "com.apple.quarantine", app.path])) }
        ActivityLog.shared.add(tool: L.s("diag.repair.quarantine.tool", "Download warning removed"), note: app.lastPathComponent, kind: r.ok ? .ok : .warn)
        return outcome(r, ok: L.s("diag.repair.quarantine.ok", "The flag was removed. Try opening the app again."))
    }
}

/// Runs repair actions and keeps their live output across navigation.
public final class RepairStore: ObservableObject {
    public static let shared = RepairStore()
    @Published public var running: String?
    @Published public var output: [String: String] = [:]
    @Published public var progress: [String: Int] = [:]
    @Published public var results: [String: RepairOutcome] = [:]

    @MainActor
    func run(_ a: RepairAction) {
        guard running == nil, let run = a.run else { return }
        if !a.confirmText.isEmpty || a.needsAdmin {
            let msg = [a.confirmText, L.s("diag.repair.duration", "Takes {0}.", a.duration)].filter { !$0.isEmpty }.joined(separator: " ")
            guard Confirm.ask(title: a.title, message: msg, details: a.commands, confirmTitle: L.s("diag.repair.run", "Run"), destructive: a.destructive) else { return }
        }
        running = a.id; output[a.id] = ""; results[a.id] = nil; progress[a.id] = nil
        AppRouter.shared.setTestRunning(true, on: .tools)
        let id = a.id
        Task {
            let res = await run { line in
                DispatchQueue.main.async {
                    let cur = RepairStore.shared.output[id] ?? ""
                    RepairStore.shared.output[id] = String((cur + line + "\n").suffix(40_000))
                    if let p = Repair.progress(in: line) { RepairStore.shared.progress[id] = p }
                }
            }
            await MainActor.run {
                self.results[id] = res
                self.running = nil
                AppRouter.shared.setTestRunning(false, on: .tools)
                if !res.message.isEmpty {
                    ActivityLog.shared.add(tool: a.title, note: res.message, kind: res.severity >= .warning ? .warn : res.severity == .info ? .info : .ok)
                }
            }
        }
    }
}
