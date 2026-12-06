import Foundation
import AppKit
import CheckupCore

public struct CleanItem: Identifiable, Equatable, Sendable {
    public var url: URL
    public var bytes: UInt64
    /// Top-level folder or file this item belongs to (for "largest items").
    public var topLevel: String
    public var id: String { url.path }
}

/// One Auto-Clean category. Texts are looked up by id at render time.
public struct CleanCategory: Identifiable, Equatable, Sendable {
    public enum Risk: Int, Sendable { case safe, review }
    public enum Method: Equatable, Sendable {
        /// Delete the listed files permanently (caches: cannot be undone, stated before).
        case deleteFiles
        /// Move the listed items to the Trash (recoverable).
        case trashItems
        /// Run a system tool (Quick Look reset, Finder "empty trash", simctl, brew).
        case tool
        /// Delete the listed files through one administrator prompt.
        case adminDelete
    }
    public var id: String
    public var risk: Risk
    public var selectedByDefault: Bool
    public var needsAdmin: Bool
    public var method: Method
    public var items: [CleanItem]
    /// Size when it is known without listing items (Trash via Finder, brew preview).
    public var reportedBytes: UInt64?
    public var note: String?
    public var available = true

    public var bytes: UInt64 { reportedBytes ?? items.reduce(0) { $0 + $1.bytes } }

    public var title: String { L.s("diag.clean.\(id)", id) }
    public var explanation: String { L.s("diag.clean.\(id).x", "") }

    /// Largest top-level entries (folder or file) with their size.
    public var largest: [(name: String, bytes: UInt64)] {
        var m: [String: UInt64] = [:]
        for i in items { m[i.topLevel, default: 0] += i.bytes }
        return m.sorted { $0.value > $1.value }.prefix(8).map { (name: $0.key, bytes: $0.value) }
    }
}

public struct CleanSummary: Sendable, Equatable {
    public var freedBytes: UInt64 = 0
    public var removed = 0
    public var skipped = 0
    public var failed = 0
    public var cancelledAdmin = false
}

public enum AutoClean {
    static let ageLimit: TimeInterval = 7 * 86400
    static let logAgeLimit: TimeInterval = 30 * 86400
    static let ownBundleID = AppPaths.bundleID

    static let browserCacheFolders = ["Google/Chrome", "com.google.Chrome", "Firefox", "Mozilla", "com.microsoft.edgemac",
                                      "Microsoft Edge", "BraveSoftware", "com.brave.Browser", "Vivaldi", "com.operasoftware.Opera", "Arc", "company.thebrowser.Browser"]

    /// The per-user temporary folder (overridable so tests can place a fake home inside the real temp folder).
    nonisolated(unsafe) static var temporaryRoot: () -> URL = { FileManager.default.temporaryDirectory }

    /// Folders cleaning may touch, relative to the user's home or absolute.
    static func allowedRoots(home: URL) -> [URL] {
        [home.appendingPathComponent("Library/Caches"),
         home.appendingPathComponent("Library/Logs"),
         home.appendingPathComponent("Library/Developer/Xcode/DerivedData"),
         home.appendingPathComponent("Library/Developer/Xcode/Archives"),
         home.appendingPathComponent("Library/Developer/CoreSimulator/Caches"),
         home.appendingPathComponent("Library/Application Support/MobileSync/Backup"),
         home.appendingPathComponent(".Trash"),
         temporaryRoot(),
         URL(fileURLWithPath: "/Library/Caches"),
         URL(fileURLWithPath: "/private/var/log"),
         URL(fileURLWithPath: "/Library/Updates")]
    }

