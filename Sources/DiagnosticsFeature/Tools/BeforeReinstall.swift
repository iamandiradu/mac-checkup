import SwiftUI
import AppKit
import CheckupCore

/// Lists saved before erasing or servicing the Mac, and the extension inventory (driver backup analog).
enum Inventory {
    struct AppEntry: Codable, Equatable { var name: String; var version: String?; var bundleID: String?; var appStore: Bool; var path: String }

    static func apps() -> [AppEntry] {
        var out: [AppEntry] = []
        let fm = FileManager.default
        for root in ["/Applications", "/Applications/Utilities", NSHomeDirectory() + "/Applications"] {
            for name in (try? fm.contentsOfDirectory(atPath: root)) ?? [] where name.hasSuffix(".app") {
                let path = "\(root)/\(name)"
                let info = NSDictionary(contentsOfFile: path + "/Contents/Info.plist") as? [String: Any] ?? [:]
                out.append(AppEntry(name: String(name.dropLast(4)), version: info["CFBundleShortVersionString"] as? String,
                                    bundleID: info["CFBundleIdentifier"] as? String,
                                    appStore: fm.fileExists(atPath: path + "/Contents/_MASReceipt/receipt"), path: path))
            }
        }
        return out.sorted { $0.name.lowercased() < $1.name.lowercased() }
    }

    /// Pure: HTML list of extensions with search links.
    static func extensionsHTML(_ items: [ExtensionItem], macOS: String) -> String {
        var rows = ""
        for i in items {
            let q = i.bundleID.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? i.bundleID
            rows += "<tr><td>\(HTMLReport.escape(i.name))</td><td>\(HTMLReport.escape(i.bundleID))</td><td>\(HTMLReport.escape(i.version))</td>"
            rows += "<td>\(HTMLReport.escape(i.teamID ?? ""))</td><td>\(HTMLReport.escape(i.ownerApp ?? ""))</td>"
            rows += "<td><a href=\"https://duckduckgo.com/?q=\(q)\">search</a></td></tr>\n"
        }
        return """
        <!DOCTYPE html><html><head><meta charset="utf-8"><title>Extensions</title>
        <style>body{font-family:-apple-system,sans-serif;margin:24px}td,th{border-bottom:1px solid #ddd;padding:4px 8px;text-align:left}</style></head>
        <body><h1>\(HTMLReport.escape(L.s("diag.inv.title", "Third-party extensions")))</h1><p>\(HTMLReport.escape(macOS)) – \(HTMLReport.escape(Format.date(Date(), time: true)))</p>
        <p>\(HTMLReport.escape(L.s("diag.inv.note", "macOS reinstalls its own drivers. Third-party extensions live inside their apps: reinstall the app and approve the extension again in System Settings.")))</p>
        <table><tr><th>Name</th><th>Bundle ID</th><th>Version</th><th>Team</th><th>App</th><th></th></tr>
        \(rows)</table></body></html>
        """
    }

