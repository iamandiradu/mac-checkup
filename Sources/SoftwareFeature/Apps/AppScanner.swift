import Foundation
import CoreServices
import AppKit
import CheckupCore

/// Finds installed apps and reads their facts. Fast pass (Info.plist, header, signature summary, Spotlight dates)
/// is followed by a background size pass cached per bundle with its modification stamp.
enum AppScanner {
    static var userAppsFolder: String { NSHomeDirectory() + "/Applications" }

    /// Folders scanned, with whether they hold macOS's own apps.
    static var roots: [(path: String, system: Bool)] {
        [("/Applications", false), (userAppsFolder, false), ("/System/Applications", true)]
    }

    /// Every .app in the roots, one level of sub-folders deep (Utilities, vendor folders, Setapp).
    static func bundlePaths() -> [(path: String, system: Bool)] {
        let fm = FileManager.default
        var out: [(String, Bool)] = []
        var seen = Set<String>()
        for root in roots {
            guard let items = try? fm.contentsOfDirectory(atPath: root.path) else { continue }
            for name in items where !name.hasPrefix(".") {
                let p = root.path + "/" + name
                if name.hasSuffix(".app") {
                    if seen.insert(p).inserted { out.append((p, root.system)) }
                    continue
                }
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: p, isDirectory: &isDir), isDir.boolValue,
                      let sub = try? fm.contentsOfDirectory(atPath: p) else { continue }
                for s in sub where s.hasSuffix(".app") {
                    let sp = p + "/" + s
                    if seen.insert(sp).inserted { out.append((sp, root.system)) }
                }
            }
        }
        return out
    }

    static func scan() -> [InstalledApp] {
        let sizeCache = SizeCache.load()
        return bundlePaths().compactMap { read(path: $0.path, system: $0.system, sizeCache: sizeCache) }
    }

    static func read(path: String, system: Bool, sizeCache: SizeCache? = nil) -> InstalledApp? {
        let url = URL(fileURLWithPath: path)
        let fm = FileManager.default
        let isWrapped = fm.fileExists(atPath: path + "/WrappedBundle") || fm.fileExists(atPath: path + "/Wrapper")
        var infoURL = url.appendingPathComponent("Contents/Info.plist")
        var innerBundle = url
        if isWrapped, let wrapped = try? fm.destinationOfSymbolicLink(atPath: path + "/WrappedBundle") {
            innerBundle = url.appendingPathComponent(wrapped)
            infoURL = innerBundle.appendingPathComponent("Info.plist")
        }
        let info = (NSDictionary(contentsOf: infoURL) as? [String: Any]) ?? [:]
        let name = (info["CFBundleDisplayName"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            ?? (info["CFBundleName"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            ?? (url.lastPathComponent as NSString).deletingPathExtension
        var app = InstalledApp(id: path, name: (url.lastPathComponent as NSString).deletingPathExtension.isEmpty ? name : (url.lastPathComponent as NSString).deletingPathExtension,
                               bundleID: info["CFBundleIdentifier"] as? String,
                               version: info["CFBundleShortVersionString"] as? String,
                               sizeBytes: nil, arch: .unknown, source: .unknown, lastUsed: nil, installed: nil, isSystem: system)
        app.build = info["CFBundleVersion"] as? String
        app.sparkleFeedURL = info["SUFeedURL"] as? String
        if let exe = info["CFBundleExecutable"] as? String {
            let exeURL = isWrapped ? innerBundle.appendingPathComponent(exe) : url.appendingPathComponent("Contents/MacOS/\(exe)")
            app.executablePath = exeURL.path
            app.arch = MachOArch.arch(executable: exeURL, isIOS: isWrapped)
        } else if isWrapped {
            app.arch = .iOS
        }
        let hasReceipt = fm.fileExists(atPath: path + "/Contents/_MASReceipt/receipt") || isWrapped
        let sig = CodeSigning.info(path: path)
        app.teamID = sig.teamID
        app.developer = sig.developer
        app.source = source(hasReceipt: hasReceipt, signature: sig.kind, system: system)
        if app.source == .appStore && app.developer == nil { app.developer = info["NSHumanReadableCopyright"].flatMap { $0 as? String }.map(copyrightOwner) }
        if let rv = try? url.resourceValues(forKeys: [.addedToDirectoryDateKey, .contentModificationDateKey, .creationDateKey]) {
            app.installed = rv.addedToDirectoryDate ?? rv.creationDate
            app.updated = rv.contentModificationDate
        }
        if let md = MDItemCreate(kCFAllocatorDefault, path as CFString) {
            app.lastUsed = MDItemCopyAttribute(md, kMDItemLastUsedDate) as? Date
            app.useCount = (MDItemCopyAttribute(md, "kMDItemUseCount" as CFString) as? NSNumber)?.intValue
            if app.installed == nil { app.installed = MDItemCopyAttribute(md, kMDItemDateAdded) as? Date }
        } else {
            app.spotlightIndexed = false
        }
        app.uninstallerPath = findUninstaller(appPath: path)
        if let cache = sizeCache, let stamp = app.updated, let s = cache.size(path: path, stamp: stamp) { app.sizeBytes = s }
        return app
    }

    /// Pure: source from receipt and signature.
    static func source(hasReceipt: Bool, signature: SignatureKind, system: Bool) -> AppSource {
        if system { return .apple }
        if hasReceipt || signature == .appStore { return .appStore }
        switch signature {
        case .apple: return .apple
        case .developerID: return .identified
        case .adHoc, .unsigned, .invalid: return .unsigned
        default: return .unknown
        }
    }

    /// Pure: "Copyright © 2024 Example Ltd. All rights reserved." -> "Example Ltd."
    static func copyrightOwner(_ s: String) -> String {
        var t = s
        for token in ["Copyright", "©", "(c)", "(C)"] { t = t.replacingOccurrences(of: token, with: "") }
        t = t.replacingOccurrences(of: #"\d{4}(\s*[-–]\s*\d{4})?,?"#, with: "", options: .regularExpression)
        if let r = t.range(of: "All rights reserved", options: .caseInsensitive) { t = String(t[..<r.lowerBound]) }
        return t.trimmingCharacters(in: CharacterSet(charactersIn: " .,")).isEmpty ? s : t.trimmingCharacters(in: CharacterSet(charactersIn: " ,"))
    }

    /// A vendor uninstaller next to the app (vendor folder) or inside it.
    static func findUninstaller(appPath: String) -> String? {
        let fm = FileManager.default
        let parent = (appPath as NSString).deletingLastPathComponent
        var candidates: [String] = []
        if !["/Applications", userAppsFolder, "/System/Applications"].contains(parent) {
            candidates += ((try? fm.contentsOfDirectory(atPath: parent)) ?? []).map { parent + "/" + $0 }
        }
        candidates += ((try? fm.contentsOfDirectory(atPath: appPath + "/Contents/Resources")) ?? []).map { appPath + "/Contents/Resources/" + $0 }
        return candidates.first { isUninstallerName(($0 as NSString).lastPathComponent) }
    }

    /// Pure: "Uninstall Foo.app", "Foo Uninstaller.app", "uninstall.sh".
    static func isUninstallerName(_ n: String) -> Bool {
        let l = n.lowercased()
        guard l.contains("uninstall") else { return false }
        return l.hasSuffix(".app") || l.hasSuffix(".sh") || l.hasSuffix(".command") || l.hasSuffix(".tool")
    }

    // MARK: Size

    /// Allocated size of a folder within a time budget. Returns (bytes, complete).
    static func folderSize(_ url: URL, budget: TimeInterval = 20, maxFiles: Int = 300_000) -> (UInt64, Bool) {
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .isRegularFileKey]
        guard let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys, options: [], errorHandler: { _, _ in true }) else { return (0, false) }
        let deadline = Date().addingTimeInterval(budget)
        var total: UInt64 = 0
        var n = 0
        for case let f as URL in e {
            n += 1
            if n % 500 == 0 && (Date() > deadline || n > maxFiles) { return (total, false) }
            guard let v = try? f.resourceValues(forKeys: Set(keys)), v.isRegularFile == true else { continue }
            total += UInt64(v.totalFileAllocatedSize ?? v.fileAllocatedSize ?? 0)
        }
        return (total, true)
    }

    struct SizeCache: Codable {
        struct Entry: Codable { var stamp: Double; var bytes: UInt64 }
        var entries: [String: Entry] = [:]

        static func load() -> SizeCache { AppPaths.readJSON(SizeCache.self, from: SoftFiles.appSizes) ?? SizeCache() }
        func save() { try? AppPaths.writeJSON(self, to: SoftFiles.appSizes) }
        func size(path: String, stamp: Date) -> UInt64? {
            guard let e = entries[path], abs(e.stamp - stamp.timeIntervalSince1970) < 1 else { return nil }
            return e.bytes
        }
        mutating func set(path: String, stamp: Date, bytes: UInt64) {
            entries[path] = Entry(stamp: stamp.timeIntervalSince1970, bytes: bytes)
        }
    }
}
