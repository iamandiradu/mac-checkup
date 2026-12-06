import Foundation
import CheckupCore

/// One leftover found after an app was moved to the Trash.
struct LeftoverItem: Identifiable, Equatable, Sendable {
    var url: URL
    var sizeBytes: UInt64?
    var systemWide: Bool
    var selected: Bool
    var id: String { url.path }
}

enum Leftovers {
    /// Folders inside ~/Library where apps keep their data, keyed by bundle id (or exact name).
    static let userLocations: [(folder: String, byID: Bool, byName: Bool, suffixes: [String])] = [
        ("Library/Application Support", true, true, [""]),
        ("Library/Caches", true, true, [""]),
        ("Library/Preferences", true, false, [".plist"]),
        ("Library/Containers", true, false, [""]),
        ("Library/Saved Application State", true, false, [".savedState"]),
        ("Library/HTTPStorages", true, false, ["", ".binarycookies"]),
        ("Library/WebKit", true, false, [""]),
        ("Library/Logs", true, true, [""]),
        ("Library/Cookies", true, false, [".binarycookies"]),
        ("Library/Application Scripts", true, false, [""]),
    ]

    /// Shared roots that must never be proposed themselves.
    static func sharedRoots(home: URL) -> Set<String> {
        var s: Set<String> = ["/", "/Library", "/Applications", "/System", "/Users", "/usr", "/private", "/opt",
                              "/Library/Application Support", "/Library/LaunchAgents", "/Library/LaunchDaemons",
                              "/Library/PrivilegedHelperTools", "/Library/Preferences", "/Library/Caches"]
        s.insert(home.path)
        s.insert(home.appendingPathComponent("Library").path)
        for l in userLocations { s.insert(home.appendingPathComponent(l.folder).path) }
        s.insert(home.appendingPathComponent("Library/Group Containers").path)
        s.insert(home.appendingPathComponent("Library/LaunchAgents").path)
        s.insert(home.appendingPathComponent("Library/Preferences/ByHost").path)
        return s
    }

    /// Pure: every path where data of this app may live (existence is checked by the caller).
    static func candidates(bundleID: String, name: String, home: URL) -> [URL] {
        var out: [URL] = []
        let id = bundleID.trimmingCharacters(in: .whitespaces)
        let n = name.trimmingCharacters(in: .whitespaces)
        for loc in userLocations {
            let base = home.appendingPathComponent(loc.folder)
            for suffix in loc.suffixes {
                if loc.byID && !id.isEmpty { out.append(base.appendingPathComponent(id + suffix)) }
                if loc.byName && !n.isEmpty && n != id { out.append(base.appendingPathComponent(n + suffix)) }
            }
        }
        if !id.isEmpty {
            out.append(home.appendingPathComponent("Library/LaunchAgents/\(id).plist"))
            out.append(home.appendingPathComponent("Library/Caches/com.plausiblelabs.crashreporter.data/\(id)"))
        }
        var seen = Set<String>()
        return out.filter { seen.insert($0.path).inserted && isSafe($0, bundleID: id, home: home, name: n) }
    }

    /// System-wide candidates (unticked by default, moved with one admin prompt).
    static func systemCandidates(bundleID: String, name: String) -> [URL] {
        var out: [URL] = []
        if !name.isEmpty { out.append(URL(fileURLWithPath: "/Library/Application Support/\(name)")) }
        if !bundleID.isEmpty {
            out.append(URL(fileURLWithPath: "/Library/Application Support/\(bundleID)"))
            out.append(URL(fileURLWithPath: "/Library/Preferences/\(bundleID).plist"))
            out.append(URL(fileURLWithPath: "/Library/LaunchAgents/\(bundleID).plist"))
            out.append(URL(fileURLWithPath: "/Library/LaunchDaemons/\(bundleID).plist"))
        }
        return out
    }

