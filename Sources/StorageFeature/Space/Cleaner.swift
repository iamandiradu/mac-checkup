import Foundation
import CheckupCore

public struct CleanItem: Identifiable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var explanation: String
    public var paths: [URL]
    public var bytes: UInt64
    public var risk: Severity
    /// true = moved to the Trash (recoverable); false = deleted permanently (caches, logs, emptying the Trash).
    public var toTrash: Bool
    /// Needs the administrator password (system-level item, one prompt for all of them).
    public var needsAdmin = false
    /// Never ticked by "Select safe": optional items the user chooses explicitly.
    public var optIn = false
    /// "Safe to remove" group (ticked by "Select safe") vs "Check first" (unticked by default).
    public var safe: Bool { risk <= .ok }

    public init(id: String, title: String, explanation: String, paths: [URL], bytes: UInt64, risk: Severity, toTrash: Bool,
                needsAdmin: Bool = false, optIn: Bool = false) {
        self.id = id; self.title = title; self.explanation = explanation; self.paths = paths; self.bytes = bytes
        self.risk = risk; self.toTrash = toTrash; self.needsAdmin = needsAdmin; self.optIn = optIn
    }
}

public struct CleanResult: Equatable, Sendable {
    public var freedBytes: UInt64 = 0
    public var removed = 0
    public var trashed = 0
    /// In use, permission denied or refused by the safety guard.
    public var skipped = 0
}

/// Safe clean-up (SMD Win SpaceCleanup/TempCleanup rules mapped to macOS): fixed known folders resolved from the home
/// folder, links never followed, only old files, everything previewed first.
public enum Cleaner {
    /// Folders below which files may be removed (relative to the home folder). Never the folders themselves.
    public static let allowedRoots = [
        "Library/Caches", "Library/Logs", ".Trash", "Library/Developer/Xcode/DerivedData", "Library/Developer/CoreSimulator/Caches",
        "Downloads", "Library/Application Support/MobileSync/Backup", "Library/Containers/com.apple.mail/Data/Library/Mail Downloads",
    ]
    /// Cache folders that must never be cleared (sign-in state, iCloud, the app's own).
    public static let cacheDenyList: Set<String> = [
        "CloudKit", "com.apple.bird", "com.apple.akd", "com.apple.containermanagerd", "com.apple.ap.adprivacyd", "FamilyCircle",
        "com.apple.HomeKit", "com.apple.nsurlsessiond", "com.apple.passd", "com.apple.findmy.fmipcore", AppPaths.bundleID, "Mac Checkup",
    ]
    public static let browserCaches = ["com.apple.Safari", "Google/Chrome", "Firefox", "Microsoft Edge", "BraveSoftware", "company.thebrowser.Browser"]
    public static let minAge: TimeInterval = 7 * 86400
    /// Software-update leftovers (system level, admin).
    public static let updatesFolder = URL(fileURLWithPath: "/Library/Updates", isDirectory: true)

    /// Pure guard for the admin item: only direct sub-folders of /Library/Updates, never the folder itself, its
    /// catalogue plists, links or anything with a path trick.
    public static func isSafeUpdateLeftover(_ url: URL, isSymlink: Bool) -> Bool {
        let std = url.standardizedFileURL
        guard !isSymlink, !std.path.contains("/../"), std.lastPathComponent != "..", !std.lastPathComponent.hasPrefix(".") else { return false }
        guard std.deletingLastPathComponent().path == updatesFolder.path else { return false }
        return std.pathExtension.lowercased() != "plist"
    }

    /// Pure: unavailable simulator devices from `xcrun simctl list devices unavailable -j` (udid and data folder).
    public static func unavailableSimulators(_ json: Data) -> [(udid: String, folder: URL?)] {
        guard let root = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
              let devices = root["devices"] as? [String: Any] else { return [] }
        var out: [(String, URL?)] = []
        for case let list as [[String: Any]] in devices.values {
            for d in list where (d["isAvailable"] as? Bool) == false {
                guard let udid = d["udid"] as? String else { continue }
                let folder = (d["dataPath"] as? String).map { URL(fileURLWithPath: $0).deletingLastPathComponent() }
                out.append((udid, folder))
            }
        }
        return out.sorted { $0.0 < $1.0 }
    }

