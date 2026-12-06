import Foundation
import CSensors

/// One flattened IOReport delta channel.
public struct IOReportChannel: Sendable {
    public var group: String
    public var subgroup: String
    public var name: String
    public var unit: String
    public var value: Int64?
    public var states: [(name: String, residency: Int64)]
}

/// Result of one IOReport interval.
public struct IOReportReading: Sendable {
    public var interval: TimeInterval = 0
    public var cpuPower: Double?
    public var gpuPower: Double?
    public var anePower: Double?
    public var dramPower: Double?
    public var clusters: [ClusterFrequency] = []
    public var cores: [CoreFrequency] = []
    public var gpuMHz: Double?
    public var gpuActiveRatio: Double?
}

/// DVFS frequency tables from the `pmgr` node (IODeviceTree:/arm-io/pmgr).
public struct DVFSTables: Sendable {
    public var efficiency: [Double] = []   // MHz, ascending
    public var performance: [Double] = []
    public var gpu: [Double] = []
    public var all: [[Double]] = []

    public static let current = DVFSTables.read()

    static func read() -> DVFSTables {
        var t = DVFSTables()
        guard let props = IORegistry.allProperties(named: "pmgr").first else { return t }
        for (key, value) in props where key.hasPrefix("voltage-states") {
            guard let data = value as? Data else { continue }
            let table = parse(data)
            guard !table.isEmpty else { continue }
            t.all.append(table)
            switch key {
            case "voltage-states1-sram": t.efficiency = table
            case "voltage-states5-sram": t.performance = table
            case "voltage-states9": t.gpu = table
            default: break
            }
        }
        return t
    }

    /// Entries are (frequency, voltage) UInt32 pairs. Frequency is Hz on M1–M3 and kHz on M4+: normalise by magnitude.
    public static func parse(_ data: Data) -> [Double] {
        var out: [Double] = []
        let count = data.count / 8
        data.withUnsafeBytes { raw in
            for i in 0..<count {
                let f = raw.loadUnaligned(fromByteOffset: i * 8, as: UInt32.self)
                guard f > 0 else { continue }
                out.append(normalizeToMHz(Double(f)))
            }
        }
        return out
    }

    public static func normalizeToMHz(_ raw: Double) -> Double {
        if raw >= 10_000_000 { return raw / 1_000_000 }   // Hz
        if raw >= 10_000 { return raw / 1_000 }           // kHz
        return raw                                         // already MHz
    }

    /// Table for a channel with `activeStates` non-idle states. Prefers the kind's own table, else any
    /// table with the same length (lowest max for efficiency, highest for performance).
    public func table(for kind: CoreKind, activeStates: Int) -> [Double] {
        let own = kind == .efficiency ? efficiency : performance
        if own.count == activeStates { return own }
        let candidates = all.filter { $0.count == activeStates }.sorted { ($0.max() ?? 0) < ($1.max() ?? 0) }
        if let pick = kind == .efficiency ? candidates.first : candidates.last { return pick }
        return own
    }
}

/// Unprivileged power / frequency / residency source (private libIOReport).
public final class IOReportSampler {
    private var handle: OpaquePointer?
    private var previous: CFDictionary?
    private var previousTime: TimeInterval = 0
    private let dvfs: DVFSTables

    public var isAvailable: Bool { handle != nil }

    public init?(dvfs: DVFSTables = .current) {
        guard let h = csior_create() else { return nil }
        handle = h
        self.dvfs = dvfs
        previous = csior_sample(h)
        previousTime = ProcessInfo.processInfo.systemUptime
    }

    deinit { if let handle { csior_destroy(handle) } }

    /// Reading since the previous call. nil on the first failure.
    public func read() -> IOReportReading? {
        guard let handle, let current = csior_sample(handle) else { return nil }
        let now = ProcessInfo.processInfo.systemUptime
        defer { previous = current; previousTime = now }
        guard let previous, let raw = csior_delta(previous, current) as? [[String: Any]] else { return nil }
        let dt = max(now - previousTime, 0.001)
        return IOReportSampler.interpret(IOReportSampler.channels(from: raw), interval: dt, dvfs: dvfs)
    }

    public static func channels(from raw: [[String: Any]]) -> [IOReportChannel] {
        raw.map { d in
            let states = (d["states"] as? [[String: Any]] ?? []).map {
                (name: $0["name"] as? String ?? "", residency: ($0["residency"] as? NSNumber)?.int64Value ?? 0)
            }
            return IOReportChannel(group: d["group"] as? String ?? "", subgroup: d["subgroup"] as? String ?? "",
                                   name: d["channel"] as? String ?? "", unit: d["unit"] as? String ?? "",
                                   value: (d["value"] as? NSNumber)?.int64Value, states: states)
        }
    }

    /// Joules per unit for an "Energy Model" unit label.
    public static func joules(perUnit label: String) -> Double? {
        switch label.trimmingCharacters(in: .whitespaces) {
        case "mJ": return 1e-3
        case "uJ", "µJ": return 1e-6
        case "nJ": return 1e-9
        default: return nil
        }
    }

    public static func isIdleState(_ name: String) -> Bool {
        let n = name.uppercased()
        return n == "IDLE" || n == "DOWN" || n == "OFF"
    }

    /// (average MHz while active, active ratio) from state residencies and a frequency table.
    public static func effectiveFrequency(states: [(name: String, residency: Int64)], table: [Double]) -> (mhz: Double, activeRatio: Double) {
        let total = states.reduce(Int64(0)) { $0 + $1.residency }
        guard total > 0 else { return (0, 0) }
        let active = states.filter { !isIdleState($0.name) }
        let activeTotal = active.reduce(Int64(0)) { $0 + $1.residency }
        guard activeTotal > 0, !table.isEmpty else { return (0, Double(activeTotal) / Double(total)) }
        var weighted = 0.0
        for (i, s) in active.enumerated() {
            let f = table[min(i, table.count - 1)]
            weighted += f * Double(s.residency)
        }
        return (weighted / Double(activeTotal), Double(activeTotal) / Double(total))
    }

