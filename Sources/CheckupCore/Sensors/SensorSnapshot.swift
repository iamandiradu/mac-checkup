import Foundation

public enum TemperatureGroup: String, Codable, Sendable, CaseIterable {
    case cpuPerformance, cpuEfficiency, cpu, gpu, storage, battery, ambient, other
}

public struct TemperatureReading: Codable, Equatable, Sendable, Identifiable {
    public var name: String          // sensor's own name, e.g. "PMU tdie3", "NAND CH0 temp"
    public var celsius: Double
    public var group: TemperatureGroup
    public var id: String { name }
    public init(name: String, celsius: Double, group: TemperatureGroup) {
        self.name = name; self.celsius = celsius; self.group = group
    }
}

public enum CoreKind: String, Codable, Sendable { case efficiency, performance }

public struct ClusterFrequency: Codable, Equatable, Sendable {
    public var kind: CoreKind
    /// Average frequency of the cluster's cores while they were active, MHz.
    public var mhz: Double
    /// Share of time the cores were running (0…1).
    public var activeRatio: Double
    /// Highest frequency in the cluster's DVFS table, MHz.
    public var maxMHz: Double
    /// Fastest core's active frequency in this interval, MHz.
    public var fastestCoreMHz: Double
}

public struct CoreFrequency: Codable, Equatable, Sendable {
    public var channel: String       // "ECPU0", "PCPU3"
    public var kind: CoreKind
    public var mhz: Double           // 0 when the core was idle for the whole interval
    public var activeRatio: Double
}

public enum MemoryPressure: Int, Codable, Sendable { case normal = 1, warning = 2, critical = 4
    public var severity: Severity { self == .normal ? .ok : (self == .warning ? .warning : .critical) }
}

public struct MemoryStats: Codable, Equatable, Sendable {
    public var totalBytes: UInt64 = 0
    /// Activity Monitor's "Memory Used": app + wired + compressed.
    public var usedBytes: UInt64 = 0
    public var appBytes: UInt64 = 0
    public var wiredBytes: UInt64 = 0
    public var compressedBytes: UInt64 = 0
    public var cachedBytes: UInt64 = 0
    public var freeBytes: UInt64 = 0
    public var swapUsedBytes: UInt64 = 0
    public var swapTotalBytes: UInt64 = 0
    public var pressure: MemoryPressure = .normal
    public var pageInsPerSecond: Double = 0
    public var swapInsPerSecond: Double = 0
    public var usedPercent: Double { totalBytes == 0 ? 0 : Double(usedBytes) / Double(totalBytes) * 100 }
}

public struct BatteryState: Codable, Equatable, Sendable {
    public var percent: Double
    public var isCharging: Bool
    public var externalConnected: Bool
    public var fullyCharged: Bool
    /// Positive = charging, negative = discharging (W).
    public var watts: Double?
    public var voltage: Double?
    public var cycleCount: Int?
    public var designCycleCount: Int?
    /// AppleRawMaxCapacity ÷ DesignCapacity × 100.
    public var healthPercent: Double?
    public var temperatureCelsius: Double?
    public var minutesRemaining: Int?
    public var adapterWatts: Int?
    public var adapterName: String?
}

public struct FanReading: Codable, Equatable, Sendable, Identifiable {
    public var index: Int
    public var rpm: Double
    public var minRPM: Double?
    public var maxRPM: Double?
    public var id: Int { index }
}

public enum ThermalPressure: Int, Codable, Sendable { case nominal = 0, fair, serious, critical
    public var severity: Severity { switch self { case .nominal: .ok; case .fair: .info; case .serious: .warning; case .critical: .critical } }
}