    /// True when full Xcode is selected (CoreSimulator needs it; calling xcrun without developer tools would open
    /// the "install command line tools" dialog, so it is never called then).
    static func hasXcode() -> Bool {
        let r = CommandRunner.runSync("/usr/bin/xcode-select", ["-p"], timeout: 5)
        let dir = r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return r.ok && dir.contains(".app/") && FileManager.default.fileExists(atPath: dir)
    }

    /// The exact command an item runs instead of file deletes (shown in the confirmation), nil for file items.
    public static func command(for item: CleanItem) -> String? {
        switch item.id {
        case "quicklook": return "qlmanage -r cache"
        case "simulators": return "xcrun simctl delete unavailable"
        case "updates": return CommandRunner.shellCommand("/bin/rm", ["-rf", "--"] + item.paths.map(\.path))
        default: return nil
        }
    }

    /// Pure allow-list guard: true only when `url` lies strictly inside one of the allowed roots of `home`, with no
    /// symbolic link anywhere in its parent chain (so a link cannot redirect a delete outside), and is not a root itself.
    public static func isSafeToDelete(_ url: URL, home: URL) -> Bool {
        let realHome = home.resolvingSymlinksInPath().standardizedFileURL.path
        let std = url.standardizedFileURL
        guard !std.path.contains("/../"), std.lastPathComponent != "..", !std.lastPathComponent.isEmpty else { return false }
        let parentResolved = std.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path
        let full = (parentResolved as NSString).appendingPathComponent(std.lastPathComponent)
        // The lexical parent chain must not contain links: compare with the path built from the real home.
        let lexical = std.path.hasPrefix(home.standardizedFileURL.path + "/")
            ? realHome + String(std.path.dropFirst(home.standardizedFileURL.path.count))
            : std.path
        guard full == lexical else { return false }
        if full == realHome || full == realHome + "/Library" { return false }
        for r in allowedRoots {
            let root = realHome + "/" + r
            if full == root { return false }
            if full.hasPrefix(root + "/") { return true }
        }
        return false
    }

    struct Scan { var files: [URL] = []; var bytes: UInt64 = 0 }

