import SwiftUI
import AppKit
import CheckupCore

/// One app's energy use between two samples.
struct AppEnergy: Identifiable, Equatable, Sendable {
    var name: String
    var bundlePath: String?
    var pids: [Int32]
    var watts: Double
    var id: String { bundlePath ?? name }
}

/// "Apps using the battery": per-process billed-energy deltas grouped by app (pure ranking, unit-tested).
enum EnergyImpact {
    /// - Parameters:
    ///   - previous: energy (nJ) per pid from the earlier sample.
    ///   - current: the newer sample.
    ///   - interval: seconds between the two samples.
    static func rank(previous: [Int32: UInt64], current: [ProcessSample], interval: TimeInterval) -> [AppEnergy] {
        rank(previous: previous, current: current.map { EnergySample(pid: $0.pid, name: $0.name, path: $0.path, energyNJ: $0.energyNJ) }, interval: interval)
    }

    /// The fields of a process sample that ranking needs (constructible in tests).
    struct EnergySample: Sendable {
        var pid: Int32
        var name: String
        var path: String
        var energyNJ: UInt64?
    }

    static func rank(previous: [Int32: UInt64], current: [EnergySample], interval: TimeInterval) -> [AppEnergy] {
        guard interval > 0 else { return [] }
        var groups: [String: AppEnergy] = [:]
        for p in current {
            guard let now = p.energyNJ, let before = previous[p.pid], now >= before else { continue }
            let joules = Double(now - before) / 1e9
            let bundle = ProcessSampler.appBundlePath(for: p.path)
            let name = bundle.map { URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent } ?? p.name
            let key = bundle ?? name
            var g = groups[key] ?? AppEnergy(name: name, bundlePath: bundle, pids: [], watts: 0)
            g.pids.append(p.pid)
            g.watts += joules / interval
            groups[key] = g
        }
        return groups.values.filter { $0.watts > 0.005 }.sorted { $0.watts > $1.watts }
    }

    static func energyMap(_ samples: [ProcessSample]) -> [Int32: UInt64] {
        var m: [Int32: UInt64] = [:]
        for s in samples { if let e = s.energyNJ { m[s.pid] = e } }
        return m
    }
}

/// Keeps its own ProcessSampler so deltas are consistent; sampled every 10 s while the battery page is visible.
@MainActor
final class EnergyImpactModel: ObservableObject {
    static let shared = EnergyImpactModel()
    @Published private(set) var apps: [AppEnergy] = []
    @Published private(set) var hasTwoSamples = false
    private let sampler = ProcessSampler()
    private var previous: [Int32: UInt64] = [:]
    private var previousDate: Date?
    private var task: Task<Void, Never>?
    private var users = 0

    func begin() {
        users += 1
        guard task == nil else { return }
        task = Task { [weak self] in
            while !Task.isCancelled {
                await self?.tick()
                try? await Task.sleep(nanoseconds: 10_000_000_000)
            }
        }
    }

    func end() {
        users = max(0, users - 1)
        if users == 0 { task?.cancel(); task = nil }
    }

    private func tick() async {
        let sampler = self.sampler
        let samples = await Task.detached(priority: .utility) { sampler.sample() }.value
        let now = Date()
        if let pd = previousDate {
            apps = EnergyImpact.rank(previous: previous, current: samples, interval: now.timeIntervalSince(pd))
            hasTwoSamples = true
        }
        previous = EnergyImpact.energyMap(samples)
        previousDate = now
    }
}

struct EnergyImpactCard: View {
    @ObservedObject private var model = EnergyImpactModel.shared
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        SectionCard(L.s("power.apps.title", "Apps using the battery"), subtitle: L.s("power.apps.subtitle", "By energy use, now")) {
            if !model.hasTwoSamples {
                StateView(.loading(L.s("power.apps.needTwo", "Measuring: needs two readings about 10 seconds apart…")))
            } else if model.apps.isEmpty {
                Text(L.s("power.apps.none", "No app is using noticeable energy right now.")).foregroundStyle(.secondary)
            } else {
                let maxW = max(model.apps.first?.watts ?? 1, 0.1)
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(model.apps.prefix(8)) { app in
                        HStack(spacing: 8) {
                            AppIcon(bundlePath: app.bundlePath).frame(width: 18, height: 18)
                            Text(app.name).lineLimit(1).frame(width: 170, alignment: .leading)
                            BlockBar(fraction: app.watts / maxW, blocks: 12, color: Palette.current(scheme).chartBlue)
                            Text(Format.watts(app.watts)).monospacedDigit().foregroundStyle(.secondary).frame(width: 64, alignment: .trailing)
                        }
                        .help(app.pids.map(String.init).joined(separator: ", "))
                    }
                    Text(L.s("power.apps.note", "Only your own apps can be measured; macOS background services are not included."))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .onAppear { model.begin() }
        .onDisappear { model.end() }
    }
}

struct AppIcon: View {
    let bundlePath: String?
    var body: some View {
        if let p = bundlePath {
            Image(nsImage: NSWorkspace.shared.icon(forFile: p)).resizable()
        } else {
            Image(systemName: "gearshape").foregroundStyle(.secondary)
        }
    }
}
