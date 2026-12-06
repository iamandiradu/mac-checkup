import Foundation
import CheckupCore

/// One alert decided by the rules.
struct AlertEvent: Equatable {
    enum Kind: Equatable { case newApp, volume(mb: Double, limit: Int), blocklist(ip: String) }
    var kind: Kind
    var appName: String
    var identity: String
}

/// Input of the rules for one app (pure).
struct AlertAppInput: Equatable {
    var identity: String          // bundle or executable path
    var name: String
    var publicRemotes: [String]
    var bytesLastMinute: Double
}

/// Pure alert rules with their state (learning window, known apps, cooldowns). Unit-tested.
struct AlertRules {
    var known: Set<String> = []
    var learnUntil: Date = .distantPast
    var cooldowns: [String: Date] = [:]
    var knownDirty = false

    mutating func cool(_ key: String, _ span: TimeInterval, now: Date) -> Bool {
        if let t = cooldowns[key], now.timeIntervalSince(t) < span { return false }
        cooldowns[key] = now
        if cooldowns.count > 2000 { cooldowns.removeAll() }
        return true
    }

    mutating func evaluate(_ apps: [AlertAppInput], now: Date, newApp: Bool, mbPerMin: Int, blocklist: Set<String>) -> [AlertEvent] {
        var out: [AlertEvent] = []
        for a in apps {
            if newApp, !a.identity.isEmpty, !a.publicRemotes.isEmpty {
                let key = a.identity.lowercased()
                if !known.contains(key) {
                    known.insert(key); knownDirty = true
                    if now >= learnUntil { out.append(AlertEvent(kind: .newApp, appName: a.name, identity: a.identity)) }
                }
            }
            if mbPerMin > 0 {
                let mb = a.bytesLastMinute / 1_048_576
                if mb > Double(mbPerMin) && cool("mb|\(a.identity)", 600, now: now) {
                    out.append(AlertEvent(kind: .volume(mb: mb, limit: mbPerMin), appName: a.name, identity: a.identity))
                }
            }
            if !blocklist.isEmpty {
                for ip in Blocklist.matches(a.publicRemotes, in: blocklist) where cool("bl|\(a.identity)|\(ip)", 3600, now: now) {
                    out.append(AlertEvent(kind: .blocklist(ip: ip), appName: a.name, identity: a.identity))
                }
            }
        }
        return out
    }
}

/// Network alerts (all off by default): new app online, MB per minute, Feodo Tracker blocklist.
/// Evaluated every 5 s on the sampler queue while any alert is on.
final class NetworkAlerts: ObservableObject {
    static let shared = NetworkAlerts()
    @Published private(set) var changeCount = 0
    private var rules = AlertRules()
    private var lastEval = Date.distantPast
    private var lastBlocklistCheck = Date.distantPast
    private let lock = NSLock()
    private var acquired = false
    static var knownFile: URL { AppPaths.folder("Network").appendingPathComponent("known-apps.txt") }

    /// Applies the settings: keeps the sampler alive while any alert is on.
    func apply() {
        if NetSettings.anyAlertOn {
            loadKnownIfNeeded()
            if NetSettings.alertBlocklist { Task { await Blocklist.shared.refresh() } }
            AppUsageStore.shared.onSample = { [weak self] rows in self?.evaluate(rows) }
            if !acquired { AppUsageStore.shared.acquire("alerts"); acquired = true }
        } else {
            AppUsageStore.shared.onSample = nil
            if acquired { AppUsageStore.shared.release("alerts"); acquired = false }
            saveKnown()
        }
        DispatchQueue.main.async { self.changeCount += 1 }
    }

    func setNewApp(_ on: Bool) { NetSettings.set("alertNewApp", on); apply() }
    func setMbPerMin(_ v: Int) { NetSettings.set("alertMbPerMin", v); apply() }
    func setBlocklist(_ on: Bool) { NetSettings.set("alertBlocklist", on); apply() }

