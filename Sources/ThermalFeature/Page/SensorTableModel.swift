import Foundation
import CheckupCore

/// Groups of the all-sensors table, in display order.
enum SensorGroup: String, CaseIterable, Codable, Sendable {
    case cpuPerformance, cpuEfficiency, cpuOther, cpuFrequency, cpuPower
    case gpu, neuralEngine, memory, storage, battery, ambient, fans, systemPower, electrical, processes, other

    /// Left column = processor, right column = graphics and the rest of the system.
    var isLeftColumn: Bool { [.cpuPerformance, .cpuEfficiency, .cpuOther, .cpuFrequency, .cpuPower].contains(self) }

    /// Groups collapsed until the user opens them.
    var collapsedByDefault: Bool { self == .other || self == .electrical }

    var title: String {
        switch self {
        case .cpuPerformance: L.s("thermal.group.pcores", "Performance cores")
        case .cpuEfficiency: L.s("thermal.group.ecores", "Efficiency cores")
        case .cpuOther: L.s("thermal.group.cpu", "Processor die")
        case .cpuFrequency: L.s("thermal.group.cpufreq", "CPU frequency")
        case .cpuPower: L.s("thermal.group.cpupower", "CPU power")
        case .gpu: L.s("thermal.group.gpu", "Graphics (GPU)")
        case .neuralEngine: L.s("thermal.group.ane", "Neural Engine")
        case .memory: L.s("thermal.group.memory", "Memory")
        case .storage: L.s("thermal.group.storage", "Storage")
        case .battery: L.s("thermal.group.battery", "Battery")
        case .ambient: L.s("thermal.group.ambient", "Enclosure and ambient")
        case .fans: L.s("thermal.group.fans", "Fans")
        case .systemPower: L.s("thermal.group.syspower", "System power")
        case .electrical: L.s("thermal.group.electrical", "Electrical")
        case .processes: L.s("thermal.group.processes", "Processes")
        case .other: L.s("thermal.group.other", "Other sensors (SMC)")
        }
    }
}

enum SensorUnit: String, Codable, Sendable {
    case celsius, mhz, watts, percent, rpm, bytes, volts, amps, count

    func format(_ v: Double) -> String {
        switch self {
        case .celsius: Format.temperature(v)
        case .mhz: Format.frequency(mhz: v)
        case .watts: Format.watts(v)
        case .percent: Format.percent(v)
        case .rpm: L.s("thermal.unit.rpm", "{0} RPM", Format.number(v, decimals: 0))
        case .bytes: Format.bytes(v)
        case .volts: Format.number(v, decimals: 2) + " V"
        case .amps: Format.number(v, decimals: 2) + " A"
        case .count: Format.number(v, decimals: 0)
        }
    }
}

/// One row of the table. `name` is either a raw sensor name (kept as is) or a localisation key + fallback.
struct SensorRow: Identifiable, Equatable, Sendable {
    var id: String
    var group: SensorGroup
    var nameKey: String?
    var nameFallback: String
    var nameArg: String?
    var value: Double
    var unit: SensorUnit

    var name: String {
        guard let k = nameKey else { return nameFallback }
        return nameArg.map { L.s(k, nameFallback, $0) } ?? L.s(k, nameFallback)
    }
}

/// Values the table needs that are not in the shared snapshot (read by ThermalStore every few seconds).
struct SensorExtras: Equatable, Sendable {
    var processCount: Int?
    var threadCount: Int?
    /// (SMC key, value) of plausible electrical readings.
    var electrical: [(key: String, value: Double)] = []
    /// (SMC key, °C) of temperature keys not already covered by HID sensors.
    var smcTemperatures: [(key: String, value: Double)] = []

    static func == (a: SensorExtras, b: SensorExtras) -> Bool {
        a.processCount == b.processCount && a.threadCount == b.threadCount &&
        a.electrical.map(\.key) == b.electrical.map(\.key) && a.electrical.map(\.value) == b.electrical.map(\.value) &&
        a.smcTemperatures.map(\.key) == b.smcTemperatures.map(\.key) && a.smcTemperatures.map(\.value) == b.smcTemperatures.map(\.value)
    }
}

enum SensorTableModel {
    /// Known electrical SMC keys and their names (only shown when they decode to plausible values).
    static let electricalKeys: [(key: String, name: String, unit: SensorUnit)] = [
        ("VD0R", "DC-in voltage", .volts), ("ID0R", "DC-in current", .amps), ("PDTR", "DC-in power", .watts),
        ("PPBR", "Battery power", .watts), ("VP0R", "Main rail voltage", .volts), ("IPBR", "Battery current", .amps),
    ]