    /// Core kind from a channel name: "ECPU0" → efficiency; "PCPU3"/"SCPU1"/"MCPU0" → performance.
    public static func coreKind(channel: String) -> CoreKind? {
        guard channel.count >= 4, let first = channel.uppercased().first else { return nil }
        let rest = channel.uppercased().dropFirst()
        guard rest.hasPrefix("CPU") else { return nil }
        return first == "E" ? .efficiency : .performance
    }

    /// Pure interpretation of delta channels (unit-tested with fixtures).
    public static func interpret(_ channels: [IOReportChannel], interval dt: TimeInterval, dvfs: DVFSTables) -> IOReportReading {
        var r = IOReportReading()
        r.interval = dt
        // Energy Model. Names seen on M-series: "CPU Energy" (total), "EACC_CPU"/"PACC0_CPU"/"PACC1_CPU"
        // (cluster totals), "GPU Energy" (nJ) next to a coarser "GPU" (mJ), "ANE", "DRAM".
        // Some macOS versions report 0 for the CPU channels to unprivileged readers: a zero
        // CPU total is treated as "not available" (nil), never as 0 W.
        var cpuTotal: Double?, clusterSum = 0.0, gpuFine: Double?, gpuCoarse: Double?
        for ch in channels where ch.group == "Energy Model" {
            guard let v = ch.value, dt > 0, let scale = joules(perUnit: ch.unit) else { continue }
            let watts = Double(v) * scale / dt
            let name = ch.name
            if name == "CPU Energy" { cpuTotal = watts }
            else if name.hasSuffix("ACC_CPU") || (name.contains("ACC") && name.hasSuffix("_CPU")) { clusterSum += watts }
            else if name == "GPU Energy" { gpuFine = watts }
            else if name == "GPU" { gpuCoarse = watts }
            else if name == "ANE" || name == "ANE Energy" { r.anePower = (r.anePower ?? 0) + watts }
            else if name == "DRAM" || name == "DRAM Energy" { r.dramPower = (r.dramPower ?? 0) + watts }
        }
        if let c = cpuTotal, c > 0 { r.cpuPower = c } else if clusterSum > 0 { r.cpuPower = clusterSum }
        r.gpuPower = gpuFine ?? gpuCoarse

        var byKind: [CoreKind: [CoreFrequency]] = [:]
        for ch in channels where ch.group == "CPU Stats" && ch.subgroup == "CPU Core Performance States" {
            guard let kind = coreKind(channel: ch.name), !ch.states.isEmpty else { continue }
            let activeStates = ch.states.filter { !isIdleState($0.name) }.count
            let table = dvfs.table(for: kind, activeStates: activeStates)
            let (mhz, ratio) = effectiveFrequency(states: ch.states, table: table)
            let core = CoreFrequency(channel: ch.name, kind: kind, mhz: mhz, activeRatio: ratio)
            r.cores.append(core)
            byKind[kind, default: []].append(core)
        }
        r.cores.sort { $0.channel.localizedStandardCompare($1.channel) == .orderedAscending }
        for kind in [CoreKind.efficiency, .performance] {
            guard let cores = byKind[kind], !cores.isEmpty else { continue }
            let weight = cores.reduce(0.0) { $0 + $1.activeRatio }
            let mhz = weight > 0 ? cores.reduce(0.0) { $0 + $1.mhz * $1.activeRatio } / weight : 0
            let table = kind == .efficiency ? dvfs.efficiency : dvfs.performance
            r.clusters.append(ClusterFrequency(kind: kind, mhz: mhz, activeRatio: weight / Double(cores.count),
                                               maxMHz: table.max() ?? cores.map(\.mhz).max() ?? 0,
                                               fastestCoreMHz: cores.map(\.mhz).max() ?? 0))
        }
        if let gpu = channels.first(where: { $0.group == "GPU Stats" && $0.subgroup == "GPU Performance States" && $0.name == "GPUPH" }) {
            let (mhz, ratio) = effectiveFrequency(states: gpu.states, table: dvfs.gpu)
            r.gpuActiveRatio = ratio
            if mhz > 0 { r.gpuMHz = mhz }
        }
        return r
    }

    /// Inventory of every IOReport channel on this Mac (Developer panel; slow).
    public static func allChannelNames() -> [(group: String, subgroup: String, channel: String, unit: String)] {
        guard let raw = csior_copy_all_channel_names() as? [[String: Any]] else { return [] }
        return raw.map { ($0["group"] as? String ?? "", $0["subgroup"] as? String ?? "", $0["channel"] as? String ?? "", $0["unit"] as? String ?? "") }
    }
}

/// HID temperature sensors (private IOHIDEventSystemClient). Unprivileged.
public enum HIDTemperature {
    public static func read() -> [TemperatureReading] {
        guard let raw = cshid_copy_temperatures() as? [[String: Any]] else { return [] }
        var out: [TemperatureReading] = []
        var seen = Set<String>()
        for d in raw {
            guard let name = d["name"] as? String, let v = (d["value"] as? NSNumber)?.doubleValue,
                  SensorNaming.isPlausible(v), !seen.contains(name) else { continue }
            seen.insert(name)
            out.append(TemperatureReading(name: name, celsius: v, group: SensorNaming.group(for: name)))
        }
        return out.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
