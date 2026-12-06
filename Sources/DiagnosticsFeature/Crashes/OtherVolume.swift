import Foundation
import AppKit
import CheckupCore

/// Another macOS installation (external boot volume, clone, Time Machine backup) found under /Volumes.
public struct OtherMacVolume: Identifiable, Equatable, Sendable {
    public var url: URL
    public var name: String
    public var version: String?
    public var lastUsed: Date?
    public var panics = 0
    public var crashes = 0
    public var hasLogs = false
    public var id: String { url.path }
}

public enum OtherVolume {
    /// "macOS 15.2 (24C101)" from a SystemVersion.plist dictionary (pure).
    public static func version(fromPlist dict: [String: Any]) -> String? {
        guard let v = dict["ProductVersion"] as? String else { return nil }
        let name = dict["ProductName"] as? String ?? "macOS"
        if let b = dict["ProductBuildVersion"] as? String { return "\(name) \(v) (\(b))" }
        return "\(name) \(v)"
    }

    static func describe(volume: URL) -> String {
        let plist = volume.appendingPathComponent("System/Library/CoreServices/SystemVersion.plist")
        let dict = NSDictionary(contentsOf: plist) as? [String: Any] ?? [:]
        let v = version(fromPlist: dict)
        return v.map { "\($0) – \(volume.lastPathComponent)" } ?? volume.lastPathComponent
    }

    /// Mounted volumes other than the startup disk that hold a macOS installation (or its Data volume).
    public static func detect() -> [OtherMacVolume] {
        let fm = FileManager.default
        let urls = fm.mountedVolumeURLs(includingResourceValuesForKeys: [.volumeNameKey], options: [.skipHiddenVolumes]) ?? []
        var out: [OtherMacVolume] = []
        for v in urls where v.path != "/" && v.path.hasPrefix("/Volumes/") {
            let plist = v.appendingPathComponent("System/Library/CoreServices/SystemVersion.plist")
            let reports = v.appendingPathComponent("Library/Logs/DiagnosticReports")
            let hasSystem = fm.fileExists(atPath: plist.path)
            guard hasSystem || fm.fileExists(atPath: reports.path) else { continue }
            let dict = NSDictionary(contentsOf: plist) as? [String: Any] ?? [:]
            var item = OtherMacVolume(url: v, name: (try? v.resourceValues(forKeys: [.volumeNameKey]).volumeName) ?? v.lastPathComponent,
                                      version: version(fromPlist: dict))
            let scan = ReportScanner.scan(.volume(v))
            item.panics = scan.reports.filter { $0.kind == .panic }.count
            item.crashes = scan.reports.filter { $0.kind == .crash }.count
            item.lastUsed = scan.reports.first?.date ?? (try? fm.attributesOfItem(atPath: v.appendingPathComponent("private/var/log").path)[.modificationDate] as? Date)
            item.hasLogs = fm.fileExists(atPath: v.appendingPathComponent("private/var/db/diagnostics").path)
            out.append(item)
        }
        return out
    }

    /// Lets the user pick a `.logarchive` or an unpacked sysdiagnose folder.
    @MainActor
    public static func pickArchive() -> AnalysisSource? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = false
        panel.message = L.s("diag.source.pickMessage", "Choose a .logarchive (from 'log collect') or an unpacked sysdiagnose folder")
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return classify(url)
    }

    /// Pure-ish: decides how to read a picked folder.
    static func classify(_ url: URL) -> AnalysisSource? {
        if url.pathExtension == "logarchive" { return .archive(url) }
        let fm = FileManager.default
        if fm.fileExists(atPath: url.appendingPathComponent("crashes_and_spins").path)
            || ((try? fm.contentsOfDirectory(atPath: url.path))?.contains { $0.hasSuffix(".logarchive") } ?? false) {
            return .sysdiagnose(url)
        }
        if fm.fileExists(atPath: url.appendingPathComponent("Library/Logs/DiagnosticReports").path) { return .volume(url) }
        return nil
    }
}