    static func isPlausibleElectrical(_ v: Double, unit: SensorUnit) -> Bool {
        switch unit {
        case .volts: v > 0.3 && v < 60
        case .amps: v > 0.001 && v < 30
        case .watts: v > 0.05 && v < 500
        default: false
        }
    }

    /// Builds every row of the table from one snapshot (pure). Rows that do not exist on this Mac are absent.
    static func rows(from s: SensorSnapshot, extras: SensorExtras = SensorExtras()) -> [SensorRow] {
        var out: [SensorRow] = []
        func raw(_ id: String, _ g: SensorGroup, _ name: String, _ v: Double?, _ u: SensorUnit) {
            if let v, v.isFinite { out.append(SensorRow(id: id, group: g, nameKey: nil, nameFallback: name, value: v, unit: u)) }
        }
        func loc(_ id: String, _ g: SensorGroup, _ key: String, _ fallback: String, _ v: Double?, _ u: SensorUnit, arg: String? = nil) {
            if let v, v.isFinite { out.append(SensorRow(id: id, group: g, nameKey: key, nameFallback: fallback, nameArg: arg, value: v, unit: u)) }
        }
        // Temperatures by sensor group.
        for t in s.temperatures where SensorNaming.isPlausible(t.celsius) {
            let g: SensorGroup
            switch t.group {
            case .cpuPerformance: g = .cpuPerformance
            case .cpuEfficiency: g = .cpuEfficiency
            case .cpu: g = .cpuOther
            case .gpu: g = .gpu
            case .storage: g = .storage
            case .battery: g = .battery
            case .ambient: g = .ambient
            case .other: g = .other
            }
            raw("temp:" + t.name, g, t.name, t.celsius, .celsius)
        }
        loc("cpu:temp", .cpuOther, "thermal.row.cputemp", "CPU (hottest sensor)", s.cpuTemp, .celsius)
        loc("cpu:load", .cpuOther, "thermal.row.cpuload", "CPU load", s.cpuLoad, .percent)
        loc("cpu:pload", .cpuPerformance, "thermal.row.pload", "Performance cores load", s.pClusterLoad, .percent)
        loc("cpu:eload", .cpuEfficiency, "thermal.row.eload", "Efficiency cores load", s.eClusterLoad, .percent)
        // Frequency per cluster and per core (idle cores are not shown as 0 GHz).
        for c in s.clusters where c.activeRatio > 0 && c.mhz > 0 {
            let p = c.kind == .performance
            loc("freq:" + c.kind.rawValue, .cpuFrequency, p ? "thermal.row.pfreq" : "thermal.row.efreq",
                p ? "Performance cluster" : "Efficiency cluster", c.mhz, .mhz)
        }
        for c in s.cores where c.activeRatio > 0 && c.mhz > 0 {
            loc("core:" + c.channel, .cpuFrequency, "thermal.row.core", "Core {0}", c.mhz, .mhz, arg: c.channel)
        }
        loc("cpu:power", .cpuPower, "thermal.row.cpupower", "CPU power", s.cpuPower, .watts)
        loc("dram:power", .cpuPower, "thermal.row.drampower", "Memory (DRAM) power", s.dramPower, .watts)
        loc("gpu:temp", .gpu, "thermal.row.gputemp", "GPU (hottest sensor)", s.gpuTemp, .celsius)
        loc("gpu:load", .gpu, "thermal.row.gpuload", "GPU load", s.gpuLoad, .percent)
        loc("gpu:freq", .gpu, "thermal.row.gpufreq", "GPU frequency", s.gpuMHz.flatMap { $0 > 0 ? $0 : nil }, .mhz)
        loc("gpu:power", .gpu, "thermal.row.gpupower", "GPU power", s.gpuPower, .watts)
        loc("gpu:mem", .gpu, "thermal.row.gpumem", "Memory in use by the GPU", s.gpuMemoryBytes.map(Double.init), .bytes)
        loc("ane:power", .neuralEngine, "thermal.row.anepower", "Neural Engine power", s.anePower, .watts)
        if s.memory.totalBytes > 0 {
            loc("mem:used", .memory, "thermal.row.memused", "Memory used", Double(s.memory.usedBytes), .bytes)
            loc("mem:usedpct", .memory, "thermal.row.memusedpct", "Memory used (share)", s.memory.usedPercent, .percent)
            loc("mem:swap", .memory, "thermal.row.swap", "Swap used", Double(s.memory.swapUsedBytes), .bytes)
        }
        loc("ssd:temp", .storage, "thermal.row.ssdtemp", "SSD (hottest sensor)", s.ssdTemp, .celsius)
        if let b = s.battery {
            loc("bat:temp", .battery, "thermal.row.battemp", "Battery temperature", b.temperatureCelsius, .celsius)
            loc("bat:watts", .battery, "thermal.row.batwatts", "Battery charge (+) / discharge (-)", b.watts, .watts)
            loc("bat:volts", .battery, "thermal.row.batvolts", "Battery voltage", b.voltage, .volts)
            loc("bat:pct", .battery, "thermal.row.batpct", "Battery level", b.percent, .percent)
        }
        for f in s.fans {
            loc("fan:\(f.index)", .fans, "thermal.row.fan", "Fan {0}", f.rpm, .rpm, arg: String(f.index + 1))
        }
        loc("sys:power", .systemPower, "thermal.row.syspower", "Whole Mac (measured)", s.systemPower, .watts)
        loc("sys:adapter", .systemPower, "thermal.row.adapter", "Power adapter input", s.adapterPower, .watts)
        for e in extras.electrical {
            guard let def = electricalKeys.first(where: { $0.key == e.key }), isPlausibleElectrical(e.value, unit: def.unit) else { continue }
            out.append(SensorRow(id: "smc:" + e.key, group: .electrical, nameKey: "thermal.row.smc." + e.key.lowercased(),
                                 nameFallback: def.name, value: e.value, unit: def.unit))
        }
        loc("proc:count", .processes, "thermal.row.processes", "Processes", extras.processCount.map(Double.init), .count)
        loc("proc:threads", .processes, "thermal.row.threads", "Threads", extras.threadCount.map(Double.init), .count)
        for t in extras.smcTemperatures where SensorNaming.isPlausible(t.value) {
            raw("smc:" + t.key, .other, "SMC " + t.key, t.value, .celsius)
        }
        return out
    }

