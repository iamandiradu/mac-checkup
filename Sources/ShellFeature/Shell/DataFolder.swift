import Foundation
import AppKit
import CheckupCore

/// Data folder facts for Settings > Data & reports: path, portable mode, size per sub-folder,
/// legacy-layout migration and cleaning old logs/reports.
enum DataFolder {
    /// Sub-folders the app expects (created on demand by AppPaths).
    static let expectedFolders = ["Logs", "Reports", "Screenshots", "Snapshots", "SmartHistory", "Benchmark", "Languages", "Backups", "cache"]
    /// Folder name used by early development builds.
    static let legacyName = "MacCheckup"

    struct Entry: Identifiable, Equatable {
        var name: String
        var bytes: UInt64
        var files: Int
        var id: String { name }
    }

    /// Size of every top-level item of `root` (folders summed recursively), largest first. Pure on the file tree.
    static func sizeSummary(root: URL) -> [Entry] {
        let fm = FileManager.default
        let items = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey, .totalFileAllocatedSizeKey, .fileSizeKey])) ?? []
        var out: [Entry] = []
        for item in items {
            let isDir = (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if isDir {
                let (b, n) = folderSize(item)
                out.append(Entry(name: item.lastPathComponent, bytes: b, files: n))
            } else {
                out.append(Entry(name: item.lastPathComponent, bytes: fileSize(item), files: 1))
            }
        }
        return out.sorted { $0.bytes != $1.bytes ? $0.bytes > $1.bytes : $0.name < $1.name }
    }

    static func folderSize(_ url: URL) -> (bytes: UInt64, files: Int) {
        guard let en = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey]) else { return (0, 0) }
        var total: UInt64 = 0, count = 0
        for case let f as URL in en {
            guard (try? f.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
            total += fileSize(f); count += 1
        }
        return (total, count)
    }

    static func fileSize(_ url: URL) -> UInt64 {
        UInt64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }

    /// Expected sub-folders that are missing (layout check). Missing folders are harmless: they are created on use.
    static func missingFolders(root: URL) -> [String] {
        expectedFolders.filter { !FileManager.default.fileExists(atPath: root.appendingPathComponent($0).path) }
    }

    // MARK: Old files

    struct OldFile: Identifiable, Equatable {
        var url: URL
        var bytes: UInt64
        var modified: Date
        var id: String { url.path }
    }

    /// App logs older than 7 days, sensor CSVs older than 30 days, reports and screenshots older than 90 days.
    static func oldFiles(root: URL, now: Date = Date()) -> [OldFile] {
        let rules: [(String, Int)] = [("Logs", 7), ("Reports", 90), ("Screenshots", 90), ("SelfTest-Results", 30)]
        var out: [OldFile] = []
        for (folder, days) in rules {
            let dir = root.appendingPathComponent(folder)
            let cutoff = now.addingTimeInterval(-Double(days) * 86_400)
            let items = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey])) ?? []
            for item in items {
                guard let m = try? item.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, m < cutoff else { continue }
                let isDir = (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                out.append(OldFile(url: item, bytes: isDir ? folderSize(item).bytes : fileSize(item), modified: m))
            }
        }
        return out.sorted { $0.modified < $1.modified }
    }

    /// Moves files to the Trash (can be put back from there). Returns how many were moved.
    @discardableResult
    static func trash(_ files: [OldFile]) -> Int {
        var n = 0
        for f in files {
            do { try FileManager.default.trashItem(at: f.url, resultingItemURL: nil); n += 1 } catch { AppLog.swallowed(error) }
        }
        return n
    }

    // MARK: Migration from an older layout

    static var legacyFolder: URL? {
        guard !AppPaths.isPortable else { return nil }
        let base = AppPaths.dataRoot.deletingLastPathComponent().appendingPathComponent(legacyName, isDirectory: true)
        var dir: ObjCBool = false
        guard base.standardizedFileURL != AppPaths.dataRoot.standardizedFileURL,
              FileManager.default.fileExists(atPath: base.path, isDirectory: &dir), dir.boolValue else { return nil }
        return base
    }

    /// Moves every item of `source` into `destination` without overwriting anything that already exists.
    /// Returns (moved, skipped). The source folder is removed when it ends up empty.
    @discardableResult
    static func migrate(from source: URL, to destination: URL) -> (moved: Int, skipped: Int) {
        let fm = FileManager.default
        var moved = 0, skipped = 0
        try? fm.createDirectory(at: destination, withIntermediateDirectories: true)
        let items = (try? fm.contentsOfDirectory(at: source, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        for item in items {
            let target = destination.appendingPathComponent(item.lastPathComponent)
            let isDir = (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if fm.fileExists(atPath: target.path) {
                if isDir {
                    let r = migrate(from: item, to: target)
                    moved += r.moved; skipped += r.skipped
                } else {
                    skipped += 1
                }
                continue
            }
            do { try fm.moveItem(at: item, to: target); moved += 1 } catch { skipped += 1; AppLog.swallowed(error) }
        }
        if ((try? fm.contentsOfDirectory(atPath: source.path)) ?? ["x"]).isEmpty { try? fm.removeItem(at: source) }
        return (moved, skipped)
    }

    @MainActor
    static func reveal(_ url: URL) { NSWorkspace.shared.activateFileViewerSelecting([url]) }

    @MainActor
    static func open(_ url: URL) { NSWorkspace.shared.open(url) }
}
