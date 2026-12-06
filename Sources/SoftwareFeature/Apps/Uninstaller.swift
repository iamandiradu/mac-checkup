import Foundation
import AppKit
import CheckupCore

/// Uninstall flow: confirm, quit the app, move the bundle to the Trash, then offer leftovers (preview, to Trash).
@MainActor
enum Uninstaller {
    enum BlockReason: Equatable { case system, appleApp, isThisApp }

    /// Pure: why an app cannot be removed from here, if it cannot.
    nonisolated static func blockReason(_ app: InstalledApp) -> BlockReason? {
        if app.isSystem || app.path.hasPrefix("/System/") { return .system }
        if app.path == Bundle.main.bundlePath { return .isThisApp }
        if let id = app.bundleID, id.hasPrefix("com.apple."), app.source == .apple { return .appleApp }
        return nil
    }

    nonisolated static func blockText(_ r: BlockReason) -> String {
        switch r {
        case .system: return L.s("soft.un.block.system", "This app is part of macOS and protected by the system. It cannot be removed.")
        case .appleApp: return L.s("soft.un.block.apple", "This Apple app is part of macOS. It cannot be removed here.")
        case .isThisApp: return L.s("soft.un.block.self", "Mac Checkup cannot uninstall itself. Drag it to the Trash after quitting it.")
        }
    }

    /// Asks the app to quit politely; waits up to `timeout` seconds.
    static func quitIfRunning(_ app: InstalledApp, timeout: TimeInterval = 10) async -> Bool {
        let running = NSWorkspace.shared.runningApplications.filter { $0.bundleURL?.path == app.path }
        guard !running.isEmpty else { return true }
        running.forEach { $0.terminate() }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            try? await Task.sleep(nanoseconds: 300_000_000)
            if running.allSatisfy({ $0.isTerminated }) { return true }
        }
        return running.allSatisfy { $0.isTerminated }
    }

    enum TrashResult: Equatable { case trashed, needsAppManagement, failed(String), cancelled }

    /// Moves the bundle to the Trash. Root-owned bundles (App Store apps) go through Finder, which shows the
    /// system authentication dialog itself.
    static func trashBundle(_ app: InstalledApp) async -> TrashResult {
        do {
            try FileManager.default.trashItem(at: app.url, resultingItemURL: nil)
            return .trashed
        } catch {
            let ns = error as NSError
            if ns.domain == NSCocoaErrorDomain && ns.code == NSFileWriteNoPermissionError || ns.code == 513 {
                let script = "tell application \"Finder\" to delete (POSIX file \"\(CommandRunner.appleScriptQuote(app.path))\")"
                let r = await CommandRunner.runAppleScript(script, timeout: 120)
                if r.ok && !FileManager.default.fileExists(atPath: app.path) { return .trashed }
                if r.stderr.contains("-128") { return .cancelled }
                if r.stderr.contains("-1743") || r.stderr.contains("not allowed") { return .needsAppManagement }
                return .failed(ServiceController.errorText(r))
            }
            return .failed(error.localizedDescription)
        }
    }

    /// Moves the chosen leftovers to the Trash; system-wide ones into a dated backup folder with one admin
    /// prompt. Every path is re-checked with `Leftovers.isSafe` right before it is touched.
    static func removeLeftovers(_ items: [LeftoverItem], app: InstalledApp, otherTeams: Set<String>, receipts: [String]) async -> (moved: Int, failed: [String]) {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let verified = Set(Leftovers.launchAgents(appPath: app.path, home: home).map { $0.standardizedFileURL.path })
        let team = (app.teamID.map { otherTeams.contains($0) } ?? true) ? nil : app.teamID
        let safe = items.filter { $0.selected && Leftovers.isSafe($0.url, bundleID: app.bundleID ?? "", home: home, name: app.name, teamID: team, verifiedAgents: verified) }
        var moved = 0
        var failed: [String] = []
        for item in safe where !item.systemWide {
            if item.url.pathExtension == "plist", item.url.deletingLastPathComponent().lastPathComponent == "LaunchAgents" {
                if let data = try? Data(contentsOf: item.url), let job = LaunchPlist.parse(data, url: item.url, domain: .userAgent) {
                    _ = await CommandRunner.run("/bin/launchctl", ["bootout", "gui/\(getuid())/\(job.label)"], timeout: 15)
                }
            }
            do { try FileManager.default.trashItem(at: item.url, resultingItemURL: nil); moved += 1 }
            catch { failed.append(item.url.path) }
        }
        let system = safe.filter(\.systemWide)
        if !system.isEmpty || !receipts.isEmpty {
            let backup = AppPaths.backups.appendingPathComponent("uninstall", isDirectory: true)
                .appendingPathComponent(AppPaths.fileStamp(Date(), seconds: true), isDirectory: true)
            let script = adminScript(system: system.map(\.url.path), backup: backup.path, receipts: receipts)
            let r = await CommandRunner.runAdmin(script: script, prompt: L.s("soft.un.prompt", "Mac Checkup wants to remove the system-wide files of an app."))
            if r.ok { moved += system.count } else if !r.cancelledByUser { failed += system.map(\.url.path) }
        }
        ActivityLog.shared.add(tool: L.s("soft.un.tool", "Uninstall"), note: L.s("soft.un.leftoversDone", "{0}: {1} leftovers moved", app.name, moved))
        return (moved, failed)
    }

    /// Pure: the admin script for system-wide leftovers (bootout daemons first, then move into the backup).
    nonisolated static func adminScript(system: [String], backup: String, receipts: [String]) -> String {
        var lines = [CommandRunner.shellCommand("/bin/mkdir", ["-p", backup])]
        for (i, p) in system.enumerated() {
            if p.hasPrefix("/Library/LaunchDaemons/") {
                lines.append("(" + CommandRunner.shellCommand("/bin/launchctl", ["bootout", "system", p]) + " 2>/dev/null || true)")
            }
            lines.append(CommandRunner.shellCommand("/bin/mv", ["-n", p, backup + "/" + backupName(for: p, index: i)]))
        }
        for r in receipts { lines.append("(" + CommandRunner.shellCommand("/usr/sbin/pkgutil", ["--forget", r]) + " || true)") }
        return lines.joined(separator: " && ")
    }

    /// Pure: unique name inside the backup folder. "/Library/LaunchAgents/x.plist" and "/Library/LaunchDaemons/x.plist"
    /// share a file name, so the parent folder and the position are part of it ("1-LaunchDaemons-x.plist").
    nonisolated static func backupName(for path: String, index: Int) -> String {
        let ns = path as NSString
        let parent = (ns.deletingLastPathComponent as NSString).lastPathComponent
        return "\(index)-\(parent.replacingOccurrences(of: " ", with: "_"))-\(ns.lastPathComponent)"
    }

    static func receipts(for app: InstalledApp) async -> [String] {
        guard let id = app.bundleID else { return [] }
        let r = await CommandRunner.run("/usr/sbin/pkgutil", ["--pkgs"], timeout: 20)
        return PackageReceipts.matching(r.stdout, bundleID: id)
    }
}
