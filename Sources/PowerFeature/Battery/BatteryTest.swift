import SwiftUI
import Charts
import CheckupCore

struct BatteryTestSample: Codable, Equatable, Sendable {
    var date: Date
    var percent: Double
    var watts: Double?
    var voltage: Double?
}

/// Result of a battery run-down test (pure, unit-tested).
struct BatteryTestResult: Equatable, Sendable {
    var duration: TimeInterval
    var percentUsed: Double
    var percentPerHour: Double
    var projectedRuntime: TimeInterval
    var averageWatts: Double?
    var deliveredWh: Double?
    var expectedWh: Double?

    static func compute(_ samples: [BatteryTestSample], fullChargeWh: Double?) -> BatteryTestResult? {
        guard let first = samples.first, let last = samples.last, last.date > first.date else { return nil }
        let duration = last.date.timeIntervalSince(first.date)
        let used = first.percent - last.percent
        guard duration >= 60, used > 0 else { return nil }
        let rate = used / (duration / 3600)
        let watts = samples.compactMap { $0.watts.map(abs) }.filter { $0 > 0 }
        let avg = watts.isEmpty ? nil : watts.reduce(0, +) / Double(watts.count)
        return BatteryTestResult(duration: duration, percentUsed: used, percentPerHour: rate, projectedRuntime: 100 / rate * 3600,
                                 averageWatts: avg, deliveredWh: avg.map { $0 * duration / 3600 },
                                 expectedWh: fullChargeWh.map { $0 * used / 100 })
    }
}

/// Battery run-down test: on battery, screen kept on with a light steady load; charge, power and voltage logged every minute.
@MainActor
final class BatteryTestModel: ObservableObject {
    static let shared = BatteryTestModel()
    static let logURL = AppPaths.file("battery-test-log.json")
    static let interval: TimeInterval = 60
    static let stopAtPercent = 10.0

    enum Phase: Equatable { case idle, running, finished(String) }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var samples: [BatteryTestSample] = AppPaths.readJSON([BatteryTestSample].self, from: BatteryTestModel.logURL) ?? []
    private var awake: KeepAwake?
    private var task: Task<Void, Never>?
    private var loadTask: Task<Void, Never>?

    var canResume: Bool { phase == .idle && !samples.isEmpty }

    func start(resume: Bool = false) {
        guard let b = BatteryParser.read() else { return }
        guard !b.externalConnected else {
            Confirm.inform(title: L.s("power.test.unplugTitle", "Unplug the power adapter first"),
                           message: L.s("power.test.unplugText", "The test measures how fast the battery runs down, so the Mac has to run on battery."))
            return
        }
        var resume = resume
        if resume, let last = samples.last, b.percent > last.percent + 1 {
            // Charged since the log was written: the old samples no longer describe one run-down.
            Confirm.inform(title: L.s("power.test.resumeChargedTitle", "The test cannot be resumed"),
                           message: L.s("power.test.resumeChargedText", "The battery was charged since the test stopped ({0} then, {1} now). A new test starts instead.",
                                        Format.percent(last.percent), Format.percent(b.percent)))
            resume = false
        }
        if !resume {
            guard Confirm.ask(title: L.s("power.test.askTitle", "Start the battery run-down test?"),
                              message: L.s("power.test.askText", "The Mac stays awake with the screen on and a light steady load. Charge, power and voltage are recorded every minute. It can take several hours; stop it at any time. It stops by itself at 10 % or when you plug in the charger."),
                              confirmTitle: L.s("power.test.start", "Start test")) else { return }
            samples = []
        }
        phase = .running
        awake = KeepAwake(reason: "Mac Checkup: battery test")
        awake?.begin(display: true)
        AppRouter.shared.setTestRunning(true, on: .power)
        loadTask = Task.detached(priority: .background) {
            // Light steady load: ~5 % of one core.
            var x = 0.0
            while !Task.isCancelled {
                let end = Date().addingTimeInterval(0.05)
                while Date() < end { x = sin(x + 1) }
                try? await Task.sleep(nanoseconds: 950_000_000)
            }
            _ = x
        }
        task = Task { [weak self] in
            while !Task.isCancelled {
                self?.record()
                try? await Task.sleep(nanoseconds: UInt64(Self.interval * 1_000_000_000))
            }
        }
    }

