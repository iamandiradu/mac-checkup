import Foundation
import AppKit
import UniformTypeIdentifiers
import CheckupCore

struct LanguagePackInfo: Equatable {
    var code: String
    var name: String
    var keyCount: Int
    /// English keys the pack does not translate (they fall back to English).
    var missingKeys: Int
}

enum LanguagePackError: Error, Equatable {
    case notJSON
    case notObject
    case missingMeta
    case invalidCode(String)
    case nonStringValue(String)
    case placeholderMismatch([String])
    case empty

    var text: String {
        switch self {
        case .notJSON: L.s("shell.lang.err.notJSON", "This file is not a JSON language pack.")
        case .notObject: L.s("shell.lang.err.notObject", "The file must contain one JSON object with texts.")
        case .missingMeta: L.s("shell.lang.err.meta", "The pack has no \"_meta\" entry with \"code\" and \"name\".")
        case .invalidCode(let c): L.s("shell.lang.err.code", "\"{0}\" is not a valid language code (use two or three letters, e.g. \"it\").", c)
        case .nonStringValue(let k): L.s("shell.lang.err.value", "The entry \"{0}\" is not a text.", k)
        case .placeholderMismatch(let keys): L.s("shell.lang.err.placeholders", "Some texts use different placeholders than English: {0}", keys.prefix(5).joined(separator: ", "))
        case .empty: L.s("shell.lang.err.empty", "The pack contains no texts.")
        }
    }
}

/// Validation and import of user language packs (same flat JSON format as the built-in packs).
enum LanguagePackImport {
    /// Validates against the English texts currently loaded in the app.
    static func validate(_ data: Data) -> Result<LanguagePackInfo, LanguagePackError> {
        let store = LanguageStore.shared
        var english: [String: String] = [:]
        for k in store.keys(for: "en") { if let v = store.rawText(k, language: "en") { english[k] = v } }
        return validate(data, english: english)
    }

    /// Pure validation: JSON object, `_meta.code`/`_meta.name`, string values, placeholder parity with English.
    static func validate(_ data: Data, english: [String: String]) -> Result<LanguagePackInfo, LanguagePackError> {
        guard let any = try? JSONSerialization.jsonObject(with: data) else { return .failure(.notJSON) }
        guard let raw = any as? [String: Any] else { return .failure(.notObject) }
        guard let meta = raw["_meta"] as? [String: Any],
              let code = (meta["code"] as? String)?.trimmingCharacters(in: .whitespaces),
              let name = (meta["name"] as? String)?.trimmingCharacters(in: .whitespaces), !name.isEmpty else {
            return .failure(.missingMeta)
        }
        guard isValidCode(code) else { return .failure(.invalidCode(code)) }
        var texts: [String: String] = [:]
        for (k, v) in raw where k != "_meta" {
            guard let s = v as? String else { return .failure(.nonStringValue(k)) }
            texts[k] = s
        }
        guard !texts.isEmpty else { return .failure(.empty) }
        let mismatched = texts.compactMap { k, v -> String? in
            guard let en = english[k] else { return nil }
            return L.placeholders(in: en) == L.placeholders(in: v) ? nil : k
        }.sorted()
        guard mismatched.isEmpty else { return .failure(.placeholderMismatch(mismatched)) }
        let missing = english.keys.filter { texts[$0] == nil }.count
        return .success(LanguagePackInfo(code: code.lowercased(), name: name, keyCount: texts.count, missingKeys: missing))
    }

    static func isValidCode(_ code: String) -> Bool {
        let parts = code.split(separator: "-", omittingEmptySubsequences: false)
        guard let first = parts.first, (2...3).contains(first.count), first.allSatisfy({ $0.isASCII && $0.isLetter }) else { return false }
        return parts.dropFirst().allSatisfy { (2...4).contains($0.count) && $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) } }
    }

    /// Destination of an imported pack.
    static func destination(for info: LanguagePackInfo) -> URL {
        AppPaths.languages.appendingPathComponent("\(info.code).json")
    }

    /// Copies a validated pack into the data folder and reloads packs. Existing pack is backed up first.
    static func install(_ data: Data, info: LanguagePackInfo) throws {
        let dest = destination(for: info)
        if FileManager.default.fileExists(atPath: dest.path) {
            let backup = AppPaths.backups.appendingPathComponent("language-\(info.code)-\(AppPaths.fileStamp(seconds: true)).json")
            try? FileManager.default.copyItem(at: dest, to: backup)
        }
        try data.write(to: dest, options: .atomic)
        LanguageStore.shared.loadUserPacks()
        AppLog.info("language pack imported: \(info.code) (\(info.name)), \(info.keyCount) texts")
    }

    /// English template with every key the app knows (for translators).
    static func englishTemplate() -> Data {
        let store = LanguageStore.shared
        var obj: [String: Any] = ["_meta": ["code": "xx", "name": "New language"]]
        for k in store.keys(for: "en") { obj[k] = store.rawText(k, language: "en") ?? "" }
        return (try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys])) ?? Data()
    }

    /// English keys not translated in a language (built-in or imported).
    static func missingKeyCount(code: String) -> Int {
        let store = LanguageStore.shared
        return store.keys(for: "en").subtracting(store.keys(for: code)).count
    }

    /// Imported pack files in the data folder.
    static func importedPacks() -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: AppPaths.languages, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    // MARK: UI flows

    @MainActor
    static func runImport() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.message = L.s("shell.lang.importMessage", "Choose a language pack (.json) to add to Mac Checkup.")
        guard panel.runModal() == .OK, let url = panel.url, let data = try? Data(contentsOf: url) else { return }
        switch validate(data) {
        case .failure(let e):
            Confirm.inform(title: L.s("shell.lang.importFailed", "This language pack cannot be used"), message: e.text)
        case .success(let info):
            let exists = FileManager.default.fileExists(atPath: destination(for: info).path)
            let message = L.s("shell.lang.importSummary", "{0} ({1}): {2} texts, {3} texts missing (shown in English).", info.name, info.code, info.keyCount, info.missingKeys)
            if exists || LanguageStore.builtIn.contains(info.code) {
                guard Confirm.ask(title: L.s("shell.lang.replaceTitle", "Replace the texts for {0}?", info.name), message: message,
                                  details: [L.s("shell.lang.replaceDetail", "The previous file is kept in the Backups folder.")],
                                  confirmTitle: L.s("shell.lang.replace", "Replace")) else { return }
            }
            do {
                try install(data, info: info)
                Confirm.inform(title: L.s("shell.lang.imported", "Language pack added"), message: message)
            } catch {
                Confirm.inform(title: L.s("shell.lang.importFailed", "This language pack cannot be used"), message: error.localizedDescription)
            }
        }
    }

    @MainActor
    static func runExportTemplate() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "MacCheckup-language-template.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try englishTemplate().write(to: url, options: .atomic); NSWorkspace.shared.activateFileViewerSelecting([url]) }
        catch { Confirm.inform(title: L.s("shell.common.saveFailed", "The file could not be saved"), message: error.localizedDescription) }
    }
}
