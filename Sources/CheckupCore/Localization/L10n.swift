import Foundation
import Combine

/// Runtime localisation with JSON packs (flat `{ "key": "text" }`, plus `"_meta": {"name","code"}`).
/// Each target ships Resources/Languages/{en,ro,de,fr}.json and registers its bundle once.
/// User packs in <data>/Languages/<code>.json are merged on top. Missing keys fall back to English,
/// then to the fallback text given in code, so the UI never shows a raw key.
public final class LanguageStore: ObservableObject {
    public static let shared = LanguageStore()
    public static let builtIn = ["en", "ro", "de", "fr"]

    /// Current language code. Changing it re-renders the UI (the app root observes this store).
    @Published public private(set) var current: String = "en"
    private var tables: [String: [String: String]] = [:]
    private var names: [String: String] = ["en": "English", "ro": "Română", "de": "Deutsch", "fr": "Français"]
    private var bundles: [Bundle] = []
    private let lock = NSLock()

    public var locale: Locale { Locale(identifier: current) }

    private init() {
        register(bundle: .module)
    }

    /// First match of Locale.preferredLanguages among the built-in languages, else "en".
    public static func preferredSystemLanguage() -> String {
        for id in Locale.preferredLanguages {
            let code = String(id.prefix(2)).lowercased()
            if builtIn.contains(code) { return code }
        }
        return "en"
    }

    /// Feature modules call this once from their module descriptor: `LanguageStore.shared.register(bundle: .module)`.
    public func register(bundle: Bundle) {
        lock.lock(); defer { lock.unlock() }
        guard !bundles.contains(where: { $0 === bundle }) else { return }
        bundles.append(bundle)
        for code in LanguageStore.builtIn {
            if let url = bundle.url(forResource: code, withExtension: "json", subdirectory: "Resources/Languages") {
                mergePack(at: url, code: code)
            }
        }
    }

    /// Loads user packs from the data folder. Called at launch and after an import.
    public func loadUserPacks() {
        lock.lock(); defer { lock.unlock() }
        let files = (try? FileManager.default.contentsOfDirectory(at: AppPaths.languages, includingPropertiesForKeys: nil)) ?? []
        for url in files where url.pathExtension == "json" {
            mergePack(at: url, code: url.deletingPathExtension().lastPathComponent.lowercased())
        }
    }

    private func mergePack(at url: URL, code fallbackCode: String) {
        guard let data = try? Data(contentsOf: url),
              let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        var code = fallbackCode
        if let meta = raw["_meta"] as? [String: Any] {
            if let c = meta["code"] as? String, !c.isEmpty { code = c.lowercased() }
            if let n = meta["name"] as? String { names[code] = n }
        }
        var table = tables[code] ?? [:]
        for (k, v) in raw { if let s = v as? String { table[k] = s } }
        tables[code] = table
    }

    /// (code, display name) of every language that has a pack, built-ins first.
    public var available: [(code: String, name: String)] {
        lock.lock(); defer { lock.unlock() }
        let extra = tables.keys.filter { !LanguageStore.builtIn.contains($0) }.sorted()
        return (LanguageStore.builtIn + extra).map { ($0, names[$0] ?? $0) }
    }

    public func setLanguage(_ code: String) {
        guard code != current else { return }
        if Thread.isMainThread { current = code } else { DispatchQueue.main.sync { current = code } }
    }

    public func text(_ key: String, fallback: String) -> String {
        lock.lock(); defer { lock.unlock() }
        return tables[current]?[key] ?? tables["en"]?[key] ?? fallback
    }

    /// All keys of a language (LanguageAudit tests use this).
    public func keys(for code: String) -> Set<String> {
        lock.lock(); defer { lock.unlock() }
        return Set((tables[code] ?? [:]).keys)
    }

    public func rawText(_ key: String, language code: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        return tables[code]?[key]
    }
}

/// Short call-site API: `L.s("storage.title", "Storage")`, `L.s("net.hops", "{0} hops · {1} ms", n, ms)`.
public enum L {
    /// Looks up `key`; `fallback` is the English text (also what en.json must contain). Placeholders: {0}, {1}…
    public static func s(_ key: String, _ fallback: String, _ args: Any...) -> String {
        format(LanguageStore.shared.text(key, fallback: fallback), args)
    }

    /// Text keyed by its own English wording (for long sentences where inventing a key adds nothing).
    public static func t(_ english: String, _ args: Any...) -> String {
        format(LanguageStore.shared.text(english, fallback: english), args)
    }

    public static func format(_ template: String, _ args: [Any]) -> String {
        guard !args.isEmpty else { return template }
        var out = template
        for (i, a) in args.enumerated() { out = out.replacingOccurrences(of: "{\(i)}", with: String(describing: a)) }
        return out
    }

    /// Placeholders ({0}, {1}…) used in a template. LanguageAudit compares these across languages.
    public static func placeholders(in template: String) -> Set<String> {
        var found = Set<String>()
        var i = 0
        while i < 10 { if template.contains("{\(i)}") { found.insert("{\(i)}") }; i += 1 }
        return found
    }
}

/// Reusable audit used by every module's LanguageAudit test.
public enum LanguageAudit {
    public struct Issue: Equatable, CustomStringConvertible {
        public var language: String, key: String, problem: String
        public var description: String { "[\(language)] \(key): \(problem)" }
    }

    /// Checks one bundle's four packs: every English key exists in ro/de/fr, and placeholders match.
    public static func audit(bundle: Bundle) -> [Issue] {
        func load(_ code: String) -> [String: String] {
            guard let url = bundle.url(forResource: code, withExtension: "json", subdirectory: "Resources/Languages"),
                  let data = try? Data(contentsOf: url),
                  let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
            return raw.compactMapValues { $0 as? String }
        }
        let en = load("en")
        var issues: [Issue] = []
        for code in LanguageStore.builtIn where code != "en" {
            let table = load(code)
            for (key, english) in en {
                guard let translated = table[key] else { issues.append(Issue(language: code, key: key, problem: "missing")); continue }
                if L.placeholders(in: english) != L.placeholders(in: translated) {
                    issues.append(Issue(language: code, key: key, problem: "placeholder mismatch"))
                }
            }
            for key in table.keys where en[key] == nil {
                issues.append(Issue(language: code, key: key, problem: "not in en.json"))
            }
        }
        return issues.sorted { $0.description < $1.description }
    }
}