    private func record() {
        guard let b = BatteryParser.read() else { return }
        if b.externalConnected { finish(reason: L.s("power.test.stopCharger", "Stopped: the charger was connected.")); return }
        samples.append(BatteryTestSample(date: Date(), percent: b.percent, watts: b.watts, voltage: b.voltage))
        try? AppPaths.writeJSON(samples, to: Self.logURL)
        if b.percent <= Self.stopAtPercent { finish(reason: L.s("power.test.stopLow", "Finished: the battery reached 10 %.")) }
    }

    func stop() { finish(reason: L.s("power.test.stopUser", "Stopped by you.")) }

    func discard() {
        samples = []; phase = .idle
        try? FileManager.default.removeItem(at: Self.logURL)
    }

    private func finish(reason: String) {
        task?.cancel(); task = nil
        loadTask?.cancel(); loadTask = nil
        awake?.end(); awake = nil
        AppRouter.shared.setTestRunning(false, on: .power)
        phase = .finished(reason)
        if let r = BatteryTestResult.compute(samples, fullChargeWh: BatteryParser.read()?.fullChargeWh) {
            let passed = r.expectedWh.map { exp in (r.deliveredWh ?? exp) >= exp * 0.7 } ?? true
            TestResultStore.shared.save(TestRecord(kind: "battery-test", durationSeconds: r.duration, passed: passed,
                                                   note: L.s("power.test.note", "{0} %/h, about {1} from full", Format.number(r.percentPerHour, decimals: 1), Format.duration(r.projectedRuntime))))
            NotificationHub.shared.post(AppNotification(kind: .testFinished, severity: passed ? .ok : .warning,
                                                        title: L.s("power.test.doneTitle", "Battery test finished"),
                                                        body: L.s("power.test.doneBody", "Projected runtime from a full charge: {0}.", Format.duration(r.projectedRuntime)), page: .power))
        }
    }

    /// Ends the test at quit (the log stays so it can be resumed).
    func suspendForQuit() {
        task?.cancel(); loadTask?.cancel(); awake?.end()
        AppRouter.shared.setTestRunning(false, on: .power)
    }
}

struct BatteryTestCard: View {
    @ObservedObject private var model = BatteryTestModel.shared
    @ObservedObject private var store = PowerStore.shared

    var body: some View {
        SectionCard(L.s("power.test.title", "Battery run-down test"), subtitle: L.s("power.test.subtitle", "Measures the real runtime of this battery"), accessory: {
            HStack {
                switch model.phase {
                case .running:
                    Button(L.s("power.test.stop", "Stop")) { model.stop() }
                default:
                    if model.canResume { Button(L.s("power.test.resume", "Resume")) { model.start(resume: true) } }
                    Button(L.s("power.test.start", "Start test")) { model.start() }
                }
            }
        }) {
            if model.samples.isEmpty {
                Text(L.s("power.test.intro", "Unplug the charger, then start. The test keeps the screen on with a light load and records the charge every minute."))
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Chart(Array(model.samples.enumerated()), id: \.offset) { _, s in
                    LineMark(x: .value("t", s.date), y: .value("%", s.percent))
                }
                .chartYScale(domain: 0...100)
                .frame(height: 120)
                if case .finished(let why) = model.phase { Text(why).foregroundStyle(.secondary) }
                if let r = BatteryTestResult.compute(model.samples, fullChargeWh: store.battery?.fullChargeWh) {
                    HStack(spacing: 24) {
                        FactRow(L.s("power.test.duration", "Duration"), Format.duration(r.duration))
                        FactRow(L.s("power.test.rate", "Charge used per hour"), Format.number(r.percentPerHour, decimals: 1) + " %")
                        FactRow(L.s("power.test.projected", "Runtime from full"), Format.duration(r.projectedRuntime))
                    }
                    HStack(spacing: 24) {
                        FactRow(L.s("power.test.avgW", "Average power"), r.averageWatts.map(Format.watts))
                        FactRow(L.s("power.test.delivered", "Energy delivered"), r.deliveredWh.map { Format.number($0, decimals: 1) + " Wh" })
                        FactRow(L.s("power.test.expected", "Expected from reported capacity"), r.expectedWh.map { Format.number($0, decimals: 1) + " Wh" })
                    }
                } else if model.phase == .running {
                    Text(L.s("power.test.collecting", "Collecting: the first result appears after a few minutes.")).foregroundStyle(.secondary)
                }
                if model.phase != .running {
                    Button(L.s("power.test.discard", "Clear the test log")) { model.discard() }.buttonStyle(.accentLink)
                }
            }
        }
    }
}
