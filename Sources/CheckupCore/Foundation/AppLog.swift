import Foundation
import os

/// Rolling daily file log (Logs/maccheckup-YYYY-MM-DD.log, 7 files kept) mirrored to os.Logger.
/// Line format: `2026-12-06 14:03:11.123 [INF] (tid:1234) message`.
public enum AppLog {
    public enum Level: Int, Sendable { case debug = 0, info, warning, error, fatal
        var tag: String { ["DBG", "INF", "WRN", "ERR", "FTL"][rawValue] }
    }

    public static var minimumLevel: Level = .debug
    private static let queue = DispatchQueue(label: "maccheckup.log")
    private static let osLog = Logger(subsystem: AppPaths.bundleID, category: "app")
    private static var handle: FileHandle?
    private static var currentDay = ""
    private static var swallowedCounts: [String: Int] = [:]
    private static let keepFiles = 7

    private static let lineFormatter: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"; return f
    }()
    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"; return f
    }()

    public static var currentLogURL: URL {
        AppPaths.logs.appendingPathComponent("maccheckup-\(dayFormatter.string(from: Date())).log")
    }

    public static func debug(_ m: @autoclosure () -> String) { write(.debug, m()) }
    public static func info(_ m: @autoclosure () -> String) { write(.info, m()) }
    public static func warning(_ m: @autoclosure () -> String) { write(.warning, m()) }
    public static func error(_ m: @autoclosure () -> String) { write(.error, m()) }
    public static func fatal(_ m: @autoclosure () -> String) { write(.fatal, m()) }

    /// Logs an intentionally ignored error at most 3 times per call site and counts it (self-test reads the counters).
    public static func swallowed(_ error: Error, file: String = #fileID, line: Int = #line) {
        swallowed(String(describing: error), file: file, line: line)
    }

    public static func swallowed(_ message: String, file: String = #fileID, line: Int = #line) {
        let site = "\(file):\(line)"
        queue.async {
            let n = (swallowedCounts[site] ?? 0) + 1
            swallowedCounts[site] = n
            if n <= 3 { emit(.debug, "swallowed at \(site): \(message)") }
        }
    }

    /// Call-site -> count of swallowed errors in this session.
    public static var swallowedSummary: [String: Int] { queue.sync { swallowedCounts } }

    /// Writes a titled block of key/value fields.
    public static func section(_ title: String, _ fields: [(String, String)]) {
        info("── \(title) ──")
        for (k, v) in fields { info("  \(k): \(v)") }
    }

    /// Last `n` lines of today's log (for the Developer panel).
    public static func recentLines(_ n: Int) -> [String] {
        queue.sync {
            try? handle?.synchronize()
            guard let text = try? String(contentsOf: currentLogURL, encoding: .utf8) else { return [] }
            return Array(text.split(separator: "\n", omittingEmptySubsequences: true).suffix(n)).map(String.init)
        }
    }

    /// First line of a session: version, macOS, model, data folder.
    public static func logStartup() {
        let os = ProcessInfo.processInfo.operatingSystemVersionString
        info("Mac Checkup \(AppVersion.display) starting · macOS \(os) · \(MachineInfo.current.modelIdentifier) · data: \(AppPaths.dataRoot.path)")
    }

    private static func write(_ level: Level, _ message: String) {
        guard level.rawValue >= minimumLevel.rawValue else { return }
        var tid: UInt64 = 0
        pthread_threadid_np(nil, &tid)
        let stamp = Date()
        queue.async { emit(level, message, tid: tid, date: stamp) }
    }

    private static func emit(_ level: Level, _ message: String, tid: UInt64 = 0, date: Date = Date()) {
        switch level {
        case .debug: osLog.debug("\(message, privacy: .public)")
        case .info: osLog.info("\(message, privacy: .public)")
        case .warning: osLog.warning("\(message, privacy: .public)")
        case .error, .fatal: osLog.error("\(message, privacy: .public)")
        }
        let day = dayFormatter.string(from: date)
        if day != currentDay || handle == nil { rotate(to: day) }
        let line = "\(lineFormatter.string(from: date)) [\(level.tag)] (tid:\(tid)) \(message)\n"
        if let data = line.data(using: .utf8) { try? handle?.write(contentsOf: data) }
    }

    private static func rotate(to day: String) {
        try? handle?.close()
        currentDay = day
        let url = AppPaths.logs.appendingPathComponent("maccheckup-\(day).log")
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil)
        }
        handle = try? FileHandle(forWritingTo: url)
        _ = try? handle?.seekToEnd()
        let files = ((try? FileManager.default.contentsOfDirectory(atPath: AppPaths.logs.path)) ?? [])
            .filter { $0.hasPrefix("maccheckup-") && $0.hasSuffix(".log") }.sorted()
        for old in files.dropLast(keepFiles) {
            try? FileManager.default.removeItem(at: AppPaths.logs.appendingPathComponent(old))
        }
    }
}