    /// Pure allow-list guard. True only for items strictly inside an allowed root (after resolving
    /// symlinks, so a link can never lead outside), never the roots themselves, never DiagnosticReports
    /// or the app's own folders. `/Applications` only for "Install macOS …app" bundles.
    public static func isAllowed(_ url: URL, home: URL) -> Bool {
        let std = url.standardizedFileURL
        if std.pathComponents.contains("..") { return false }
        let resolved = resolvedPath(std)
        let homeResolved = resolvedPath(home.standardizedFileURL)
        let forbidden = [homeResolved, homeResolved + "/Documents", homeResolved + "/Desktop", homeResolved + "/Downloads",
                         homeResolved + "/Library", "/", "/System", "/Applications", "/Users", "/Library"]
        if forbidden.contains(resolved) { return false }
        for f in ["/Documents/", "/Desktop/", "/Pictures/", "/Movies/", "/Music/"] where resolved.hasPrefix(homeResolved + f) { return false }
        if resolved.contains("/Logs/DiagnosticReports") { return false }
        if resolved.contains("/" + ownBundleID) || resolved.contains("/Mac Checkup") { return false }
        // macOS installers directly inside /Applications.
        if (resolved as NSString).deletingLastPathComponent == "/Applications" {
            let name = (resolved as NSString).lastPathComponent
            return name.hasPrefix("Install macOS") && name.hasSuffix(".app")
        }
        for root in allowedRoots(home: home) {
            let r = resolvedPath(root.standardizedFileURL)
            if resolved.hasPrefix(r + "/") { return true }
        }
        return false
    }

    /// Resolves symlinks of the deepest existing ancestor and appends the rest, so a link inside an allowed
    /// root is followed even when the final item does not exist (yet).
    static func resolvedPath(_ url: URL) -> String {
        var existing = url
        var rest: [String] = []
        let fm = FileManager.default
        while existing.path != "/" && !fm.fileExists(atPath: existing.path) && (try? fm.destinationOfSymbolicLink(atPath: existing.path)) == nil {
            rest.insert(existing.lastPathComponent, at: 0)
            existing.deleteLastPathComponent()
        }
        var base = existing.resolvingSymlinksInPath().path
        // Foundation strips /private from /private/var; put it back so roots and items compare equally.
        for p in ["/var", "/tmp", "/etc"] where base == p || base.hasPrefix(p + "/") { base = "/private" + base }
        return rest.isEmpty ? base : (base as NSString).appendingPathComponent(rest.joined(separator: "/"))
    }

    // MARK: Scan