    /// Pure guard: the path must name the app exactly (bundle id or exact app name as one path component, or
    /// the id plus a known suffix), must not be a shared root, must not be under /System and must not be Apple data.
    /// `teamID` admits "<team>.<group>" Group Containers; `verifiedAgents` admits LaunchAgent plists whose program
    /// was checked to live inside the app.
    static func isSafe(_ url: URL, bundleID: String, home: URL, name: String = "", teamID: String? = nil,
                       verifiedAgents: Set<String> = []) -> Bool {
        let path = url.standardizedFileURL.path
        if path.hasPrefix("/System/") || path == "/System" { return false }
        if sharedRoots(home: home).contains(path) { return false }
        let id = bundleID.lowercased()
        if id.hasPrefix("com.apple.") { return false }
        let last = url.lastPathComponent.lowercased()
        let parent = url.deletingLastPathComponent().standardizedFileURL.path
        if parent == home.appendingPathComponent("Library/LaunchAgents").path {
            return verifiedAgents.contains(path) || (!id.isEmpty && last == id + ".plist")
        }
        if parent == home.appendingPathComponent("Library/Group Containers").path {
            guard let team = teamID?.lowercased(), team.count >= 5 else { return false }
            return last.hasPrefix(team + ".") && last.count > team.count + 1
        }
        if parent == "/Library/PrivilegedHelperTools" {
            return !id.isEmpty && (last == id || last.hasPrefix(id + "."))
        }
        if !id.isEmpty {
            let allowed = ["", ".plist", ".savedstate", ".binarycookies"]
            if allowed.contains(where: { last == id + $0 }) { return true }
            // ByHost preference files: "<id>.<hardware uuid>.plist"
            if last.hasPrefix(id + ".") && last.hasSuffix(".plist") && url.deletingLastPathComponent().lastPathComponent == "ByHost" {
                let middle = last.dropFirst(id.count + 1).dropLast(6)
                return middle.range(of: "^[0-9a-f-]{8,}$", options: .regularExpression) != nil
            }
        }
        if !name.isEmpty, name.count >= 3, last == name.lowercased() {
            // A bare name is accepted only directly inside a known data folder, never as a vendor folder elsewhere.
            let knownParents = userLocations.map { home.appendingPathComponent($0.folder).path } + ["/Library/Application Support"]
            return knownParents.contains(parent)
        }
        return false
    }

    /// Group Containers named "<team>.<group>" are proposed only when no other installed app has that team.
    static func groupContainers(teamID: String?, home: URL, otherTeams: Set<String>) -> [URL] {
        guard let team = teamID, !team.isEmpty, !otherTeams.contains(team) else { return [] }
        let base = home.appendingPathComponent("Library/Group Containers")
        let items = (try? FileManager.default.contentsOfDirectory(atPath: base.path)) ?? []
        return items.filter { $0.hasPrefix(team + ".") }.map { base.appendingPathComponent($0) }
    }

    /// Plists in ~/Library/LaunchAgents whose program lived inside the app bundle.
    static func launchAgents(appPath: String, home: URL) -> [URL] {
        let dir = home.appendingPathComponent("Library/LaunchAgents")
        let files = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return files.filter { $0.hasSuffix(".plist") }.compactMap { f in
            let url = dir.appendingPathComponent(f)
            guard let data = try? Data(contentsOf: url),
                  let item = LaunchPlist.parse(data, url: url, domain: .userAgent),
                  let exe = item.executable, exe.hasPrefix(appPath + "/") else { return nil }
            return url
        }
    }

    /// Finds existing leftovers with their sizes. Runs in the background. Every result passes `isSafe`.
    static func find(app: InstalledApp, otherTeams: Set<String>, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [LeftoverItem] {
        let fm = FileManager.default
        let id = app.bundleID ?? ""
        let agents = launchAgents(appPath: app.path, home: home)
        let verified = Set(agents.map { $0.standardizedFileURL.path })
        let team = (app.teamID.map { otherTeams.contains($0) } ?? true) ? nil : app.teamID
        var urls = candidates(bundleID: id, name: app.name, home: home)
        urls += groupContainers(teamID: team, home: home, otherTeams: otherTeams)
        urls += agents
        if !id.isEmpty {
            let byHost = home.appendingPathComponent("Library/Preferences/ByHost")
            for f in (try? fm.contentsOfDirectory(atPath: byHost.path)) ?? [] where f.hasPrefix(id + ".") {
                urls.append(byHost.appendingPathComponent(f))
            }
        }
        var system = systemCandidates(bundleID: id, name: app.name)
        if !id.isEmpty {
            let dir = "/Library/PrivilegedHelperTools"
            for f in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] where f == id || f.hasPrefix(id + ".") {
                system.append(URL(fileURLWithPath: dir + "/" + f))
            }
        }
        var out: [LeftoverItem] = []
        var seen = Set<String>()
        func add(_ u: URL, systemWide: Bool) {
            guard seen.insert(u.path).inserted, fm.fileExists(atPath: u.path),
                  isSafe(u, bundleID: id, home: home, name: app.name, teamID: team, verifiedAgents: verified) else { return }
            out.append(LeftoverItem(url: u, sizeBytes: size(of: u), systemWide: systemWide, selected: !systemWide))
        }
        urls.forEach { add($0, systemWide: false) }
        system.forEach { add($0, systemWide: true) }
        return out
    }

    static func size(of url: URL) -> UInt64? {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { return nil }
        if !isDir.boolValue {
            return (try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey]))?.totalFileAllocatedSize.map(UInt64.init)
        }
        let (bytes, _) = AppScanner.folderSize(url, budget: 5)
        return bytes
    }
}

/// Installer receipts (pkgutil) that belong to an app.
enum PackageReceipts {
    /// Pure: package ids from `pkgutil --pkgs` that start with the bundle id or its vendor prefix + name.
    static func matching(_ pkgsText: String, bundleID: String) -> [String] {
        guard !bundleID.isEmpty, !bundleID.hasPrefix("com.apple.") else { return [] }
        return pkgsText.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0 == bundleID || $0.hasPrefix(bundleID + ".") }
    }
}