    func forgetKnown() {
        lock.lock()
        rules.known = []; rules.knownDirty = false
        rules.learnUntil = Date().addingTimeInterval(120)
        lock.unlock()
        try? FileManager.default.removeItem(at: Self.knownFile)
    }

    private var knownLoaded = false
    private func loadKnownIfNeeded() {
        lock.lock(); defer { lock.unlock() }
        guard !knownLoaded else { return }
        knownLoaded = true
        if let t = try? String(contentsOf: Self.knownFile, encoding: .utf8) {
            rules.known = Set(t.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty })
        } else {
            rules.learnUntil = Date().addingTimeInterval(120)   // first time: learn for 2 minutes without alerts
        }
    }

    private func saveKnown() {
        lock.lock()
        guard rules.knownDirty else { lock.unlock(); return }
        let text = rules.known.sorted().joined(separator: "\n")
        rules.knownDirty = false
        lock.unlock()
        try? text.write(to: Self.knownFile, atomically: true, encoding: .utf8)
    }

    /// Sampler queue.
    private func evaluate(_ rows: [AppNetRow]) {
        let now = Date()
        guard now.timeIntervalSince(lastEval) >= 5 else { return }
        lastEval = now
        let interval = AppUsageStore.shared.interval
        let perMinute = Int(60 / interval)
        let inputs: [AlertAppInput] = AppUsageStore.group(rows.filter { !$0.ended }).map { r in
            var bytes = 0.0
            for pid in r.pids {
                let h = AppUsageStore.shared.history[pid]?.suffix(perMinute) ?? []
                bytes += h.reduce(0) { $0 + ($1.0 + $1.1) * interval }
            }
            return AlertAppInput(identity: r.identity, name: r.name, publicRemotes: r.remotes.map(\.remoteHost).filter(NetAddress.isPublic), bytesLastMinute: bytes)
        }
        var bl = Set<String>()
        if NetSettings.alertBlocklist {
            if Blocklist.shared.count == 0 || now.timeIntervalSince(lastBlocklistCheck) > 3600 {
                lastBlocklistCheck = now
                Task { await Blocklist.shared.refresh() }
            }
            bl = Set(inputs.flatMap(\.publicRemotes).filter { Blocklist.shared.contains($0) })
        }
        lock.lock()
        let events = rules.evaluate(inputs, now: now, newApp: NetSettings.alertNewApp, mbPerMin: NetSettings.alertMbPerMin, blocklist: bl)
        let dirty = rules.knownDirty
        lock.unlock()
        if dirty && Int(now.timeIntervalSince1970) % 30 < 5 { saveKnown() }
        guard !events.isEmpty else { return }
        DispatchQueue.main.async {
            for e in events { Self.post(e) }
        }
    }

    static func message(_ e: AlertEvent) -> (title: String, body: String, severity: Severity) {
        switch e.kind {
        case .newApp:
            return (L.s("net.alerts.newAppTitle", "New app online"),
                    L.s("net.alerts.newAppBody", "{0} used the internet for the first time on this Mac ({1}).", e.appName, e.identity), .info)
        case .volume(let mb, let limit):
            return (L.s("net.alerts.volumeTitle", "Heavy network use"),
                    L.s("net.alerts.volumeBody", "{0} moved {1} MB in the last minute (limit {2} MB).", e.appName, Int(mb.rounded()), limit), .warning)
        case .blocklist(let ip):
            return (L.s("net.alerts.blocklistTitle", "Contact with a known malware server"),
                    L.s("net.alerts.blocklistBody", "{0} connected to {1}, an address on the Feodo Tracker list of malware control servers. Check this program with XProtect or your security tool.", e.appName, ip), .critical)
        }
    }

    @MainActor static func post(_ e: AlertEvent) {
        let m = message(e)
        _ = NotificationHub.shared.post(AppNotification(kind: .networkAlert, severity: m.severity, title: m.title, body: m.body, page: .network),
                                        dedupeKey: "\(e.identity)|\(m.title)")
    }
}