    /// Pure: the Wi-Fi device ("en0" on laptops, often "en1" on desktops) from `networksetup -listallhardwareports`.
    static func wifiDevice(_ text: String) -> String? {
        var port: String?
        for raw in text.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("Hardware Port:") { port = line.dropFirst("Hardware Port:".count).trimmingCharacters(in: .whitespaces); continue }
            if line.hasPrefix("Device:"), let p = port, p == "Wi-Fi" || p == "AirPort" {
                let dev = line.dropFirst("Device:".count).trimmingCharacters(in: .whitespaces)
                return dev.isEmpty ? nil : dev
            }
        }
        return nil
    }

    /// Writes extensions (JSON + HTML, plus copies of legacy kext bundles), apps, Homebrew bundle, printers, fonts and Wi-Fi names into a new folder.
    static func export(to parent: URL, extensions: [ExtensionItem], macOS: String, includeWiFi: Bool) async -> (URL, [String]) {
        let folder = parent.appendingPathComponent("Mac Checkup inventory \(AppPaths.fileStamp())")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var written: [String] = []
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let d = try? enc.encode(extensions) { try? d.write(to: folder.appendingPathComponent("extensions.json")); written.append("extensions.json") }
        try? extensionsHTML(extensions, macOS: macOS).write(to: folder.appendingPathComponent("extensions.html"), atomically: true, encoding: .utf8)
        written.append("extensions.html")
        let apps = apps()
        if let d = try? enc.encode(apps) { try? d.write(to: folder.appendingPathComponent("apps.json")); written.append("apps.json") }
        let text = apps.map { "\($0.name)\t\($0.version ?? "")\t\($0.appStore ? "App Store" : "")" }.joined(separator: "\n")
        try? text.write(to: folder.appendingPathComponent("apps.txt"), atomically: true, encoding: .utf8)
        if let brew = AutoClean.brewPath() {
            let r = await CommandRunner.run(brew, ["bundle", "dump", "--force", "--file", folder.appendingPathComponent("Brewfile").path], timeout: 120)
            if r.ok { written.append("Brewfile") }
        }
        let printers = await CommandRunner.run("/usr/bin/lpstat", ["-p"], timeout: 15)
        if !printers.stdout.isEmpty { try? printers.stdout.write(to: folder.appendingPathComponent("printers.txt"), atomically: true, encoding: .utf8); written.append("printers.txt") }
        let fonts = (["/Library/Fonts", NSHomeDirectory() + "/Library/Fonts"].flatMap { (try? FileManager.default.contentsOfDirectory(atPath: $0)) ?? [] }).sorted()
        try? fonts.joined(separator: "\n").write(to: folder.appendingPathComponent("fonts.txt"), atomically: true, encoding: .utf8)
        written.append("fonts.txt")
        // Legacy kernel extension bundles (the "back up drivers" analog): copied as they are, for reference or
        // reinstalling on an Intel Mac; on Apple silicon they still need the vendor's installer and approval.
        let kexts = extensions.filter { $0.kind == .kext }.compactMap(\.path).filter { $0.hasSuffix(".kext") }
        if !kexts.isEmpty {
            let dir = folder.appendingPathComponent("kernel-extensions", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            for path in kexts {
                let src = URL(fileURLWithPath: path)
                if (try? FileManager.default.copyItem(at: src, to: dir.appendingPathComponent(src.lastPathComponent))) != nil {
                    written.append("kernel-extensions/" + src.lastPathComponent)
                }
            }
        }
        if includeWiFi {
            let ports = await CommandRunner.run("/usr/sbin/networksetup", ["-listallhardwareports"], timeout: 15)
            let device = wifiDevice(ports.stdout) ?? "en0"
            let w = await CommandRunner.run("/usr/sbin/networksetup", ["-listpreferredwirelessnetworks", device], timeout: 15)
            if w.ok { try? w.stdout.write(to: folder.appendingPathComponent("wifi-networks.txt"), atomically: true, encoding: .utf8); written.append("wifi-networks.txt") }
        }
        let checklist = [L.s("diag.re.chk1", "Sign out of Find My (Apple Account > Find My) so Activation Lock is off."),
                         L.s("diag.re.chk2", "Sign out of iCloud, Messages and FaceTime."),
                         L.s("diag.re.chk3", "Deauthorise this computer in Music (Account > Authorisations)."),
                         L.s("diag.re.chk4", "Note licence keys of paid apps that are not from the App Store."),
                         L.s("diag.re.chk5", "Make a full Time Machine backup.")]
        try? checklist.map { "[ ] " + $0 }.joined(separator: "\n").write(to: folder.appendingPathComponent("checklist.txt"), atomically: true, encoding: .utf8)
        written.append("checklist.txt")
        ActivityLog.shared.add(tool: L.s("diag.inv.tool", "Inventory saved"), note: folder.lastPathComponent, kind: .ok)
        return (folder, written)
    }

    @MainActor
    static func pickFolder() -> URL? {
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true
        p.message = L.s("diag.inv.pick", "Choose where to save the inventory (a USB stick or cloud folder is a good place)")
        return p.runModal() == .OK ? p.url : nil
    }
}

/// Status shown in the "Before a reinstall" card.
struct ReinstallStatus: Equatable {
    var newestSnapshot: Date?
    var lastBackup: Date?
    var backupConfigured = false
    var fileVault: String?
    var activationLock: String?
}

enum ReinstallChecks {
    /// Pure: dates from `tmutil listlocalsnapshotdates /` ("2026-12-06-101500").
    static func snapshotDates(_ text: String) -> [Date] {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd-HHmmss"
        return text.split(separator: "\n").compactMap { f.date(from: $0.trimmingCharacters(in: .whitespaces)) }
    }

