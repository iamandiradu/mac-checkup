import Foundation
import AppKit
import CheckupCore

/// One available update for an installed app.
struct AppUpdate: Identifiable, Equatable, Sendable {
    enum Source: String, Sendable { case homebrew, sparkle }
    var appPath: String
    var source: Source
    var installed: String?
    var available: String
    /// Homebrew cask token (for `brew upgrade --cask <token>`).
    var token: String?
    /// Sparkle: download / release-notes page.
    var link: String?
    var id: String { appPath + "|" + source.rawValue }
}

struct BrewOutdatedCask: Equatable, Sendable {
    var token: String
    var installed: String?
    var current: String
}

enum BrewParser {
    /// Pure: `brew outdated --cask --greedy --json=v2`.
    static func outdated(_ json: Data) -> [BrewOutdatedCask] {
        guard let o = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
              let casks = o["casks"] as? [[String: Any]] else { return [] }
        return casks.compactMap { c in
            guard let name = c["name"] as? String, let current = c["current_version"] as? String else { return nil }
            let installed: String?
            if let a = c["installed_versions"] as? [String] { installed = a.last }
            else { installed = c["installed_versions"] as? String }
            return BrewOutdatedCask(token: name, installed: installed, current: current)
        }
    }

    /// Pure: `brew info --cask --json=v2 --installed` → token → app bundle names ("Firefox.app").
    static func caskApps(_ json: Data) -> [String: [String]] {
        guard let o = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
              let casks = o["casks"] as? [[String: Any]] else { return [:] }
        var out: [String: [String]] = [:]
        for c in casks {
            guard let token = c["token"] as? String else { continue }
            var apps: [String] = []
            for art in c["artifacts"] as? [Any] ?? [] {
                guard let d = art as? [String: Any], let list = d["app"] as? [Any] else { continue }
                for a in list {
                    if let s = a as? String { apps.append((s as NSString).lastPathComponent) }
                    else if let d2 = a as? [String: Any], let target = d2["target"] as? String { apps.append((target as NSString).lastPathComponent) }
                }
            }
            out[token] = apps
        }
        return out
    }

    /// Pure: matches outdated casks to installed apps by their app artifact name, else by normalised name.
    static func match(_ outdated: [BrewOutdatedCask], caskApps: [String: [String]], apps: [InstalledApp]) -> [AppUpdate] {
        var byFile: [String: InstalledApp] = [:]
        var byNorm: [String: InstalledApp] = [:]
        for a in apps where !a.isSystem {
            byFile[(a.path as NSString).lastPathComponent.lowercased()] = a
            byNorm[normalize(a.name)] = a
        }
        return outdated.compactMap { c in
            let app = caskApps[c.token]?.lazy.compactMap { byFile[$0.lowercased()] }.first ?? byNorm[normalize(c.token)]
            guard let app else { return nil }
            return AppUpdate(appPath: app.path, source: .homebrew, installed: c.installed ?? app.version, available: c.current, token: c.token)
        }
    }

    static func normalize(_ s: String) -> String {
        s.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    static var brewPath: String? {
        ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"].first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    static let environment: [String: String] = {
        var e = ProcessInfo.processInfo.environment
        e["HOMEBREW_NO_AUTO_UPDATE"] = "1"
        e["HOMEBREW_NO_ANALYTICS"] = "1"
        e["HOMEBREW_NO_INSTALL_CLEANUP"] = "1"
        return e
    }()
}

/// Minimal Sparkle appcast reader: newest item's version.
final class AppcastParser: NSObject, XMLParserDelegate {
    struct Item: Equatable { var version: String?; var shortVersion: String?; var link: String? }
    private(set) var items: [Item] = []
    private var current: Item?
    private var text = ""
    private var element = ""

    /// Pure: items of an appcast feed, in document order.
    static func parse(_ data: Data) -> [Item] {
        let p = AppcastParser()
        let x = XMLParser(data: data)
        x.shouldProcessNamespaces = false
        x.delegate = p
        x.parse()
        return p.items
    }

