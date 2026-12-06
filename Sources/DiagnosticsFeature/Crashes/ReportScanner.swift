import Foundation
import CheckupCore

/// Where the Crashes and Log pages read from: this Mac, another macOS volume or backup, a
/// `.logarchive`, or an unpacked sysdiagnose folder (all read-only).
public enum AnalysisSource: Equatable, Sendable {
    case thisMac
    case volume(URL)
    case archive(URL)
    case sysdiagnose(URL)

    public var isThisMac: Bool { self == .thisMac }

    public var displayName: String {
        switch self {
        case .thisMac: return L.s("diag.source.thisMac", "This Mac")
        case .volume(let u): return OtherVolume.describe(volume: u)
        case .archive(let u): return u.lastPathComponent
        case .sysdiagnose(let u): return u.lastPathComponent
        }
    }

    /// Folders holding DiagnosticReports for this source.
    public func reportFolders(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [URL] {
        switch self {
        case .thisMac:
            let sys = URL(fileURLWithPath: "/Library/Logs/DiagnosticReports")
            let user = home.appendingPathComponent("Library/Logs/DiagnosticReports")
            return [sys, sys.appendingPathComponent("Retired"), user, user.appendingPathComponent("Retired")]
        case .volume(let v):
            let sys = v.appendingPathComponent("Library/Logs/DiagnosticReports")
            var list = [sys, sys.appendingPathComponent("Retired")]
            let users = v.appendingPathComponent("Users")
            for u in (try? FileManager.default.contentsOfDirectory(at: users, includingPropertiesForKeys: nil)) ?? [] {
                let d = u.appendingPathComponent("Library/Logs/DiagnosticReports")
                list.append(d); list.append(d.appendingPathComponent("Retired"))
            }
            return list
        case .archive: return []
        case .sysdiagnose(let d):
            return [d.appendingPathComponent("crashes_and_spins"), d.appendingPathComponent("crashes_and_spins/Retired")]
        }
    }

    /// The `.logarchive` to read with `log show --archive`, when this source has one.
    public var logArchive: URL? {
        switch self {
        case .thisMac, .volume: return nil
        case .archive(let u): return u
        case .sysdiagnose(let d):
            let fm = FileManager.default
            let direct = d.appendingPathComponent("system_logs.logarchive")
            if fm.fileExists(atPath: direct.path) { return direct }
            let found = (try? fm.contentsOfDirectory(at: d, includingPropertiesForKeys: nil))?.first { $0.pathExtension == "logarchive" }
            return found
        }
    }
}

public enum ReportScanner {
    static let extensions: Set<String> = ["ips", "panic", "crash", "hang", "spin", "diag"]

    public struct Result: Sendable {
        public var reports: [DiagnosticReportFile]
        /// Folders that exist but could not be read (permissions).
        public var unreadable: [URL]
    }

