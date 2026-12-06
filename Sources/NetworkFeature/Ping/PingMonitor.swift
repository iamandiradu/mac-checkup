import Foundation
import AppKit
import CheckupCore

struct PingSample: Codable, Equatable, Sendable {
    var time: Date
    var ms: Double?          // nil = lost
    var lost: Bool { ms == nil }
}

struct PingStats: Equatable {
    var last: Double?
    var avg: Double?
    var min: Double?
    var max: Double?
    var jitter: Double?
    var lossPercent: Double
    var uptimePercent: Double
    var sent: Int
    var lost: Int
}

struct Outage: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var start: Date
    var end: Date?
    var lost: Int
    var diagnosis: String?
    var host: String = ""
    var duration: TimeInterval { (end ?? Date()).timeIntervalSince(start) }
    var inProgress: Bool { end == nil }
}

/// Continuous ping with ring buffer (3 h at 1 Hz), outage log with automatic diagnosis, background tracking.
final class PingMonitor: ObservableObject {
    static let shared = PingMonitor()
    static let capacity = 3 * 3600
    static let sustainedRun = 3

    @Published private(set) var samples = RingBuffer<PingSample>(capacity: PingMonitor.capacity)
    @Published private(set) var outages: [Outage] = []
    @Published private(set) var running = false
    @Published private(set) var host = SettingsStore.shared.settings.pingHost
    @Published private(set) var smoothed: Double?
    @Published var sustainedOnly: Bool = SettingsStore.shared.value("network.pingSustainedOnly", default: false) {
        didSet { SettingsStore.shared.setValue("network.pingSustainedOnly", sustainedOnly) }
    }

    private var timer: DispatchSourceTimer?
    private let queue = DispatchQueue(label: "MacCheckup.ping", qos: .utility)
    private var busy = false
    private var consecutiveLost = 0
    private var wakeGraceUntil = Date.distantPast
    private var activity: NSObjectProtocol?
    private var observers: [NSObjectProtocol] = []
    private var diagnosing = false
    private var queueHost = ""

