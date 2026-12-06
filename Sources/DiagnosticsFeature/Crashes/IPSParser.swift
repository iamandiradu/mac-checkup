import Foundation
import CheckupCore

/// Kind of a diagnostic report file. Classified primarily by file name and extension; the `.ips`
/// header's `bug_type` is only a hint because its values change between macOS releases.
public enum ReportKind: String, Codable, CaseIterable, Sendable {
    case panic, crash, fault, hang, spin, cpuResource, diskWrites, wakeups, jetsam, gpuRestart, sleepWake, shutdownStall, other

    /// Fatal app problems counted by the stability overview.
    var isAppCrash: Bool { self == .crash }
    var isHang: Bool { self == .hang || self == .spin }
    /// System-level events (low-memory kills, GPU restarts, sleep/wake failures, shutdown stalls).
    var isSystemEvent: Bool { self == .jetsam || self == .gpuRestart || self == .sleepWake || self == .shutdownStall }
    /// Resource reports and non-fatal faults: informational only.
    var isMinor: Bool { self == .cpuResource || self == .diskWrites || self == .wakeups || self == .fault || self == .other }

    var label: String {
        switch self {
        case .panic: return L.s("diag.kind.panic", "Kernel panic")
        case .crash: return L.s("diag.kind.crash", "App crash")
        case .fault: return L.s("diag.kind.fault", "App fault (not fatal)")
        case .hang: return L.s("diag.kind.hang", "App hang")
        case .spin: return L.s("diag.kind.spin", "App not responding")
        case .cpuResource: return L.s("diag.kind.cpuResource", "Heavy processor use")
        case .diskWrites: return L.s("diag.kind.diskWrites", "Heavy disk writing")
        case .wakeups: return L.s("diag.kind.wakeups", "Too many wake-ups")
        case .jetsam: return L.s("diag.kind.jetsam", "Low-memory app closures")
        case .gpuRestart: return L.s("diag.kind.gpuRestart", "Graphics restart")
        case .sleepWake: return L.s("diag.kind.sleepWake", "Sleep/wake failure")
        case .shutdownStall: return L.s("diag.kind.shutdownStall", "Slow shut down")
        case .other: return L.s("diag.kind.other", "Other report")
        }
    }
}

/// One file in a DiagnosticReports folder.
public struct DiagnosticReportFile: Identifiable, Codable, Equatable, Sendable {
    public var id: String          // file name
    public var url: URL
    public var kind: ReportKind
    public var date: Date
    public var process: String?
    public var bundleID: String?
    public var summary: String?

    public init(id: String, url: URL, kind: ReportKind, date: Date, process: String? = nil, bundleID: String? = nil, summary: String? = nil) {
        self.id = id; self.url = url; self.kind = kind; self.date = date
        self.process = process; self.bundleID = bundleID; self.summary = summary
    }
}

/// Decoded `.ips` report (one JSON header line + JSON body). Only the fields the UI needs are kept.
public struct IPSReport: Equatable, Sendable {
    public var bugType: String?
    public var appName: String?
    public var bundleID: String?
    public var appVersion: String?
    public var timestamp: Date?
    public var osVersion: String?
    public var incidentID: String?
    // Body fields (app crashes)
    public var processPath: String?
    public var exceptionType: String?
    public var signal: String?
    public var exceptionCodes: String?
    public var terminationIndicator: String?
    public var terminationNamespace: String?
    public var faultingThread: Int?
    public var crashedFrames: [String] = []
    public var thirdPartyImages: [String] = []
    /// Kernel panic text when the body holds one.
    public var panicString: String?
    /// Body text when it is not JSON (legacy text reports).
    public var bodyText: String?
    public var bodyIsJSON = false
}

