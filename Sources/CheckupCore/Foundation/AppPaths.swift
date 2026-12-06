import Foundation

/// Every file the app writes lives under one data folder.
/// Default: ~/Library/Application Support/Mac Checkup. Portable: a writable "Mac Checkup Data"
/// folder next to the .app. Tests/tools can override with the MACCHECKUP_DATA_DIR environment variable.
public enum AppPaths {
    public static let appName = "Mac Checkup"
    public static let bundleID = "com.maccheckup.app"

    public private(set) static var isPortable = false

    public static let dataRoot: URL = {
        let fm = FileManager.default
        if let override = ProcessInfo.processInfo.environment["MACCHECKUP_DATA_DIR"], !override.isEmpty {
            let u = URL(fileURLWithPath: override, isDirectory: true)
            try? fm.createDirectory(at: u, withIntermediateDirectories: true)
            return u
        }
        if let portable = portableCandidate(), isWritableDirectory(portable) {
            isPortable = true
            return portable
        }
        let base = (try? fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true))
            ?? fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        let u = base.appendingPathComponent(appName, isDirectory: true)
        try? fm.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()

    /// "Mac Checkup Data" next to the .app bundle, only when running from a real bundle that is not translocated.
    static func portableCandidate() -> URL? {
        let bundle = Bundle.main.bundleURL
        guard bundle.pathExtension == "app", !bundle.path.contains("/AppTranslocation/") else { return nil }
        let candidate = bundle.deletingLastPathComponent().appendingPathComponent("\(appName) Data", isDirectory: true)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: candidate.path, isDirectory: &isDir), isDir.boolValue else { return nil }
        return candidate
    }

    public static func isWritableDirectory(_ url: URL) -> Bool {
        let probe = url.appendingPathComponent(".probe-\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: probe.path, contents: Data()) else { return false }
        try? FileManager.default.removeItem(at: probe)
        return true
    }

    /// Returns (and creates) a sub-folder of the data root, e.g. `folder("Logs")`.
    public static func folder(_ name: String) -> URL {
        let u = dataRoot.appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    /// A file directly in the data root, e.g. `file("settings.json")`.
    public static func file(_ name: String) -> URL { dataRoot.appendingPathComponent(name) }

    public static var logs: URL { folder("Logs") }
    public static var reportsDefault: URL { folder("Reports") }
    public static var screenshots: URL { folder("Screenshots") }
    public static var snapshots: URL { folder("Snapshots") }
    public static var smartHistory: URL { folder("SmartHistory") }
    public static var benchmark: URL { folder("Benchmark") }
    public static var languages: URL { folder("Languages") }
    public static var backups: URL { folder("Backups") }
    /// Cache folder keyed by machine id so data from another Mac is never reused (portable mode).
    public static var cache: URL { folder("cache/\(MachineInfo.current.machineID)") }

    /// Report folder chosen in Settings, falling back to the default when missing or not writable.
    public static var reportsEffective: URL {
        if let custom = SettingsStore.shared.settings.reportFolder, !custom.isEmpty {
            let u = URL(fileURLWithPath: custom, isDirectory: true)
            if isWritableDirectory(u) { return u }
        }
        return reportsDefault
    }

    /// Timestamp for file names: yyyyMMdd_HHmm (invariant locale).
    public static func fileStamp(_ date: Date = Date(), seconds: Bool = false) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = seconds ? "yyyyMMdd_HHmmss" : "yyyyMMdd_HHmm"
        return f.string(from: date)
    }

    /// Atomic JSON write (temp file + rename).
    public static func writeJSON<T: Encodable>(_ value: T, to url: URL) throws {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        try enc.encode(value).write(to: url, options: .atomic)
    }

    public static func readJSON<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return try? dec.decode(type, from: data)
    }
}
