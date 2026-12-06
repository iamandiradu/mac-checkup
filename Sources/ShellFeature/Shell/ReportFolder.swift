import Foundation
import AppKit
import CheckupCore

enum ReportFolderState: Equatable {
    case ok, missing, notWritable, networkUnavailable

    var severity: Severity { self == .ok ? .ok : .warning }
    var text: String {
        switch self {
        case .ok: L.s("shell.reports.state.ok", "Reports can be saved here.")
        case .missing: L.s("shell.reports.state.missing", "This folder does not exist any more. Reports go to the default folder until you choose another one.")
        case .notWritable: L.s("shell.reports.state.notWritable", "Mac Checkup cannot write to this folder. Reports go to the default folder.")
        case .networkUnavailable: L.s("shell.reports.state.network", "The network drive is not connected. Reports go to the default folder until it is mounted again.")
        }
    }
}

/// Report folder choice (local folder or a mounted network share under /Volumes).
enum ReportFolder {
    /// Validates a folder by looking at it and writing/deleting a probe file.
    static func validate(_ path: String) -> ReportFolderState {
        validate(path, fileExists: { p in
            var dir: ObjCBool = false
            return FileManager.default.fileExists(atPath: p, isDirectory: &dir) && dir.boolValue
        }, mountedVolumes: mountedVolumeNames(), probe: { p in AppPaths.isWritableDirectory(URL(fileURLWithPath: p, isDirectory: true)) })
    }

    /// Pure decision with injected file-system facts (unit-tested).
    static func validate(_ path: String, fileExists: (String) -> Bool, mountedVolumes: Set<String>, probe: (String) -> Bool) -> ReportFolderState {
        let trimmed = path.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return .missing }
        if let volume = volumeName(of: trimmed), !mountedVolumes.contains(volume) { return .networkUnavailable }
        guard fileExists(trimmed) else { return .missing }
        return probe(trimmed) ? .ok : .notWritable
    }

    /// "/Volumes/Share/Reports" → "Share"; nil for paths on the startup disk.
    static func volumeName(of path: String) -> String? {
        let comps = (path as NSString).standardizingPath.split(separator: "/").map(String.init)
        guard comps.count >= 2, comps[0] == "Volumes" else { return nil }
        return comps[1]
    }

    static func mountedVolumeNames() -> Set<String> {
        Set((try? FileManager.default.contentsOfDirectory(atPath: "/Volumes")) ?? [])
    }

    /// True when the path lives on a network file system (SMB/AFP/NFS/WebDAV).
    static func isNetworkPath(_ path: String) -> Bool {
        let url = URL(fileURLWithPath: path)
        if let v = try? url.resourceValues(forKeys: [.volumeIsLocalKey]), let local = v.volumeIsLocal { return !local }
        return false
    }

    /// Effective folder shown in Settings (what reports will really use right now).
    static var effectivePath: String { AppPaths.reportsEffective.path }

    @MainActor
    static func choose() -> String? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = L.s("shell.reports.choosePrompt", "Use this folder")
        panel.message = L.s("shell.reports.chooseMessage", "Choose where reports are saved. A folder on a connected network drive (under /Volumes) works too.")
        if let current = SettingsStore.shared.settings.reportFolder { panel.directoryURL = URL(fileURLWithPath: current) }
        return panel.runModal() == .OK ? panel.url?.path : nil
    }
}
