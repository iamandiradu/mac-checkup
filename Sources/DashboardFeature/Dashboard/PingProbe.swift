import Foundation
import CheckupCore

/// Small latency probe for the Dashboard tile: one `/sbin/ping -c 1 -W 1000 <host>` every few seconds while
/// the page is visible (or always, with "background ping tracking" on). Independent of the Network module.
final class PingProbe: ObservableObject {
    static let interval: TimeInterval = 3
    static let historyLimit = 60

    /// Latency in ms per probe, nil = lost. Oldest first.
    @Published private(set) var history: [Double?] = []
    @Published private(set) var host: String = ""
    @Published private(set) var invalidHost = false

    private var timer: Timer?
    private var inFlight = false

    struct Stats: Equatable {
        var last: Double?
        var average: Double?
        var lossPercent: Double
        var sent: Int
    }

    var stats: Stats { Self.stats(history) }

    func setActive(_ active: Bool) {
        let apply = { [weak self] in
            guard let self else { return }
            if active, self.timer == nil {
                self.probe()
                self.timer = Timer.scheduledTimer(withTimeInterval: Self.interval, repeats: true) { [weak self] _ in self?.probe() }
            } else if !active {
                self.timer?.invalidate(); self.timer = nil
            }
        }
        if Thread.isMainThread { apply() } else { DispatchQueue.main.async(execute: apply) }
    }

    private func probe() {
        let configured = SettingsStore.shared.settings.pingHost.trimmingCharacters(in: .whitespaces)
        if configured != host { host = configured; history = [] }
        guard Self.isValidHost(configured) else { invalidHost = true; return }
        invalidHost = false
        guard !inFlight else { return }
        inFlight = true
        Task.detached(priority: .utility) {
            // /sbin/ping is IPv4 only; IPv6 literals go to ping6 (which has no -W: the runner timeout bounds it).
            let r = Self.isIPv6Literal(configured)
                ? await CommandRunner.run("/sbin/ping6", ["-c", "1", "-n", configured], timeout: 3)
                : await CommandRunner.run("/sbin/ping", ["-c", "1", "-W", "1000", "-n", configured], timeout: 3)
            let ms = PingProbe.parseLatency(r.stdout)
            await MainActor.run {
                self.inFlight = false
                guard self.host == configured else { return }
                self.history = Array((self.history + [ms]).suffix(Self.historyLimit))
            }
        }
    }

    /// "64 bytes from 8.8.8.8: icmp_seq=0 ttl=117 time=12.345 ms" → 12.345.
    static func parseLatency(_ output: String) -> Double? {
        guard let r = output.range(of: #"time[=<]\s*([0-9.]+)\s*ms"#, options: .regularExpression) else { return nil }
        let match = output[r]
        let digits = match.drop { !$0.isNumber }.prefix { $0.isNumber || $0 == "." }
        return Double(digits)
    }

    /// Host names and IP literals only; never something ping could read as an option.
    static func isValidHost(_ s: String) -> Bool {
        guard !s.isEmpty, s.count <= 253, !s.hasPrefix("-") else { return false }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-:")
        return s.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    static func isIPv6Literal(_ s: String) -> Bool { s.contains(":") }

    static func stats(_ history: [Double?]) -> Stats {
        let ok = history.compactMap { $0 }
        let loss = history.isEmpty ? 0 : Double(history.count - ok.count) / Double(history.count) * 100
        return Stats(last: history.last ?? nil, average: ok.isEmpty ? nil : ok.reduce(0, +) / Double(ok.count),
                     lossPercent: loss, sent: history.count)
    }

    /// Tile colour: lost or > 150 ms warning; loss over 20 % critical.
    static func severity(_ s: Stats) -> Severity {
        guard s.sent > 0 else { return .notTested }
        if s.lossPercent > 20 { return .critical }
        if s.last == nil || (s.last ?? 0) > 150 || s.lossPercent > 0 { return .warning }
        return .ok
    }
}
