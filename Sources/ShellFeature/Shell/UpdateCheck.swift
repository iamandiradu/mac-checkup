import Foundation
import CheckupCore

struct ReleaseInfo: Codable, Equatable {
    var tag: String
    var name: String
    var url: String
    var notes: String
    var published: Date?
}

enum UpdateResult: Equatable {
    case notConfigured
    case upToDate(String)
    case available(ReleaseInfo)
    case failed(String)
}

/// "Check for updates": one request to the GitHub releases API, only when the user asks (or once a day when
/// "Check automatically" is on). Nothing is downloaded or installed; the only action is opening the release page.
enum UpdateCheck {
    static var repository: String { AppVersion.updateRepository }

    /// Parses GitHub `releases/latest` JSON. Pure.
    static func parseLatest(_ json: Data) -> ReleaseInfo? {
        guard let obj = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
              let tag = obj["tag_name"] as? String, !tag.isEmpty else { return nil }
        if obj["draft"] as? Bool == true { return nil }
        let name = (obj["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? tag
        let url = obj["html_url"] as? String ?? ""
        let notes = obj["body"] as? String ?? ""
        var published: Date?
        if let p = obj["published_at"] as? String {
            let f = ISO8601DateFormatter()
            published = f.date(from: p)
        }
        return ReleaseInfo(tag: tag, name: name, url: url, notes: notes, published: published)
    }

    /// True when the release is newer than the running version (pre-release suffix ignored, "v" prefix allowed).
    static func isNewer(_ release: ReleaseInfo, than current: String) -> Bool {
        AppVersion.compare(release.tag, current) > 0
    }

    static func isConfigured(_ repo: String) -> Bool {
        let parts = repo.split(separator: "/")
        return parts.count == 2 && parts.allSatisfy { !$0.isEmpty && $0.allSatisfy { c in c.isLetter || c.isNumber || "-_.".contains(c) } }
    }

    static func latestURL(_ repo: String) -> URL? { URL(string: "https://api.github.com/repos/\(repo)/releases/latest") }

    /// Never throws. Sends no identifiers: generic User-Agent, no cookies.
    static func check() async -> UpdateResult {
        let repo = repository
        guard isConfigured(repo), let url = latestURL(repo) else { return .notConfigured }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        req.setValue("MacCheckup-UpdateCheck", forHTTPHeaderField: "User-Agent")
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.httpShouldHandleCookies = false
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 10
        let session = URLSession(configuration: config)
        do {
            let (data, response) = try await session.data(for: req)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard code == 200 else {
                return .failed(code == 404 ? L.s("shell.update.noReleases", "No published release was found.") : "HTTP \(code)")
            }
            guard let release = parseLatest(data) else { return .failed(L.s("shell.update.badAnswer", "The answer from GitHub could not be read.")) }
            ShellPrefs.lastUpdateCheck.set(Date())
            return isNewer(release, than: AppVersion.version) ? .available(release) : .upToDate(AppVersion.version)
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    /// Automatic check: at most once a day and only when switched on. Pure decision.
    static func isDue(autoOn: Bool, last: Date?, now: Date) -> Bool {
        guard autoOn else { return false }
        guard let last else { return true }
        return now.timeIntervalSince(last) >= 24 * 3600
    }
}