    public static func scan(home: URL = FileManager.default.homeDirectoryForCurrentUser) async -> [CleanCategory] {
        let running = await MainActor.run { Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier).map { $0.lowercased() }) }
        let caches = home.appendingPathComponent("Library/Caches")
        var cats: [CleanCategory] = []
        let now = Date()
        // Temporary files (per-user temp folder), older than 7 days.
        let temp = FileManager.default.temporaryDirectory
        cats.append(CleanCategory(id: "temp", risk: .safe, selectedByDefault: true, needsAdmin: false, method: .deleteFiles,
                                  items: files(in: temp, home: home, olderThan: ageLimit, now: now)))
        // User caches except Apple-protected, running apps, browsers and our own.
        var cacheItems: [CleanItem] = []
        var browserItems: [CleanItem] = []
        var skipped = 0
        for child in (try? FileManager.default.contentsOfDirectory(at: caches, includingPropertiesForKeys: nil)) ?? [] {
            let name = child.lastPathComponent
            let lower = name.lowercased()
            if lower.hasPrefix("com.apple.") || lower == ownBundleID.lowercased() || running.contains(lower) { skipped += 1; continue }
            if browserCacheFolders.contains(where: { $0.split(separator: "/").first.map(String.init)?.lowercased() == lower }) {
                browserItems += files(in: child, home: home, olderThan: 2 * 86400, now: now, topLevel: name)
                continue
            }
            cacheItems += files(in: child, home: home, olderThan: ageLimit, now: now, topLevel: name)
        }
        var userCaches = CleanCategory(id: "caches", risk: .safe, selectedByDefault: true, needsAdmin: false, method: .deleteFiles, items: cacheItems)
        if skipped > 0 { userCaches.note = L.s("diag.clean.skippedProtected", "{0} folders skipped (Apple-protected or in use)", skipped) }
        cats.append(userCaches)
        cats.append(CleanCategory(id: "browsers", risk: .safe, selectedByDefault: false, needsAdmin: false, method: .deleteFiles, items: browserItems,
                                  note: L.s("diag.clean.browsersNote", "Only cache files: history, cookies and passwords are never touched.")))
        cats.append(CleanCategory(id: "quicklook", risk: .safe, selectedByDefault: true, needsAdmin: false, method: .tool, items: [], reportedBytes: 0))
        // Old app logs.
        let logs = home.appendingPathComponent("Library/Logs")
        let logItems = files(in: logs, home: home, olderThan: logAgeLimit, now: now).filter { !$0.url.path.contains("DiagnosticReports") }
        cats.append(CleanCategory(id: "logs", risk: .safe, selectedByDefault: false, needsAdmin: false, method: .deleteFiles, items: logItems))
        // Developer junk.
        let derived = home.appendingPathComponent("Library/Developer/Xcode/DerivedData")
        if FileManager.default.fileExists(atPath: derived.path) {
            cats.append(CleanCategory(id: "xcode", risk: .review, selectedByDefault: false, needsAdmin: false, method: .deleteFiles,
                                      items: files(in: derived, home: home, olderThan: 0, now: now)))
        }
        if FileManager.default.fileExists(atPath: "/Applications/Xcode.app") || FileManager.default.fileExists(atPath: home.appendingPathComponent("Library/Developer/CoreSimulator").path) {
            cats.append(CleanCategory(id: "simulators", risk: .review, selectedByDefault: false, needsAdmin: false, method: .tool, items: [], reportedBytes: 0))
        }
        // Homebrew download cache (preview with brew cleanup -n).
        if let brew = brewPath() {
            let r = await CommandRunner.run(brew, ["cleanup", "-n"], timeout: 60)
            let bytes = parseBrewPreview(r.stdout)
            cats.append(CleanCategory(id: "homebrew", risk: .safe, selectedByDefault: false, needsAdmin: false, method: .tool, items: [], reportedBytes: bytes))
        }
        // Trash (through Finder: ~/.Trash is privacy-protected).
        let trash = await trashInfo()
        cats.append(CleanCategory(id: "trash", risk: .review, selectedByDefault: false, needsAdmin: false, method: .tool, items: [],
                                  reportedBytes: trash.bytes, note: trash.count.map { L.s("diag.clean.trashCount", "{0} items", $0) }, available: trash.count != nil))
        // macOS installers.
        let installers = ((try? FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: "/Applications"), includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasPrefix("Install macOS") && $0.pathExtension == "app" }
            .map { CleanItem(url: $0, bytes: folderSize($0), topLevel: $0.lastPathComponent) }
        cats.append(CleanCategory(id: "installers", risk: .review, selectedByDefault: false, needsAdmin: false, method: .trashItems, items: installers))
        // Old iOS device backups (listed, off by default, moved to the Trash).
        let backups = home.appendingPathComponent("Library/Application Support/MobileSync/Backup")
        let backupItems = ((try? FileManager.default.contentsOfDirectory(at: backups, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
            .map { CleanItem(url: $0, bytes: folderSize($0), topLevel: $0.lastPathComponent) }
        cats.append(CleanCategory(id: "iosBackups", risk: .review, selectedByDefault: false, needsAdmin: false, method: .trashItems, items: backupItems))
        // System caches and rotated system logs (admin, off by default).
        let sysCaches = files(in: URL(fileURLWithPath: "/Library/Caches"), home: home, olderThan: 30 * 86400, now: now)
        let rotated = files(in: URL(fileURLWithPath: "/private/var/log"), home: home, olderThan: 7 * 86400, now: now)
            .filter { ["gz", "bz2", "xz"].contains($0.url.pathExtension) || $0.url.lastPathComponent.range(of: #"\.\d+$"#, options: .regularExpression) != nil }
        cats.append(CleanCategory(id: "systemCaches", risk: .review, selectedByDefault: false, needsAdmin: true, method: .adminDelete, items: sysCaches + rotated))
        // Downloaded update leftovers, never while an update may be staged.
        let updates = files(in: URL(fileURLWithPath: "/Library/Updates"), home: home, olderThan: 7 * 86400, now: now)
            .filter { !["index.plist", "ProductMetadata.plist"].contains($0.url.lastPathComponent) }
        cats.append(CleanCategory(id: "updates", risk: .safe, selectedByDefault: false, needsAdmin: true, method: .adminDelete, items: updates))
        return cats
    }

    /// Regular files under `root` older than `age` (by modification AND creation), never following links,
    /// skipping sockets/pipes and files owned by other users.
    static func files(in root: URL, home: URL, olderThan age: TimeInterval, now: Date, topLevel: String? = nil) -> [CleanItem] {
        var out: [CleanItem] = []
        let keys: [URLResourceKey] = [.isSymbolicLinkKey, .isRegularFileKey, .contentModificationDateKey, .creationDateKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey]
        guard let en = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys, options: [], errorHandler: { _, _ in true }) else { return [] }
        let uid = getuid()
        let rootPath = root.resolvingSymlinksInPath().path
        for case let url as URL in en {
            guard let v = try? url.resourceValues(forKeys: Set(keys)) else { continue }
            if v.isSymbolicLink == true { continue }
            guard v.isRegularFile == true else { continue }
            if age > 0 {
                let m = v.contentModificationDate ?? now, c = v.creationDate ?? now
                if now.timeIntervalSince(m) < age || now.timeIntervalSince(c) < age { continue }
            }
            var st = stat()
            if lstat(url.path, &st) == 0, st.st_uid != uid, root.path.hasPrefix(home.path) { continue }
            guard isAllowed(url, home: home) else { continue }
            let top = topLevel ?? topComponent(of: url, under: rootPath)
            out.append(CleanItem(url: url, bytes: UInt64(v.totalFileAllocatedSize ?? v.fileAllocatedSize ?? 0), topLevel: top))
        }
        return out
    }

    /// First path component of `url` below `rootPath` (both compared after resolving /var → /private/var style links).
    static func topComponent(of url: URL, under rootPath: String) -> String {
        let p = url.resolvingSymlinksInPath().path
        guard p.hasPrefix(rootPath + "/") else { return url.lastPathComponent }
        return String(p.dropFirst(rootPath.count + 1).split(separator: "/").first ?? Substring(url.lastPathComponent))
    }

    static func folderSize(_ url: URL) -> UInt64 {
        var total: UInt64 = 0
        guard let en = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.totalFileAllocatedSizeKey], options: [], errorHandler: { _, _ in true }) else { return 0 }
        for case let u as URL in en { total += UInt64((try? u.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize) ?? 0) }
        return total
    }

    static func brewPath() -> String? {
        ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"].first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// "==> This operation would free approximately 1.2GB of disk space." → bytes. Pure.
    static func parseBrewPreview(_ text: String) -> UInt64 {
        guard let m = PanicParser.firstMatch(#"approximately ([\d.]+)\s*([KMGT]?B)"#, in: text), let num = Double(m[1]) else { return 0 }
        let mult: Double = ["KB": 1e3, "MB": 1e6, "GB": 1e9, "TB": 1e12, "B": 1][m[2]] ?? 1
        return UInt64(num * mult)
    }

    static func trashInfo() async -> (count: Int?, bytes: UInt64?) {
        let r = await CommandRunner.runAppleScript("tell application \"Finder\" to count items of trash", timeout: 15)
        let count = Int(r.stdout.trimmingCharacters(in: .whitespacesAndNewlines))
        // Size: readable only with Full Disk Access; otherwise unknown.
        var bytes: UInt64?
        let trash = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash")
        if (try? FileManager.default.contentsOfDirectory(atPath: trash.path)) != nil { bytes = folderSize(trash) }
        return (count, bytes)
    }

    // MARK: Clean

    public static func clean(_ selection: [CleanCategory]) async -> CleanSummary {
        var s = CleanSummary()
        let home = FileManager.default.homeDirectoryForCurrentUser
        var adminPaths: [(String, UInt64)] = []
        for cat in selection {
            switch cat.method {
            case .deleteFiles:
                for item in cat.items {
                    guard isAllowed(item.url, home: home), (try? item.url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true else { s.skipped += 1; continue }
                    do { try FileManager.default.removeItem(at: item.url); s.removed += 1; s.freedBytes += item.bytes } catch { s.skipped += 1 }
                }
                removeEmptyFolders(cat.items.map { $0.url.deletingLastPathComponent() }, home: home)
            case .trashItems:
                for item in cat.items where isAllowed(item.url, home: home) {
                    do { try FileManager.default.trashItem(at: item.url, resultingItemURL: nil); s.removed += 1; s.freedBytes += item.bytes } catch { s.failed += 1 }
                }
            case .adminDelete:
                for item in cat.items where isAllowed(item.url, home: home) { adminPaths.append((item.url.path, item.bytes)) }
            case .tool:
                let ok = await runTool(cat.id)
                if ok { s.removed += 1; s.freedBytes += cat.bytes } else { s.failed += 1 }
            }
        }
        if !adminPaths.isEmpty {
            let script = adminPaths.map { CommandRunner.shellCommand("/bin/rm", ["-f", "--", $0.0]) }.joined(separator: "; ")
            let r = await CommandRunner.runAdmin(script: script, prompt: L.s("diag.clean.adminPrompt", "Mac Checkup wants to delete the system files you selected."))
            if r.cancelledByUser { s.cancelledAdmin = true } else {
                for (p, b) in adminPaths where !FileManager.default.fileExists(atPath: p) { s.removed += 1; s.freedBytes += b }
            }
        }
        ActivityLog.shared.add(tool: L.s("diag.clean.tool", "Auto-Clean"), note: L.s("diag.clean.freed", "about {0} freed", Format.bytes(s.freedBytes)),
                               kind: s.failed > 0 ? .warn : .ok)
        return s
    }

    static func runTool(_ id: String) async -> Bool {
        switch id {
        case "quicklook": return await CommandRunner.run("/usr/bin/qlmanage", ["-r", "cache"], timeout: 30).ok
        case "trash": return await CommandRunner.runAppleScript("tell application \"Finder\" to empty trash", timeout: 300).ok
        case "simulators": return await CommandRunner.run("/usr/bin/xcrun", ["simctl", "delete", "unavailable"], timeout: 300).ok
        case "homebrew":
            guard let brew = brewPath() else { return false }
            return await CommandRunner.run(brew, ["cleanup"], timeout: 600).ok
        default: return false
        }
    }

    /// Removes folders left empty by the clean (only inside the allow-list, never the roots).
    static func removeEmptyFolders(_ folders: [URL], home: URL) {
        for f in Set(folders.map(\.path)).sorted(by: { $0.count > $1.count }) {
            let u = URL(fileURLWithPath: f)
            guard isAllowed(u, home: home), let c = try? FileManager.default.contentsOfDirectory(atPath: f), c.isEmpty else { continue }
            try? FileManager.default.removeItem(at: u)
        }
    }
}

/// "Old system leftovers": local snapshots, installers and update downloads (analyse first, then act).
enum SystemLeftovers {
    struct Snapshot: Equatable { var name: String; var date: Date? }

    /// Pure: parses `tmutil listlocalsnapshots /` lines "com.apple.TimeMachine.2026-12-06-101500.local".
    static func parseSnapshots(_ text: String) -> [Snapshot] {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd-HHmmss"
        return text.split(separator: "\n").compactMap { raw in
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("com.apple.") else { return nil }
            var date: Date?
            if let r = line.range(of: #"\d{4}-\d{2}-\d{2}-\d{6}"#, options: .regularExpression) { date = f.date(from: String(line[r])) }
            return Snapshot(name: line, date: date)
        }
    }

    static func snapshots() async -> [Snapshot] {
        parseSnapshots(await CommandRunner.run("/usr/bin/tmutil", ["listlocalsnapshots", "/"], timeout: 20).stdout)
    }

    /// Purgeable space on the startup volume (important-usage minus plain available).
    static func purgeableBytes() -> UInt64? {
        let u = URL(fileURLWithPath: "/")
        guard let v = try? u.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]),
              let imp = v.volumeAvailableCapacityForImportantUsage, let avail = v.volumeAvailableCapacity else { return nil }
        return imp > Int64(avail) ? UInt64(imp - Int64(avail)) : 0
    }
}