    /// Pure: highest version in a feed (shortVersionString preferred for display).
    static func latest(_ items: [Item]) -> Item? {
        items.max { a, b in
            AppVersion.compare(a.shortVersion ?? a.version ?? "0", b.shortVersion ?? b.version ?? "0") < 0
        }
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
        element = name
        text = ""
        if name == "item" { current = Item() }
        if name == "enclosure", current != nil {
            if let v = attributes["sparkle:version"] { current?.version = v }
            if let s = attributes["sparkle:shortVersionString"] { current?.shortVersion = s }
            if current?.link == nil, let u = attributes["url"] { current?.link = u }
        }
    }
    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }
    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch name {
        case "sparkle:version": if !t.isEmpty { current?.version = t }
        case "sparkle:shortVersionString": if !t.isEmpty { current?.shortVersion = t }
        case "link": if !t.isEmpty, current != nil { current?.link = t }
        case "item": if let c = current { items.append(c) }; current = nil
        default: break
        }
        text = ""
    }
}

enum UpdateChecker {
    /// Runs Homebrew (when present) and Sparkle feeds. Network: only when the user asked for it.
    static func check(apps: [InstalledApp]) async -> [AppUpdate] {
        var out: [AppUpdate] = []
        if let brew = BrewParser.brewPath {
            async let outdated = CommandRunner.run(brew, ["outdated", "--cask", "--greedy", "--json=v2"], timeout: 120, environment: BrewParser.environment)
            async let info = CommandRunner.run(brew, ["info", "--cask", "--json=v2", "--installed"], timeout: 120, environment: BrewParser.environment)
            let (o, i) = await (outdated, info)
            out += BrewParser.match(BrewParser.outdated(Data(o.stdout.utf8)), caskApps: BrewParser.caskApps(Data(i.stdout.utf8)), apps: apps)
        }
        let covered = Set(out.map(\.appPath))
        let sparkleApps = apps.filter { $0.sparkleFeedURL != nil && !covered.contains($0.path) && !$0.isSystem }
        await withTaskGroup(of: AppUpdate?.self) { group in
            for app in sparkleApps.prefix(60) {
                group.addTask { await sparkle(app) }
            }
            for await u in group { if let u { out.append(u) } }
        }
        return out
    }

    static func sparkle(_ app: InstalledApp) async -> AppUpdate? {
        guard let s = app.sparkleFeedURL, let url = URL(string: s), url.scheme == "https" else { return nil }
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.setValue("Mac Checkup", forHTTPHeaderField: "User-Agent")
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let latest = AppcastParser.latest(AppcastParser.parse(data)) else { return nil }
        return compare(app: app, latest: latest)
    }

    /// Pure: an update exists when the feed's version is newer than the bundle's.
    static func compare(app: InstalledApp, latest: AppcastParser.Item) -> AppUpdate? {
        let installedBuild = app.build ?? app.version ?? "0"
        let newer: Bool
        if let v = latest.version, AppVersion.compare(v, installedBuild) > 0 { newer = true }
        else if let sv = latest.shortVersion, let iv = app.version, AppVersion.compare(sv, iv) > 0 { newer = true }
        else { newer = false }
        guard newer else { return nil }
        return AppUpdate(appPath: app.path, source: .sparkle, installed: app.version,
                         available: latest.shortVersion ?? latest.version ?? "", link: latest.link)
    }

    static func upgradeCommand(token: String) -> [String] { ["upgrade", "--cask", token] }

    static func upgrade(token: String) async -> CommandResult {
        guard let brew = BrewParser.brewPath else { return CommandResult(exitCode: 127, launchFailed: true) }
        return await CommandRunner.run(brew, upgradeCommand(token: token), timeout: 1800, environment: BrewParser.environment)
    }
}
