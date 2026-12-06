import Foundation
import CheckupCore

/// abuse.ch Feodo Tracker IP blocklist (CC0): downloaded only when the alert is switched on, then once a day.
/// The cached copy is kept when a download fails. Only the download leaves this Mac.
final class Blocklist: @unchecked Sendable {
    static let shared = Blocklist()
    static let url = URL(string: "https://feodotracker.abuse.ch/downloads/ipblocklist.txt")!
    static var file: URL { AppPaths.folder("Network").appendingPathComponent("feodo-ipblocklist.txt") }

    private let lock = NSLock()
    private var set: Set<String> = []
    private var loadedAt: Date?
    private var busy = false

    var count: Int { lock.lock(); defer { lock.unlock() }; return set.count }
    var lastLoaded: Date? { lock.lock(); defer { lock.unlock() }; return loadedAt }

    /// Pure: IPs of the list (comments and blank lines skipped; "ip,port" / "ip port" tolerated).
    static func parse(_ text: String) -> Set<String> {
        var out = Set<String>()
        for raw in text.split(separator: "\n") {
            let l = raw.trimmingCharacters(in: .whitespaces)
            if l.isEmpty || l.hasPrefix("#") { continue }
            let token = String(l.split(whereSeparator: { $0 == "," || $0 == " " || $0 == "\t" }).first ?? "")
            if NetAddress.isIPAddress(token) { out.insert(token) }
        }
        return out
    }

    /// Pure: remote addresses that are on the list.
    static func matches(_ remotes: [String], in list: Set<String>) -> [String] {
        Array(Set(remotes.filter { list.contains($0) })).sorted()
    }

    func contains(_ ip: String) -> Bool { lock.lock(); defer { lock.unlock() }; return set.contains(ip) }

    /// Loads the saved copy if it is fresh, otherwise downloads (keeping the saved copy on failure).
    func refresh(force: Bool = false) async {
        let started: Bool = lock.withLock { if busy { return false }; busy = true; return true }
        guard started else { return }
        defer { lock.withLock { busy = false } }
        let f = Self.file
        let attrs = try? FileManager.default.attributesOfItem(atPath: f.path)
        let fresh = (attrs?[.modificationDate] as? Date).map { Date().timeIntervalSince($0) < 86_400 } ?? false
        if force || !fresh {
            var req = URLRequest(url: Self.url, timeoutInterval: 20)
            req.setValue("MacCheckup", forHTTPHeaderField: "User-Agent")
            do {
                let (d, resp) = try await URLSession(configuration: .ephemeral).data(for: req)
                if (resp as? HTTPURLResponse)?.statusCode == 200, let t = String(data: d, encoding: .utf8), t.contains(".") {
                    try t.write(to: f, atomically: true, encoding: .utf8)
                }
            } catch {
                AppLog.info("Blocklist download failed (\(error.localizedDescription)) — keeping the saved copy")
            }
        }
        let text = (try? String(contentsOf: f, encoding: .utf8)) ?? ""
        let s = Self.parse(text)
        lock.withLock { set = s; loadedAt = Date() }
        AppLog.info("Blocklist: \(s.count) addresses on the Feodo Tracker list")
    }
}
