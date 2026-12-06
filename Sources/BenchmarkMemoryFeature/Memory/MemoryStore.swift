import Foundation
import AppKit
import CheckupCore

/// RAM page data that must survive navigation: hardware facts, top processes, the 10 s "enough?" measurement,
/// crash evidence.
@MainActor
final class MemoryStore: ObservableObject {
    static let shared = MemoryStore()

    @Published private(set) var facts: LoadState<MemoryFacts> = .loading
    @Published private(set) var groups: [ProcessGroup] = []
    @Published private(set) var unreadableCount = 0
    @Published private(set) var processesLoaded = false
    @Published private(set) var enough: (severity: Severity, key: String)?
    @Published private(set) var measuringEnough = false
    @Published private(set) var enoughProgress = 0.0
    @Published private(set) var crashEvidence: [MemoryChecks.CrashEvidence]?

    private let sampler = ProcessSampler()
    private var timer: Timer?
    private var visible = 0

    func start() {
        visible += 1
        if case .loading = facts { reload() }
        if crashEvidence == nil { scanCrashes() }
        refreshProcesses()
        if timer == nil {
            timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { _ in
                Task { @MainActor in MemoryStore.shared.refreshProcesses() }
            }
        }
    }

    func stop() {
        visible = max(0, visible - 1)
        if visible == 0 { timer?.invalidate(); timer = nil }
    }

    func reload() {
        facts = .loading
        Task {
            let f = await MemoryFacts.load()
            facts = f.totalBytes > 0 ? .loaded(f) : .failed(L.s("bench.mem.factsFailed", "The memory size could not be read."))
        }
        scanCrashes()
        refreshProcesses()
    }

    func refreshProcesses() {
        let sampler = self.sampler
        Task.detached(priority: .utility) {
            let samples = sampler.sample()
            let unreadable = samples.filter { $0.footprintBytes == nil }.count
            let grouped = ProcessSampler.group(samples.filter { $0.footprintBytes != nil })
                .sorted { $0.footprintBytes > $1.footprintBytes }
            await MainActor.run {
                let s = MemoryStore.shared
                s.groups = Array(grouped.prefix(12))
                s.unreadableCount = unreadable
                s.processesLoaded = true
            }
        }
    }

    private func scanCrashes() {
        Task.detached(priority: .utility) {
            let found = MemoryChecks.scanCrashEvidence()
            await MainActor.run { MemoryStore.shared.crashEvidence = found }
        }
    }

    /// 10 s of swap-ins / page-ins / pressure / swap growth from the shared sensor bus.
    func measureEnough() {
        guard !measuringEnough else { return }
        measuringEnough = true
        enoughProgress = 0
        SensorHub.shared.beginBoost()
        Task {
            var samples: [MemoryChecks.EnoughSample] = []
            for i in 0..<10 {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if let m = SensorHub.shared.latest?.memory {
                    samples.append(.init(swapInsPerSecond: m.swapInsPerSecond, pageInsPerSecond: m.pageInsPerSecond, pressure: m.pressure, swapUsedBytes: m.swapUsedBytes))
                }
                enoughProgress = Double(i + 1) / 10
            }
            SensorHub.shared.endBoost()
            enough = MemoryChecks.enough(samples)
            measuringEnough = false
        }
    }

    /// Quits an app of the top-memory list after confirmation (normal quit, never forced: the app can ask to save).
    func quit(_ g: ProcessGroup) {
        guard let bundle = g.bundlePath else { return }
        let apps = NSWorkspace.shared.runningApplications.filter { $0.bundleURL?.path == bundle }
        guard !apps.isEmpty else { return }
        guard Confirm.ask(title: L.s("bench.mem.quit.title", "Quit {0}?", g.name),
                          message: L.s("bench.mem.quit.message", "{0} is asked to quit normally, so it can offer to save your work. Unsaved work may be lost if you do not save it. This cannot be undone from here; you can open the app again.", g.name),
                          confirmTitle: L.s("bench.mem.quit.button", "Quit app")) else { return }
        for a in apps { a.terminate() }
        ActivityLog.shared.add(tool: L.s("bench.mem.quit.log", "Quit app from the Memory page"), note: g.name, kind: .info)
        Task {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            refreshProcesses()
        }
    }
}
