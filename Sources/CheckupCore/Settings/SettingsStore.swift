import Foundation
import Combine

/// Observable settings store backed by settings.json in the data folder (atomic writes, tolerant load).
/// Feature modules read shared values from `settings` and keep their own values through `value(_:default:)`.
public final class SettingsStore: ObservableObject {
    public static let shared = SettingsStore(url: AppPaths.file("settings.json"))

    @Published public private(set) var settings: AppSettings
    public let url: URL
    private let writeQueue = DispatchQueue(label: "maccheckup.settings")

    public init(url: URL) {
        self.url = url
        if let data = try? Data(contentsOf: url), let s = try? SettingsStore.decoder.decode(AppSettings.self, from: data) {
            settings = s
        } else {
            var s = AppSettings()
            s.language = LanguageStore.preferredSystemLanguage()
            settings = s
        }
    }

    static var decoder: JSONDecoder { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }
    static var encoder: JSONEncoder {
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = [.prettyPrinted, .sortedKeys]; return e
    }

    /// Changes settings and saves. Call on the main thread from UI code.
    public func update(_ change: (inout AppSettings) -> Void) {
        var copy = settings
        change(&copy)
        copy.validate()
        guard copy != settings else { return }
        settings = copy
        save()
    }

    public func save() {
        let snapshot = settings
        let url = self.url
        writeQueue.async {
            do { try SettingsStore.encoder.encode(snapshot).write(to: url, options: .atomic) }
            catch { AppLog.error("settings save failed: \(error)") }
        }
    }

    /// Blocks until pending writes are on disk (used before relaunch and in tests).
    public func flush() { writeQueue.sync {} }

    // MARK: Module-owned values ("<module>.<name>")

    public func value<T: Codable>(_ key: String, default defaultValue: T) -> T {
        settings.module[key]?.decode(T.self) ?? defaultValue
    }

    public func setValue<T: Codable>(_ key: String, _ value: T?) {
        update { s in
            if let value, let json = JSONValue.from(value) { s.module[key] = json } else { s.module.removeValue(forKey: key) }
        }
    }

    // MARK: Backup

    public func export(to destination: URL) throws {
        try SettingsStore.encoder.encode(settings).write(to: destination, options: .atomic)
    }

    public enum ImportError: Error { case notMacCheckupSettings }

    /// Validates that the file really is a Mac Checkup settings file, then replaces the current settings.
    public func importSettings(from source: URL) throws {
        let data = try Data(contentsOf: source)
        guard let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              raw["appID"] as? String == AppSettings.marker, raw["schemaVersion"] is Int else {
            throw ImportError.notMacCheckupSettings
        }
        let imported = try SettingsStore.decoder.decode(AppSettings.self, from: data)
        settings = imported
        save()
    }

    public func resetToDefaults() {
        var s = AppSettings()
        s.language = LanguageStore.preferredSystemLanguage()
        settings = s
        save()
    }
}