    /// Lists every report in the source's folders (newest first). Reads only the header of each file.
    public static func scan(_ source: AnalysisSource) -> Result {
        let fm = FileManager.default
        var out: [DiagnosticReportFile] = []
        var unreadable: [URL] = []
        var seen = Set<String>()
        for folder in source.reportFolders() {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: folder.path, isDirectory: &isDir), isDir.boolValue else { continue }
            guard let items = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey, .creationDateKey, .isRegularFileKey]) else {
                unreadable.append(folder); continue
            }
            for url in items {
                let name = url.lastPathComponent
                guard extensions.contains(url.pathExtension.lowercased()), !seen.contains(name) else { continue }
                let vals = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey, .isRegularFileKey])
                guard vals?.isRegularFile == true else { continue }
                seen.insert(name)
                let fileDate = vals?.creationDate ?? vals?.contentModificationDate ?? Date.distantPast
                out.append(describe(url: url, fileDate: fileDate))
            }
        }
        out.sort { $0.date > $1.date }
        return Result(reports: out, unreadable: unreadable)
    }

    /// Reads the head of a report and classifies it.
    static func describe(url: URL, fileDate: Date) -> DiagnosticReportFile {
        let name = url.lastPathComponent
        let head = readHead(url, bytes: 8192)
        return describe(name: name, url: url, head: head, fileDate: fileDate)
    }

    /// Pure part of `describe` (unit-tested).
    static func describe(name: String, url: URL, head: String, fileDate: Date) -> DiagnosticReportFile {
        let ext = (name as NSString).pathExtension.lowercased()
        if ext == "diag" || (ext != "ips" && !head.hasPrefix("{")) {
            let d = DiagParser.parse(head)
            var kind = IPSParser.kind(bugType: "", fileName: name)
            if ext == "diag" { kind = d.kind }
            return DiagnosticReportFile(id: name, url: url, kind: kind, date: d.date ?? fileDate,
                                        process: d.command ?? processFromFileName(name), bundleID: d.identifier, summary: d.summary)
        }
        let firstLine = head.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? ""
        var header: [String: Any] = [:]
        if let data = firstLine.data(using: .utf8), let h = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] { header = h }
        let bug = IPSParser.stringValue(header["bug_type"]) ?? ""
        let kind = IPSParser.kind(bugType: bug, fileName: name)
        let date = (header["timestamp"] as? String).flatMap(IPSParser.parseTimestamp) ?? fileDate
        let app = header["app_name"] as? String ?? header["name"] as? String ?? (kind == .panic || kind == .jetsam ? nil : processFromFileName(name))
        return DiagnosticReportFile(id: name, url: url, kind: kind, date: date, process: app,
                                    bundleID: header["bundleID"] as? String, summary: header["os_version"] as? String)
    }

    /// "Google Chrome_2026-12-02-092227_BLD.diag" → "Google Chrome"; "ExcUserFault_steam_osx-2026-…" → "steam_osx".
    static func processFromFileName(_ name: String) -> String? {
        var base = (name as NSString).deletingPathExtension
        if base.hasPrefix("ExcUserFault_") { base = String(base.dropFirst("ExcUserFault_".count)) }
        guard let r = base.range(of: #"[-_]\d{4}-\d{2}-\d{2}-\d{6}"#, options: .regularExpression) else { return nil }
        let p = String(base[..<r.lowerBound])
        return p.isEmpty ? nil : p
    }

    static func readHead(_ url: URL, bytes: Int) -> String {
        guard let h = try? FileHandle(forReadingFrom: url) else { return "" }
        defer { try? h.close() }
        let data = (try? h.read(upToCount: bytes)) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    static func readFull(_ url: URL, maxBytes: Int = 16 * 1024 * 1024) -> String? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        guard let data = try? h.read(upToCount: maxBytes) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    /// Removes the user name and home path from report text (diagnostic package, copy).
    public static func redact(_ text: String) -> String {
        var t = text
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        t = t.replacingOccurrences(of: home, with: "~")
        let user = NSUserName()
        if user.count > 2 { t = t.replacingOccurrences(of: "/Users/\(user)", with: "/Users/<user>") }
        return t
    }
}

/// Unexpected shut downs from the unified log ("Previous shutdown cause: N").
enum ShutdownReader {
    struct Event: Equatable { var date: Date; var cause: Int }

    static func read(days: Int, archive: URL? = nil) async -> [Event] {
        guard archive != nil || CommandRunner.isAdminUser else { return [] }
        var args = ["show", "--style", "ndjson", "--predicate", #"process == "kernel" AND eventMessage BEGINSWITH "Previous shutdown cause""#]
        if let archive { args += ["--archive", archive.path] } else { args += ["--last", "\(days)d"] }
        let r = await CommandRunner.run("/usr/bin/log", args, timeout: 45, maxOutputBytes: 4 * 1024 * 1024)
        return parse(r.stdout)
    }

    static func parse(_ ndjson: String) -> [Event] {
        ndjson.split(separator: "\n").compactMap { line -> Event? in
            guard let e = LogParser.event(ndjsonLine: String(line)), let c = Stability.shutdownCause(e.message) else { return nil }
            return Event(date: e.date, cause: c)
        }
    }
}