    /// Files under `dir` older than `age` (by both creation and modification), not following links.
    static func oldFiles(in dir: URL, olderThan age: TimeInterval, excluding: (URL) -> Bool = { _ in false }, limit: Int = 200_000) -> Scan {
        var s = Scan()
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .creationDateKey, .contentModificationDateKey, .totalFileAllocatedSizeKey]
        guard let en = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: keys, options: [], errorHandler: { _, _ in true }) else { return s }
        let cutoff = Date().addingTimeInterval(-age)
        while let u = en.nextObject() as? URL {
            if excluding(u) { en.skipDescendants(); continue }
            guard let rv = try? u.resourceValues(forKeys: Set(keys)) else { continue }
            if rv.isSymbolicLink == true { continue }
            guard rv.isRegularFile == true else { continue }
            let c = rv.creationDate ?? .distantPast, m = rv.contentModificationDate ?? .distantPast
            guard c < cutoff && m < cutoff else { continue }
            s.files.append(u); s.bytes += UInt64(rv.totalFileAllocatedSize ?? 0)
            if s.files.count >= limit { break }
        }
        return s
    }

    static func size(of url: URL) -> UInt64 {
        var total: UInt64 = 0
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .isSymbolicLinkKey]
        if let rv = try? url.resourceValues(forKeys: Set(keys)), rv.isSymbolicLink != true, let s = rv.totalFileAllocatedSize { total += UInt64(s) }
        guard let en = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys, options: [], errorHandler: { _, _ in true }) else { return total }
        while let u = en.nextObject() as? URL {
            if let rv = try? u.resourceValues(forKeys: Set(keys)), rv.isSymbolicLink != true { total += UInt64(rv.totalFileAllocatedSize ?? 0) }
        }
        return total
    }

    /// Everything that could be cleaned, with sizes. Runs off the main thread.
    public static func candidates(home: URL) async -> [CleanItem] {
        await Task.detached(priority: .utility) { () -> [CleanItem] in
            var items: [CleanItem] = []
            let fm = FileManager.default
            let caches = home.appendingPathComponent("Library/Caches")
            let browserURLs = browserCaches.map { caches.appendingPathComponent($0) }
            func denied(_ u: URL) -> Bool {
                guard u.deletingLastPathComponent().standardizedFileURL == caches.standardizedFileURL else { return false }
                return cacheDenyList.contains(u.lastPathComponent) || browserURLs.contains(u)
            }
            let c = oldFiles(in: caches, olderThan: minAge, excluding: denied)
            if c.bytes > 0 {
                items.append(CleanItem(id: "caches", title: L.s("storage.clean.caches", "App caches"),
                                       explanation: L.s("storage.clean.caches.x", "Files apps keep to start faster; they rebuild them when needed. Only files older than 7 days. Deleted, cannot be undone."),
                                       paths: c.files, bytes: c.bytes, risk: .ok, toTrash: false))
            }
            var b = Scan()
            for u in browserURLs where fm.fileExists(atPath: u.path) {
                let s = oldFiles(in: u, olderThan: 0); b.files += s.files; b.bytes += s.bytes
            }
            if b.bytes > 0 {
                items.append(CleanItem(id: "browsers", title: L.s("storage.clean.browsers", "Browser caches"),
                                       explanation: L.s("storage.clean.browsers.x", "Cached web pages and images of Safari, Chrome, Firefox and Edge. Sign-ins and history are kept. Close the browsers first."),
                                       paths: b.files, bytes: b.bytes, risk: .ok, toTrash: false))
            }
            var logs = oldFiles(in: home.appendingPathComponent("Library/Logs"), olderThan: minAge,
                                excluding: { $0.lastPathComponent == "DiagnosticReports" })
            let reports = oldFiles(in: home.appendingPathComponent("Library/Logs/DiagnosticReports"), olderThan: 30 * 86400)
            logs.files += reports.files; logs.bytes += reports.bytes
            if logs.bytes > 0 {
                items.append(CleanItem(id: "logs", title: L.s("storage.clean.logs", "Old logs and crash reports"),
                                       explanation: L.s("storage.clean.logs.x", "Logs older than 7 days and crash reports older than 30 days. Deleted, cannot be undone."),
                                       paths: logs.files, bytes: logs.bytes, risk: .ok, toTrash: false))
            }
            let derived = home.appendingPathComponent("Library/Developer/Xcode/DerivedData")
            if let kids = try? fm.contentsOfDirectory(at: derived, includingPropertiesForKeys: nil), !kids.isEmpty {
                let bytes = kids.reduce(0) { $0 + size(of: $1) }
                items.append(CleanItem(id: "derived", title: L.s("storage.clean.derived", "Xcode build data (DerivedData)"),
                                       explanation: L.s("storage.clean.derived.x", "Build products Xcode recreates on the next build. Deleted, cannot be undone."),
                                       paths: kids, bytes: bytes, risk: .ok, toTrash: false))
            }
            let simCaches = home.appendingPathComponent("Library/Developer/CoreSimulator/Caches")
            if let kids = try? fm.contentsOfDirectory(at: simCaches, includingPropertiesForKeys: nil), !kids.isEmpty {
                let bytes = kids.reduce(0) { $0 + size(of: $1) }
                if bytes > 0 {
                    items.append(CleanItem(id: "simcaches", title: L.s("storage.clean.sim", "Simulator caches"),
                                           explanation: L.s("storage.clean.sim.x", "Caches of the iOS Simulator, rebuilt when needed. Deleted, cannot be undone."),
                                           paths: kids, bytes: bytes, risk: .ok, toTrash: false))
                }
            }
            let trash = home.appendingPathComponent(".Trash")
            if let kids = try? fm.contentsOfDirectory(at: trash, includingPropertiesForKeys: nil), !kids.isEmpty {
                let bytes = kids.reduce(0) { $0 + size(of: $1) }
                items.append(CleanItem(id: "trash", title: L.s("storage.clean.trash", "Empty the Trash"),
                                       explanation: L.s("storage.clean.trash.x", "Items already in the Trash are deleted for good. This cannot be undone."),
                                       paths: kids, bytes: bytes, risk: .ok, toTrash: false))
            }
            // Unavailable simulators (optional; only with Xcode installed)
            if fm.fileExists(atPath: home.appendingPathComponent("Library/Developer/CoreSimulator/Devices").path), hasXcode() {
                let r = CommandRunner.runSync("/usr/bin/xcrun", ["simctl", "list", "devices", "unavailable", "-j"], timeout: 30)
                let sims = r.ok ? unavailableSimulators(Data(r.stdout.utf8)) : []
                if !sims.isEmpty {
                    let folders = sims.compactMap(\.folder)
                    items.append(CleanItem(id: "simulators", title: L.s("storage.clean.simdev", "Simulators of removed Xcode versions ({0})", sims.count),
                                           explanation: L.s("storage.clean.simdev.x", "Simulator devices whose iOS runtime is no longer installed; they cannot start anymore. Removed with xcrun simctl delete unavailable. Cannot be undone."),
                                           paths: folders, bytes: folders.reduce(0) { $0 + size(of: $1) }, risk: .ok, toTrash: false, optIn: true))
                }
            }
            // Software-update leftovers (system level, admin)
            if let kids = try? fm.contentsOfDirectory(at: updatesFolder, includingPropertiesForKeys: [.isSymbolicLinkKey]) {
                let leftovers = kids.filter { u in
                    isSafeUpdateLeftover(u, isSymlink: (try? u.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true)
                }
                let bytes = leftovers.reduce(0) { $0 + size(of: $1) }
                if !leftovers.isEmpty, bytes >= 1 << 20 {   // nothing worth a password prompt below 1 MB
                    items.append(CleanItem(id: "updates", title: L.s("storage.clean.updates", "Software update leftovers (needs password)"),
                                           explanation: L.s("storage.clean.updates.x", "Downloaded macOS update files in /Library/Updates. macOS downloads them again if an update still needs them. Deleted, cannot be undone; your password is asked once."),
                                           paths: leftovers, bytes: bytes, risk: .ok, toTrash: false, needsAdmin: true, optIn: true))
                }
            }
            items.append(CleanItem(id: "quicklook", title: L.s("storage.clean.ql", "Quick Look thumbnails"),
                                   explanation: L.s("storage.clean.ql.x", "Preview thumbnails; macOS rebuilds them (qlmanage -r cache)."),
                                   paths: [], bytes: 0, risk: .ok, toTrash: false))
            // Check first (to the Trash)
            let downloads = home.appendingPathComponent("Downloads")
            let dl = (try? fm.contentsOfDirectory(at: downloads, includingPropertiesForKeys: [.contentAccessDateKey, .contentModificationDateKey, .isSymbolicLinkKey])) ?? []
            let installers = dl.filter { ["dmg", "pkg", "zip", "xip", "iso", "mpkg"].contains($0.pathExtension.lowercased()) }
            if !installers.isEmpty {
                items.append(CleanItem(id: "installers", title: L.s("storage.clean.installers", "Installers in Downloads"),
                                       explanation: L.s("storage.clean.installers.x", "Disk images, packages and archives you downloaded. Usually not needed after installing. Moved to the Trash."),
                                       paths: installers, bytes: installers.reduce(0) { $0 + size(of: $1) }, risk: .warning, toTrash: true))
            }
            let cutoff = Date().addingTimeInterval(-90 * 86400)
            let old = dl.filter { u in
                guard !installers.contains(u), let rv = try? u.resourceValues(forKeys: [.contentAccessDateKey, .contentModificationDateKey, .isSymbolicLinkKey]),
                      rv.isSymbolicLink != true else { return false }
                return (rv.contentAccessDate ?? rv.contentModificationDate ?? Date()) < cutoff && (rv.contentModificationDate ?? Date()) < cutoff
            }
            if !old.isEmpty {
                items.append(CleanItem(id: "olddownloads", title: L.s("storage.clean.olddl", "Downloads not opened for 90 days"),
                                       explanation: L.s("storage.clean.olddl.x", "Files in Downloads nobody opened for three months. Check the list; moved to the Trash."),
                                       paths: old, bytes: old.reduce(0) { $0 + size(of: $1) }, risk: .warning, toTrash: true))
            }
            let backups = home.appendingPathComponent("Library/Application Support/MobileSync/Backup")
            if let kids = try? fm.contentsOfDirectory(at: backups, includingPropertiesForKeys: nil), !kids.isEmpty {
                items.append(CleanItem(id: "iosbackups", title: L.s("storage.clean.ios", "iPhone and iPad backups"),
                                       explanation: L.s("storage.clean.ios.x", "Local device backups. Keep the newest one of each device you still use. Moved to the Trash."),
                                       paths: kids, bytes: kids.reduce(0) { $0 + size(of: $1) }, risk: .warning, toTrash: true))
            }
            let mail = home.appendingPathComponent("Library/Containers/com.apple.mail/Data/Library/Mail Downloads")
            if let kids = try? fm.contentsOfDirectory(at: mail, includingPropertiesForKeys: nil), !kids.isEmpty {
                items.append(CleanItem(id: "maildl", title: L.s("storage.clean.mail", "Mail attachments opened from Mail"),
                                       explanation: L.s("storage.clean.mail.x", "Copies Mail saved when you opened attachments. The originals stay in your mail. Moved to the Trash."),
                                       paths: kids, bytes: kids.reduce(0) { $0 + size(of: $1) }, risk: .warning, toTrash: true))
            }
            return items
        }.value
    }

    /// Cleans the chosen items. Every path passes `isSafeToDelete` again; failures (in use, permission) are counted.
    public static func clean(_ items: [CleanItem]) async -> CleanResult {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let result = await Task.detached(priority: .utility) { () -> CleanResult in
            var r = CleanResult()
            let fm = FileManager.default
            for item in items {
                if item.id == "quicklook" {
                    _ = CommandRunner.runSync("/usr/bin/qlmanage", ["-r", "cache"], timeout: 30)
                    continue
                }
                if item.id == "simulators" {
                    let res = await CommandRunner.run("/usr/bin/xcrun", ["simctl", "delete", "unavailable"], timeout: 300)
                    if res.ok { r.removed += item.paths.count; r.freedBytes += item.bytes } else { r.skipped += item.paths.count }
                    continue
                }
                if item.id == "updates" {
                    let safe = item.paths.filter { u in
                        isSafeUpdateLeftover(u, isSymlink: (try? u.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true)
                    }
                    guard !safe.isEmpty else { r.skipped += item.paths.count; continue }
                    let script = CommandRunner.shellCommand("/bin/rm", ["-rf", "--"] + safe.map(\.path))
                    let res = await CommandRunner.runAdmin(script: script, prompt: L.s("storage.clean.updates.prompt", "Mac Checkup needs your password to delete software update leftovers."))
                    if res.cancelledByUser { continue }
                    let gone = safe.filter { !fm.fileExists(atPath: $0.path) }
                    r.removed += gone.count; r.skipped += safe.count - gone.count
                    if gone.count == safe.count { r.freedBytes += item.bytes }
                    continue
                }
                for u in item.paths {
                    guard isSafeToDelete(u, home: home) else { r.skipped += 1; continue }
                    let s = size(of: u)
                    do {
                        if item.toTrash { try fm.trashItem(at: u, resultingItemURL: nil); r.trashed += 1 }
                        else { try fm.removeItem(at: u); r.removed += 1 }
                        r.freedBytes += s
                    } catch { r.skipped += 1 }
                }
                if !item.toTrash { removeEmptyFolders(item.paths, home: home) }
            }
            return r
        }.value
        ActivityLog.shared.add(tool: "Storage clean-up", note: "\(Format.bytes(result.freedBytes)) freed, \(result.skipped) skipped",
                               kind: result.skipped > 0 ? .warn : .ok)
        return result
    }

    /// Removes folders left empty by a clean-up, deepest first, never an allowed root itself.
    static func removeEmptyFolders(_ paths: [URL], home: URL) {
        let fm = FileManager.default
        let dirs = Set(paths.map { $0.deletingLastPathComponent().standardizedFileURL.path })
            .sorted { $0.components(separatedBy: "/").count > $1.components(separatedBy: "/").count }
        for d in dirs {
            let u = URL(fileURLWithPath: d)
            guard isSafeToDelete(u, home: home), let kids = try? fm.contentsOfDirectory(atPath: d), kids.isEmpty else { continue }
            try? fm.removeItem(at: u)
        }
    }
}