/// One reading of every shared sensor. Optional = this Mac/source does not provide it: hide the row.
public struct SensorSnapshot: Sendable {
    public var time = Date()
    // Load
    public var cpuLoad: Double = 0                 // 0…100, all cores
    public var perCoreLoad: [Double] = []          // index = logical CPU (efficiency cores first)
    public var eClusterLoad: Double?
    public var pClusterLoad: Double?
    // Temperatures
    public var temperatures: [TemperatureReading] = []
    public var cpuTemp: Double?                    // hottest CPU die sensor
    public var gpuTemp: Double?
    public var ssdTemp: Double?
    public var batteryTemp: Double?
    // Frequency
    public var clusters: [ClusterFrequency] = []
    public var cores: [CoreFrequency] = []
    public var gpuMHz: Double?
    // Power (W)
    public var cpuPower: Double?
    public var gpuPower: Double?
    public var anePower: Double?
    public var dramPower: Double?
    public var systemPower: Double?                // SMC PSTR, measured whole-system power
    public var adapterPower: Double?               // SMC PDTR
    // GPU
    public var gpuLoad: Double?                    // 0…100
    public var gpuMemoryBytes: UInt64?
    // Memory, disk, network
    public var memory = MemoryStats()
    public var diskReadBps: Double = 0
    public var diskWriteBps: Double = 0
    public var netDownBps: Double = 0
    public var netUpBps: Double = 0
    // Battery, fans, state
    public var battery: BatteryState?
    public var fans: [FanReading] = []
    public var thermalPressure: ThermalPressure = .nominal
    public var lowPowerMode = false
    public var onBattery = false

    public init() {}

    public func cluster(_ kind: CoreKind) -> ClusterFrequency? { clusters.first { $0.kind == kind } }
    /// True when the snapshot is older than `maxAge` seconds (show "—"/hide instead of stale numbers).
    public func isStale(maxAge: TimeInterval, now: Date = Date()) -> Bool { now.timeIntervalSince(time) > maxAge }
}

/// Keys of the histories SensorHub records (1 point per read, 3600 points).
public enum MetricKey: String, CaseIterable, Sendable {
    case cpuLoad, eClusterLoad, pClusterLoad, cpuTemp, gpuTemp, ssdTemp, batteryTemp
    case pClusterMHz, eClusterMHz, gpuMHz
    case cpuPower, gpuPower, anePower, systemPower
    case gpuLoad, memoryUsedPercent, swapUsedBytes
    case diskReadBps, diskWriteBps, netDownBps, netUpBps
    case batteryPercent, batteryWatts, fan0RPM

    public func value(in s: SensorSnapshot) -> Double? {
        switch self {
        case .cpuLoad: s.cpuLoad
        case .eClusterLoad: s.eClusterLoad
        case .pClusterLoad: s.pClusterLoad
        case .cpuTemp: s.cpuTemp
        case .gpuTemp: s.gpuTemp
        case .ssdTemp: s.ssdTemp
        case .batteryTemp: s.batteryTemp
        case .pClusterMHz: s.cluster(.performance).flatMap { $0.activeRatio > 0 ? $0.mhz : nil }
        case .eClusterMHz: s.cluster(.efficiency).flatMap { $0.activeRatio > 0 ? $0.mhz : nil }
        case .gpuMHz: s.gpuMHz
        case .cpuPower: s.cpuPower
        case .gpuPower: s.gpuPower
        case .anePower: s.anePower
        case .systemPower: s.systemPower
        case .gpuLoad: s.gpuLoad
        case .memoryUsedPercent: s.memory.totalBytes > 0 ? s.memory.usedPercent : nil
        case .swapUsedBytes: Double(s.memory.swapUsedBytes)
        case .diskReadBps: s.diskReadBps
        case .diskWriteBps: s.diskWriteBps
        case .netDownBps: s.netDownBps
        case .netUpBps: s.netUpBps
        case .batteryPercent: s.battery?.percent
        case .batteryWatts: s.battery?.watts
        case .fan0RPM: s.fans.first?.rpm
        }
    }
}

/// Pure classification of a HID/SMC temperature sensor name into a group (unit-tested).
/// Names differ per chip generation, so this matches prefixes/fragments and never a fixed list.
public enum SensorNaming {
    public static func group(for name: String) -> TemperatureGroup {
        let n = name.lowercased()
        if n.contains("nand") || n.contains("ssd") { return .storage }
        if n.contains("gas gauge") || n.contains("battery") { return .battery }
        if n.contains("gpu") { return .gpu }
        if n.hasPrefix("pacc") || n.contains("pacc mtr") { return .cpuPerformance }
        if n.hasPrefix("eacc") || n.contains("eacc mtr") { return .cpuEfficiency }
        if n.contains("tdie") || n.contains("soc mtr") || n.contains("cpu") { return .cpu }
        if n.contains("tcal") { return .other }
        if n.contains("tdev") || n.contains("ambient") || n.contains("skin") || n.contains("tp") { return .ambient }
        return .other
    }

    /// Plausibility filter: sensors report 0 or absurd values when unpowered.
    public static func isPlausible(_ celsius: Double) -> Bool { celsius > 1 && celsius < 130 }
}