public enum IPSParser {
    /// Parses an `.ips` report. Returns nil when the first line is not a JSON header.
    public static func parse(_ text: String) -> IPSReport? {
        let parts = text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
        guard let first = parts.first,
              let headerData = first.data(using: .utf8),
              let header = (try? JSONSerialization.jsonObject(with: headerData)) as? [String: Any] else { return nil }
        var r = IPSReport()
        r.bugType = stringValue(header["bug_type"])
        r.appName = header["app_name"] as? String ?? header["name"] as? String
        r.bundleID = header["bundleID"] as? String
        r.appVersion = header["app_version"] as? String
        r.osVersion = header["os_version"] as? String
        r.incidentID = header["incident_id"] as? String
        if let ts = header["timestamp"] as? String { r.timestamp = parseTimestamp(ts) }
        let bodyText = parts.count > 1 ? String(parts[1]) : ""
        if let data = bodyText.data(using: .utf8), !bodyText.isEmpty,
           let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            r.bodyIsJSON = true
            applyBody(body, to: &r)
        } else if !bodyText.isEmpty {
            r.bodyText = bodyText
            if bodyText.contains("panic(") { r.panicString = bodyText }
        }
        return r
    }

    static func applyBody(_ body: [String: Any], to r: inout IPSReport) {
        r.panicString = body["panicString"] as? String ?? body["macOSPanicString"] as? String
        r.processPath = body["procPath"] as? String
        if r.appName == nil { r.appName = body["procName"] as? String }
        if let ex = body["exception"] as? [String: Any] {
            r.exceptionType = ex["type"] as? String
            r.signal = ex["signal"] as? String
            r.exceptionCodes = ex["codes"] as? String
        }
        if let t = body["termination"] as? [String: Any] {
            r.terminationIndicator = t["indicator"] as? String
            r.terminationNamespace = t["namespace"] as? String
        }
        let images = body["usedImages"] as? [[String: Any]] ?? []
        if let ft = body["faultingThread"] as? Int {
            r.faultingThread = ft
            if let threads = body["threads"] as? [[String: Any]], ft >= 0, ft < threads.count,
               let frames = threads[ft]["frames"] as? [[String: Any]] {
                r.crashedFrames = frames.prefix(8).map { f in
                    let sym = f["symbol"] as? String ?? "???"
                    var image = ""
                    if let idx = f["imageIndex"] as? Int, idx >= 0, idx < images.count {
                        image = images[idx]["name"] as? String ?? ""
                    }
                    return image.isEmpty ? sym : "\(image)  \(sym)"
                }
            }
        }
        r.thirdPartyImages = images.compactMap { img -> String? in
            guard let path = img["path"] as? String else { return nil }
            if path.hasPrefix("/System/") || path.hasPrefix("/usr/lib/") { return nil }
            return img["name"] as? String ?? (path as NSString).lastPathComponent
        }
    }

    static func stringValue(_ v: Any?) -> String? {
        if let s = v as? String { return s }
        if let n = v as? NSNumber { return n.stringValue }
        return nil
    }

    /// "2026-12-03 21:43:22.00 +0100"
    static func parseTimestamp(_ s: String) -> Date? {
        for f in [tsFormatter, tsFormatterNoFraction] { if let d = f.date(from: s) { return d } }
        return nil
    }
    private static let tsFormatter: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH:mm:ss.SS Z"; return f
    }()
    private static let tsFormatterNoFraction: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH:mm:ss Z"; return f
    }()

    /// Classifies a report. File name wins; `bugType` is a hint for plain `.ips` files.
    public static func kind(bugType: String, fileName: String) -> ReportKind {
        let lower = fileName.lowercased()
        let ext = (lower as NSString).pathExtension
        if ext == "panic" || lower.hasPrefix("panic-full") || lower.hasPrefix("panic-base") || lower.hasPrefix("kernel-") { return .panic }
        if lower.hasPrefix("jetsamevent") { return .jetsam }
        if lower.hasPrefix("excuserfault_") { return .fault }
        if lower.hasPrefix("sleep wake failure") || lower.contains("sleepwake") { return .sleepWake }
        if lower.contains("gpurestart") || lower.contains("gpuevent") || lower.contains("gpu restart") { return .gpuRestart }
        if lower.contains("shutdown_stall") || lower.contains("shutdownstall") || lower.contains("shutdown stall") { return .shutdownStall }
        if lower.contains("cpu_resource") { return .cpuResource }
        if lower.contains("diskwrites_resource") { return .diskWrites }
        if lower.contains("wakeups_resource") { return .wakeups }
        switch ext {
        case "hang": return .hang
        case "spin": return .spin
        case "crash": return .crash
        case "diag": return .cpuResource
        case "ips":
            switch bugType {
            case "210", "110": return .panic
            case "309", "109": return .crash
            case "298": return .jetsam
            case "288", "409": return .hang
            case "202": return .cpuResource
            case "145": return .diskWrites
            case "142": return .wakeups
            case "284": return .gpuRestart
            default: return bugType.isEmpty ? .other : .crash
            }
        default: return .other
        }
    }
}

/// Text resource reports (`.diag`): "Event: disk writes" / "cpu usage" / "wakeups" and the summary line.
enum DiagParser {
    struct Info: Equatable { var kind: ReportKind; var command: String?; var identifier: String?; var date: Date?; var summary: String? }

    static func parse(_ text: String) -> Info {
        var info = Info(kind: .cpuResource)
        for raw in text.split(separator: "\n", omittingEmptySubsequences: true).prefix(60) {
            let line = String(raw)
            func value(_ prefix: String) -> String? {
                guard line.hasPrefix(prefix) else { return nil }
                return line.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
            }
            if let v = value("Event:") {
                let l = v.lowercased()
                if l.contains("disk write") { info.kind = .diskWrites }
                else if l.contains("wakeup") { info.kind = .wakeups }
                else if l.contains("cpu") { info.kind = .cpuResource }
                else if l.contains("hang") { info.kind = .hang }
            } else if let v = value("Command:") { info.command = v }
            else if let v = value("Identifier:") { info.identifier = v }
            else if let v = value("Date/Time:") { info.date = parseDiagDate(v) ?? IPSParser.parseTimestamp(v) }
            else if let v = value("Writes:") ?? value("CPU:") ?? value("Wakeups:") { info.summary = v }
        }
        return info
    }

    /// "2026-12-02 12:55:51.360 +0100"
    static func parseDiagDate(_ s: String) -> Date? {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS Z"
        return f.date(from: s)
    }
}