    /// Rows grouped in display order, rows sorted naturally ("Core PCPU2" before "Core PCPU10").
    static func grouped(_ rows: [SensorRow]) -> [(group: SensorGroup, rows: [SensorRow])] {
        let byGroup = Dictionary(grouping: rows, by: \.group)
        return SensorGroup.allCases.compactMap { g in
            guard let list = byGroup[g], !list.isEmpty else { return nil }
            // Summary rows (loc keys) first, then raw sensor names in natural order.
            let sorted = list.sorted { a, b in
                if (a.nameKey == nil) != (b.nameKey == nil) { return a.nameKey != nil }
                if a.nameKey != nil { return list.firstIndex(of: a)! < list.firstIndex(of: b)! }
                return a.nameFallback.localizedStandardCompare(b.nameFallback) == .orderedAscending
            }
            return (g, sorted)
        }
    }
}

/// Session Now / Min / Max / Avg per row with a module-side reset, plus 1 h histories for "My charts". Pure.
struct SensorStatsTracker {
    static let capacity = 3600
    private(set) var histories: [String: RingBuffer<Double?>] = [:]
    private(set) var resetDate: Date?

    /// Appends the values of one tick. Known rows missing from this tick get a gap.
    mutating func record(_ rows: [SensorRow]) {
        var seen = Set<String>()
        for r in rows {
            seen.insert(r.id)
            var buf = histories[r.id] ?? RingBuffer(capacity: Self.capacity)
            buf.append(r.value)
            histories[r.id] = buf
        }
        for id in histories.keys where !seen.contains(id) { histories[id]?.append(nil) }
    }

    mutating func reset(at date: Date = Date()) {
        histories.removeAll()
        resetDate = date
    }

    func stats(_ id: String) -> SeriesStats? { histories[id].flatMap { SeriesStats($0.elements) } }

    func history(_ id: String, last n: Int) -> [Double?] { histories[id]?.suffix(n) ?? [] }
}

/// "My charts" selection rules (pure, SMD Win SensorCharts): first click from the cards view only shows
/// the charts and adds the sensor; with 4 slots used the oldest leaves; clicking a charted sensor removes it.
enum MyChartsModel {
    static let slots = 4

    static func toggle(_ id: String, list: [String], showing: Bool) -> (list: [String], showing: Bool) {
        var l = list
        if !showing {
            if !l.contains(id) { l.append(id) }
            if l.count > slots { l.removeFirst(l.count - slots) }
            return (l, true)
        }
        if let i = l.firstIndex(of: id) {
            l.remove(at: i)
            return (l, true)
        }
        l.append(id)
        if l.count > slots { l.removeFirst(l.count - slots) }
        return (l, true)
    }
}
