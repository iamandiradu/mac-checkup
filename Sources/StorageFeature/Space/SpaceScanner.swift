import Foundation
import CheckupCore

/// Colour category of a block in the space map (macOS names of SMD Win's categories).
public enum SpaceCategory: String, CaseIterable, Codable, Sendable {
    case documents, downloads, apps, games, macOS, developer, safeToRemove, archives, diskImages, other, smaller

    public var title: String {
        switch self {
        case .documents: return L.s("storage.cat.documents", "Documents & media")
        case .downloads: return L.s("storage.cat.downloads", "Downloads")
        case .apps: return L.s("storage.cat.apps", "Applications & app data")
        case .games: return L.s("storage.cat.games", "Games")
        case .macOS: return L.s("storage.cat.macos", "macOS")
        case .developer: return L.s("storage.cat.developer", "Developer")
        case .safeToRemove: return L.s("storage.cat.safe", "Safe to remove")
        case .archives: return L.s("storage.cat.archives", "Archives")
        case .diskImages: return L.s("storage.cat.images", "Disk images & installers")
        case .other: return L.s("storage.cat.other", "Other")
        case .smaller: return L.s("storage.cat.smaller", "Smaller items")
        }
    }

    static let mediaExt: Set<String> = ["jpg", "jpeg", "png", "heic", "gif", "tiff", "raw", "cr2", "nef", "dng", "mov", "mp4", "m4v", "avi", "mkv",
                                        "mp3", "m4a", "aac", "wav", "flac", "aiff", "pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "pages", "numbers", "key"]
    static let archiveExt: Set<String> = ["zip", "tar", "gz", "tgz", "bz2", "xz", "7z", "rar", "xip"]
    static let imageExt: Set<String> = ["dmg", "pkg", "iso", "ipsw", "img", "sparseimage", "sparsebundle", "mpkg"]

    /// Pure classification by path (home-relative rules first, then the file extension).
    public static func of(path: String, home: String) -> SpaceCategory {
        let p = path
        let ext = (p as NSString).pathExtension.lowercased()
        if imageExt.contains(ext) { return .diskImages }
        if archiveExt.contains(ext) { return .archives }
        let h = home.hasSuffix("/") ? String(home.dropLast()) : home
        func under(_ s: String) -> Bool { p == s || p.hasPrefix(s + "/") }
        if under(h + "/Library/Caches") || under(h + "/.Trash") || under(h + "/Library/Logs") || under(h + "/Library/Developer/Xcode/DerivedData") { return .safeToRemove }
        if under(h + "/Downloads") { return .downloads }
        if under(h + "/Library/Developer") || p.contains("/node_modules/") || p.hasSuffix("/node_modules") || under("/opt/homebrew") || under("/usr/local/Homebrew")
            || under("/Applications/Xcode.app") || under("/Library/Developer") { return .developer }
        if p.contains("/Steam/") || p.localizedCaseInsensitiveContains("/Games/") || p.contains("/CrossOver/") { return .games }
        if under(h + "/Documents") || under(h + "/Desktop") || under(h + "/Pictures") || under(h + "/Movies") || under(h + "/Music") || mediaExt.contains(ext) { return .documents }
        if under("/Applications") || under(h + "/Applications") || under(h + "/Library/Application Support") || under(h + "/Library/Containers")
            || under(h + "/Library/Group Containers") || p.hasSuffix(".app") { return .apps }
        if under("/System") || under("/Library") || under("/private") || under("/usr") || under("/bin") || under("/sbin")
            || p.hasPrefix("/System/Volumes/Data/private") || p.hasPrefix("/System/Volumes/Data/Library") { return .macOS }
        return .other
    }
}

/// One node of the scanned tree. Files under `SpaceScanner.fileKeepBytes` are folded into the parent's `smallBytes`.
public final class SpaceNode: Identifiable, @unchecked Sendable {
    public let url: URL
    public let name: String
    public let isDirectory: Bool
    public var size: UInt64 = 0
    public var fileCount = 0
    public var smallBytes: UInt64 = 0
    public var modified: Date?
    public var children: [SpaceNode] = []
    public weak var parent: SpaceNode?
    public var category: SpaceCategory = .other
    public var id: String { url.path }

    public init(url: URL, name: String, isDirectory: Bool) {
        self.url = url; self.name = name; self.isDirectory = isDirectory
    }
}

public struct LargeFile: Identifiable, Equatable, Sendable {
    public var url: URL
    public var size: UInt64
    public var modified: Date?
    public var category: SpaceCategory
    public var id: String { url.path }
}

public struct SpaceScanResult {
    public var root: SpaceNode
    public var largest: [LargeFile]
    public var files: Int
    public var duration: TimeInterval
    public var unreadableFolders: Int
    public var protectedSkipped: [String]
}

/// Scans a folder or volume with allocated sizes. Skips other volumes and symbolic links, never follows firmlink loops
/// (the boot disk is scanned through its Data volume), cancellable. Background priority.
@MainActor
public final class SpaceScanner: ObservableObject {
    public static let shared = SpaceScanner()
    public nonisolated static let fileKeepBytes: UInt64 = 512 * 1024
    public nonisolated static let largestCount = 200

    @Published public private(set) var state: LoadState<SpaceScanResult> = .empty("")
    @Published public private(set) var scanning = false
    @Published public private(set) var filesSeen = 0
    @Published public private(set) var currentFolder = ""
    @Published public private(set) var root: URL?
    private var flag = StopFlag()