    init() {
        let nc = NSWorkspace.shared.notificationCenter
        observers.append(nc.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.wakeGraceUntil = Date().addingTimeInterval(15)
        })
        observers.append(nc.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            self?.wakeGraceUntil = Date().addingTimeInterval(3600)
        })
    }

    /// Starts (or restarts with a new host; the same host keeps its history).
    func start(host newHost: String) {
        let h = newHost.trimmingCharacters(in: .whitespaces)
        guard !h.isEmpty else { return }
        if h != host { samples.removeAll(); outages.removeAll(); consecutiveLost = 0; smoothed = nil }
        host = h
        queue.async { self.queueHost = h }
        SettingsStore.shared.update { $0.pingHost = h }
        guard timer == nil else { return }
        running = true
        AppRouter.shared.setTestRunning(true, on: .network)
        if activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Ping monitor")
        }
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now(), repeating: 1.0, leeway: .milliseconds(50))
        t.setEventHandler { [weak self] in self?.tick() }
        timer = t
        t.resume()
    }

    func stop() {
        timer?.cancel(); timer = nil
        running = false
        AppRouter.shared.setTestRunning(false, on: .network)
        if let a = activity { ProcessInfo.processInfo.endActivity(a); activity = nil }
        if let i = outages.firstIndex(where: \.inProgress) { outages[i].end = Date() }
        persistOutages()
    }

    private func tick() {
        if busy { return }
        busy = true
        let target = queueHost
        let outcome = ICMPPinger.ping(target, timeout: 0.95)
        busy = false
        let now = Date()
        DispatchQueue.main.async { self.record(outcome.ms, at: now) }
    }

    private func record(_ ms: Double?, at now: Date) {
        if ms == nil && now < wakeGraceUntil { return }   // losses right after waking are expected
        samples.append(PingSample(time: now, ms: ms))
        if let ms { smoothed = smoothed.map { 0.3 * ms + 0.7 * $0 } ?? ms }
        if ms == nil {
            consecutiveLost += 1
            if consecutiveLost == Self.sustainedRun {
                let start = now.addingTimeInterval(-Double(Self.sustainedRun - 1))
                outages.insert(Outage(start: start, end: nil, lost: consecutiveLost, diagnosis: nil, host: host), at: 0)
                if outages.count > 200 { outages.removeLast(outages.count - 200) }
                AppRouter.shared.setBadge(PageBadge(text: nil, severity: .critical), for: .network)
                diagnoseCurrentOutage()
            } else if consecutiveLost > Self.sustainedRun, !outages.isEmpty, outages[0].inProgress {
                outages[0].lost = consecutiveLost
            }
        } else {
            if consecutiveLost >= Self.sustainedRun, !outages.isEmpty, outages[0].inProgress {
                outages[0].end = now
                AppRouter.shared.setBadge(nil, for: .network)
                persistOutages()
            }
            consecutiveLost = 0
        }
    }

    /// Runs the automatic diagnosis once per outage and posts the notification.
    private func diagnoseCurrentOutage() {
        guard !diagnosing else { return }
        diagnosing = true
        let id = outages.first?.id
        let h = host
        Task { @MainActor in
            let steps = await DiagnosisStore.runOnce()
            let summary = Diagnosis.shortSummary(steps)
            if let i = self.outages.firstIndex(where: { $0.id == id }) { self.outages[i].diagnosis = summary }
            self.diagnosing = false
            _ = NotificationHub.shared.post(AppNotification(kind: .pingLost, severity: .warning,
                                                            title: L.s("net.ping.lostTitle", "Connection lost to {0}", h),
                                                            body: summary, page: .network))
            self.persistOutages()
        }
    }

    private func persistOutages() {
        let list = outages
        DispatchQueue.global(qos: .utility).async {
            try? AppPaths.writeJSON(list, to: AppPaths.folder("Network").appendingPathComponent("ping-outages.json"))
        }
    }

    static func loadSavedOutages() -> [Outage] {
        AppPaths.readJSON([Outage].self, from: AppPaths.folder("Network").appendingPathComponent("ping-outages.json")) ?? []
    }

    /// Avg, min, max, jitter (mean abs diff of consecutive replies), loss %, uptime %. Pure.
    static func stats(_ samples: [PingSample], sustainedOnly: Bool = false) -> PingStats {
        let replies = samples.compactMap(\.ms)
        let lost = samples.count - replies.count
        var jitter: Double?
        if replies.count >= 2 {
            var sum = 0.0
            for i in 1..<replies.count { sum += abs(replies[i] - replies[i - 1]) }
            jitter = sum / Double(replies.count - 1)
        }
        let loss = samples.isEmpty ? 0 : Double(lost) / Double(samples.count) * 100
        var downCount = lost
        if sustainedOnly {
            downCount = outages(samples, minLost: sustainedRun).reduce(0) { $0 + $1.lost }
        }
        let uptime = samples.isEmpty ? 100 : Double(samples.count - downCount) / Double(samples.count) * 100
        return PingStats(last: samples.last?.ms, avg: replies.isEmpty ? nil : replies.reduce(0, +) / Double(replies.count),
                         min: replies.min(), max: replies.max(), jitter: jitter, lossPercent: loss, uptimePercent: uptime,
                         sent: samples.count, lost: lost)
    }

    /// Runs of at least `minLost` lost samples in a row. Pure.
    static func outages(_ samples: [PingSample], minLost: Int) -> [Outage] {
        var out: [Outage] = []
        var runStart: Date?
        var runCount = 0
        for (i, s) in samples.enumerated() {
            if s.lost {
                if runCount == 0 { runStart = s.time }
                runCount += 1
            }
            if !s.lost || i == samples.count - 1 {
                if runCount >= minLost, let st = runStart {
                    out.append(Outage(start: st, end: s.lost ? nil : s.time, lost: runCount))
                }
                if !s.lost { runCount = 0; runStart = nil }
            }
        }
        return out
    }

    /// Colour band of a latency (0/30/60/150/250 ms), 0…4. Pure.
    static func band(_ ms: Double) -> Int { ms < 30 ? 0 : ms < 60 ? 1 : ms < 150 ? 2 : ms < 250 ? 3 : 4 }

    static func severity(ms: Double) -> Severity { ms < 30 ? .ok : ms < 100 ? .warning : .critical }
    static func severity(uptime: Double) -> Severity { uptime >= 99.5 ? .ok : uptime >= 95 ? .warning : .critical }
}