    static func read() async -> ReinstallStatus {
        var s = ReinstallStatus()
        let snaps = await CommandRunner.run("/usr/bin/tmutil", ["listlocalsnapshotdates", "/"], timeout: 15)
        s.newestSnapshot = snapshotDates(snaps.stdout).max()
        if let tm = NSDictionary(contentsOfFile: "/Library/Preferences/com.apple.TimeMachine.plist") as? [String: Any] {
            let dests = tm["Destinations"] as? [[String: Any]] ?? []
            s.backupConfigured = !dests.isEmpty
            s.lastBackup = dests.compactMap { ($0["SnapshotDates"] as? [Date])?.max() }.max()
        }
        let fv = await CommandRunner.run("/usr/bin/fdesetup", ["status"], timeout: 10)
        s.fileVault = fv.stdout.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "\n").first.map(String.init)
        let hw = await CommandRunner.run("/usr/sbin/system_profiler", ["-json", "SPHardwareDataType"], timeout: 20)
        if let d = hw.stdout.data(using: .utf8), let j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
           let first = (j["SPHardwareDataType"] as? [[String: Any]])?.first {
            s.activationLock = first["activation_lock_status"] as? String
        }
        return s
    }
}

struct BeforeReinstallCard: View {
    @State private var status: ReinstallStatus?
    @State private var busy = false
    @State private var message: String?
    @ObservedObject private var extStore = ExtensionStore.shared
    @ObservedObject private var activity = ActivityLog.shared