    public func scan(root: URL) {
        cancel()
        flag = StopFlag()
        self.root = root
        scanning = true
        filesSeen = 0
        state = .loading
        let f = flag
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        Task.detached(priority: .utility) {
            let r = SpaceWalker(flag: f, home: home).run(root: root)
            await MainActor.run {
                guard !f.isStopped else { return }   // stopped scans are ignored on arrival
                let s = SpaceScanner.shared
                s.scanning = false
                if let r {
                    s.state = .loaded(r)
                    if r.unreadableFolders > 0 && r.files < 10 {
                        s.state = .noPermission(hint: L.s("storage.space.no-access", "macOS did not allow reading this folder. Give Mac Checkup Full Disk Access to scan it; folders you can open are scanned without it."),
                                                action: .url(SettingsPane.fullDiskAccess))
                    }
                } else {
                    s.state = .failed(L.s("storage.space.failed", "The folder could not be read."))
                }
            }
        }
    }

    public func cancel() {
        guard scanning else { return }
        flag.stop()
        scanning = false
        state = .empty(L.s("storage.space.stopped", "Scan stopped."))
    }

    nonisolated static func progress(files: Int, folder: String) {
        DispatchQueue.main.async { SpaceScanner.shared.filesSeen = files; SpaceScanner.shared.currentFolder = folder }
    }

    /// Removes a node from the current result after it was moved to the Trash.
    public func removed(_ url: URL) {
        guard case .loaded(var r) = state else { return }
        func strip(_ n: SpaceNode) -> UInt64? {
            if let i = n.children.firstIndex(where: { $0.url == url }) {
                let s = n.children[i].size; n.children.remove(at: i); n.size -= min(n.size, s); return s
            }
            for c in n.children where c.isDirectory && url.path.hasPrefix(c.url.path + "/") {
                if let s = strip(c) { n.size -= min(n.size, s); return s }
            }
            return nil
        }
        _ = strip(r.root)
        r.largest.removeAll { $0.url == url || $0.url.path.hasPrefix(url.path + "/") }
        state = .loaded(r)
    }
}

/// The recursive walk (background thread).
struct SpaceWalker {
    let flag: StopFlag
    let home: String
    let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey,
                                  .contentModificationDateKey, .volumeIdentifierKey, .isPackageKey]

    final class Acc { var files = 0; var unreadable = 0; var largest: [LargeFile] = []; var lastReport = Date() }

    func run(root: URL) -> SpaceScanResult? {
        let start = Date()
        guard let rv = try? root.resourceValues(forKeys: [.volumeIdentifierKey, .isDirectoryKey]), rv.isDirectory == true else { return nil }
        let volume = rv.volumeIdentifier as? NSObject
        let node = SpaceNode(url: root, name: root.lastPathComponent.isEmpty ? root.path : root.lastPathComponent, isDirectory: true)
        node.category = SpaceCategory.of(path: root.path, home: home)
        let acc = Acc()
        walk(node, volume: volume, acc: acc, depth: 0)
        let largest = acc.largest.sorted { $0.size > $1.size }
        return SpaceScanResult(root: node, largest: Array(largest.prefix(SpaceScanner.largestCount)), files: acc.files,
                               duration: Date().timeIntervalSince(start), unreadableFolders: acc.unreadable, protectedSkipped: [])
    }

    func walk(_ dir: SpaceNode, volume: NSObject?, acc: Acc, depth: Int) {
        if flag.isStopped { return }
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: dir.url, includingPropertiesForKeys: keys, options: []) else {
            acc.unreadable += 1; return
        }
        for u in items {
            if flag.isStopped { return }
            guard let rv = try? u.resourceValues(forKeys: Set(keys)) else { continue }
            if rv.isSymbolicLink == true { continue }
            if let v = rv.volumeIdentifier as? NSObject, let volume, !v.isEqual(volume) { continue }   // other volume
            let path = u.path
            if rv.isDirectory == true {
                // firmlink / system duplicates when scanning "/"
                if path == "/System/Volumes" || path == "/Volumes" || path == "/dev" { continue }
                let child = SpaceNode(url: u, name: u.lastPathComponent, isDirectory: true)
                child.parent = dir
                child.modified = rv.contentModificationDate
                let cat = SpaceCategory.of(path: path, home: home)
                child.category = cat == .other ? dir.category : cat
                walk(child, volume: volume, acc: acc, depth: depth + 1)
                dir.size += child.size
                dir.fileCount += child.fileCount
                if child.size > 0 { dir.children.append(child) }
            } else {
                let size = UInt64(rv.totalFileAllocatedSize ?? rv.fileAllocatedSize ?? 0)
                acc.files += 1
                dir.size += size
                dir.fileCount += 1
                var cat = SpaceCategory.of(path: path, home: home)
                if cat == .other { cat = dir.category }
                if size >= SpaceScanner.fileKeepBytes {
                    let f = SpaceNode(url: u, name: u.lastPathComponent, isDirectory: false)
                    f.size = size; f.fileCount = 1; f.modified = rv.contentModificationDate; f.parent = dir; f.category = cat
                    dir.children.append(f)
                    if size >= 10 << 20 {
                        acc.largest.append(LargeFile(url: u, size: size, modified: rv.contentModificationDate, category: cat))
                        if acc.largest.count > SpaceScanner.largestCount * 4 {
                            acc.largest.sort { $0.size > $1.size }
                            acc.largest.removeLast(acc.largest.count - SpaceScanner.largestCount)
                        }
                    }
                } else {
                    dir.smallBytes += size
                }
                if acc.files % 2000 == 0, Date().timeIntervalSince(acc.lastReport) > 0.3 {
                    acc.lastReport = Date()
                    SpaceScanner.progress(files: acc.files, folder: dir.url.path)
                }
            }
        }
        dir.children.sort { $0.size > $1.size }
    }
}
