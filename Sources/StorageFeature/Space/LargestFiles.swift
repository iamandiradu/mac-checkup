import Foundation
import CheckupCore

/// Largest-files filters, relative ages and protected-folder rules (pure, unit-tested).
public enum LargestFiles {
    public enum Filter: String, CaseIterable, Identifiable {
        case all, media, images, archives, old
        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .all: return L.s("storage.space.filter.all", "All")
            case .media: return L.s("storage.space.filter.media", "Videos & media")
            case .images: return L.s("storage.space.filter.images", "Disk images & installers")
            case .archives: return L.s("storage.space.filter.archives", "Archives")
            case .old: return L.s("storage.space.filter.old", "Older than 1 year")
            }
        }
    }

    public static func apply(_ f: Filter, to files: [LargeFile], now: Date = Date(), limit: Int = 50) -> [LargeFile] {
        let out: [LargeFile]
        switch f {
        case .all: out = files
        case .media: out = files.filter { SpaceCategory.mediaExt.contains($0.url.pathExtension.lowercased()) }
        case .images: out = files.filter { $0.category == .diskImages }
        case .archives: out = files.filter { $0.category == .archives }
        case .old: out = files.filter { ($0.modified ?? now) < now.addingTimeInterval(-365 * 86400) }
        }
        return Array(out.sorted { $0.size > $1.size }.prefix(limit))
    }

    /// "today" / "yesterday" / "12 days ago" / "3 months ago" / "2 years ago".
    public static func age(_ d: Date?, now: Date = Date()) -> String? {
        guard let d else { return nil }
        let days = Int(now.timeIntervalSince(d) / 86400)
        switch days {
        case ..<1: return L.s("storage.age.today", "today")
        case 1: return L.s("storage.age.yesterday", "yesterday")
        case 2..<60: return L.s("storage.age.days", "{0} days ago", days)
        case 60..<730: return L.s("storage.age.months", "{0} months ago", days / 30)
        default: return L.s("storage.age.years", "{0} years ago", days / 365)
        }
    }

    /// Folders that are never moved to the Trash from the space map.
    public static func isProtected(_ url: URL, home: URL) -> Bool {
        let p = url.standardizedFileURL.path
        let h = home.standardizedFileURL.path
        let fixed: Set<String> = ["/", "/System", "/Library", "/Applications", "/Users", "/private", "/usr", "/bin", "/sbin", "/opt",
                                  "/System/Volumes/Data", "/System/Volumes/Data/Users", "/System/Volumes/Data/Applications",
                                  "/System/Volumes/Data/Library", h, h + "/Library", h + "/Documents", h + "/Desktop", h + "/Downloads"]
        if fixed.contains(p) { return true }
        if p.hasPrefix("/System/") && !p.hasPrefix("/System/Volumes/Data/") { return true }
        if p.hasPrefix("/usr/") && !p.hasPrefix("/usr/local/") { return true }
        return false
    }

    /// Program files warrant an extra warning before trashing.
    public static func isProgram(_ url: URL) -> Bool {
        url.pathExtension == "app" || url.path.hasPrefix("/Applications/") || url.path.contains("/Library/Application Support/")
    }
}