    var body: some View {
        SectionCard(L.s("diag.re.title", "Before a reinstall, erase or repair"), subtitle: L.s("diag.re.subtitle", "What to secure before handing the Mac over or starting again")) {
            VStack(alignment: .leading, spacing: 12) {
                toolRow(L.s("diag.re.snapshot", "Snapshot now"), detail: snapshotLine, button: L.s("diag.re.snapshot.go", "Create")) { Task { await snapshot() } }
                if status?.backupConfigured == false {
                    toolRow(L.s("diag.re.tm", "Time Machine"), detail: L.s("diag.re.tm.none", "No backup disk is set up. A Time Machine backup is the real protection before an erase."),
                            button: L.s("diag.re.tm.open", "Open Time Machine settings")) { SettingsPane.open(SettingsPane.timeMachine) }
                } else {
                    toolRow(L.s("diag.re.tm", "Time Machine"), detail: status?.lastBackup.map { L.s("diag.re.tm.last", "Last backup: {0}", Format.date($0, time: true)) } ?? L.s("diag.re.tm.unknown", "Backup disk set up."),
                            button: L.s("diag.re.tm.now", "Back up now")) { Task { await backupNow() } }
                }
                toolRow(L.s("diag.re.inventory", "Save extension & app inventory"),
                        detail: L.s("diag.re.inventory.x", "Lists of apps, App Store apps, third-party extensions, Homebrew packages, printers and fonts, plus a sign-out checklist, so everything can be set up again."),
                        button: L.s("diag.re.inventory.go", "Save…")) { Task { await saveInventory() } }
                toolRow(L.s("diag.re.filevault", "FileVault"), detail: fileVaultLine, button: nil) {}
                toolRow(L.s("diag.re.findmy", "Find My and Activation Lock"), detail: activationLine,
                        button: L.s("diag.re.reset", "Erase All Content and Settings…")) { SettingsPane.open("x-apple.systempreferences:com.apple.Transfer-Reset-Settings.extension") }
                toolRow(L.s("diag.re.package", "Diagnostic package"),
                        detail: L.s("diag.re.package.x", "Everything about this Mac in one ZIP: system report, disk health, logs, crash reports, extensions and power log. To send to someone who helps, or to keep with the service record."),
                        button: L.s("diag.re.package.go", "Export package…")) { AppRouter.shared.openWindow(id: "diagnostic-package") }
                DisclosureGroup(L.s("diag.re.keys", "Startup key combinations on Apple silicon")) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L.s("diag.re.key1", "Recovery: shut down, then press and hold the power button until 'Loading startup options' appears, then choose Options."))
                        Text(L.s("diag.re.key2", "Safe mode: in startup options select the disk, hold Shift and click 'Continue in Safe Mode'."))
                        Text(L.s("diag.re.key3", "Apple Diagnostics: in startup options press Command-D."))
                    }.font(.callout).foregroundStyle(.secondary).padding(.top, 4)
                }
                if let message { Text(message).font(.callout).foregroundStyle(.secondary) }
            }
        }
        .task { status = await ReinstallChecks.read() }
    }

    private var snapshotLine: String {
        let base = L.s("diag.re.snapshot.x", "Creates a local APFS snapshot of the startup disk. Kept about 24 hours; it is not a backup.")
        guard let d = status?.newestSnapshot else { return base + " " + L.s("diag.re.snapshot.none", "No local snapshot right now.") }
        return base + " " + L.s("diag.re.snapshot.last", "Newest: {0}.", Format.date(d, time: true))
    }

    private var fileVaultLine: String {
        let state = status?.fileVault ?? L.s("diag.re.reading", "Reading…")
        return state + " " + L.s("diag.re.filevault.x", "macOS never shows an existing recovery key again: it was written down at setup, stored with your Apple Account, or held by your organisation. To make a new one, run 'sudo fdesetup changerecovery -personal' in Terminal; the old key stops working.")
    }

    private var activationLine: String {
        let base = L.s("diag.re.findmy.x", "Sign out of Find My before you hand the Mac over, otherwise the next owner cannot set it up.")
        guard let a = status?.activationLock else { return base }
        return L.s("diag.re.findmy.state", "Activation Lock: {0}.", a.replacingOccurrences(of: "activation_lock_", with: "")) + " " + base
    }

    @ViewBuilder
    private func toolRow(_ title: String, detail: String, button: String?, action: @escaping () -> Void) -> some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(.medium))
                Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if let button { Button(button, action: action).disabled(busy) }
        }
    }

    @MainActor private func snapshot() async {
        guard Confirm.ask(title: L.s("diag.re.snapshot", "Snapshot now"), message: L.s("diag.re.snapshot.confirm", "A local snapshot is created on the startup disk. macOS removes it on its own when space is needed."),
                          details: ["/usr/bin/tmutil localsnapshot"], confirmTitle: L.s("diag.re.snapshot.go", "Create")) else { return }
        busy = true; defer { busy = false }
        var r = await CommandRunner.run("/usr/bin/tmutil", ["localsnapshot"], timeout: 120)
        if !r.ok { r = await CommandRunner.runAdmin(script: "/usr/bin/tmutil localsnapshot") }
        if r.cancelledByUser { return }
        message = r.ok ? L.s("diag.re.snapshot.ok", "Snapshot created.") : L.s("diag.re.snapshot.fail", "The snapshot could not be created: {0}", r.stderr)
        ActivityLog.shared.add(tool: L.s("diag.re.snapshot", "Snapshot now"), note: message ?? "", kind: r.ok ? .ok : .warn)
        status = await ReinstallChecks.read()
    }

    @MainActor private func backupNow() async {
        busy = true; defer { busy = false }
        let r = await CommandRunner.run("/usr/bin/tmutil", ["startbackup"], timeout: 30)
        message = r.ok ? L.s("diag.re.tm.started", "Backup started. Its progress shows in the menu bar.") : L.s("diag.re.tm.fail", "The backup could not start: {0}", r.stderr)
        ActivityLog.shared.add(tool: L.s("diag.re.tm", "Time Machine"), note: message ?? "", kind: r.ok ? .ok : .warn)
    }

    @MainActor private func saveInventory() async {
        guard let folder = Inventory.pickFolder() else { return }
        busy = true; defer { busy = false }
        if extStore.inventory == nil { extStore.reload() }
        let inv = await ExtensionCollector.collect()
        let wifi = Confirm.ask(title: L.s("diag.inv.wifiTitle", "Include saved Wi-Fi network names?"), message: L.s("diag.inv.wifiMsg", "Only the names are saved, never passwords."),
                               confirmTitle: L.s("diag.inv.wifiYes", "Include"))
        let (url, files) = await Inventory.export(to: folder, extensions: inv.extensions, macOS: inv.macOSVersion, includeWiFi: wifi)
        message = L.s("diag.inv.saved", "Saved {0} files to {1}", files.count, url.lastPathComponent)
        ReportExporter.reveal(url)
    }
}
