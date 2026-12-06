import Foundation
import CheckupCore

/// Readings that the menu-bar items and the floating widget can show.
enum MenuBarMetric: String, Codable, CaseIterable, Sendable {
    case cpuTemp, cpuLoad, gpuLoad, memory, network, power, fan, battery

    var titleKey: String { "shell.metric.\(rawValue)" }
    var title: String {
        switch self {
        case .cpuTemp: L.s("shell.metric.cpuTemp", "CPU temperature")
        case .cpuLoad: L.s("shell.metric.cpuLoad", "CPU load")
        case .gpuLoad: L.s("shell.metric.gpuLoad", "GPU load")
        case .memory: L.s("shell.metric.memory", "Memory used")
        case .network: L.s("shell.metric.network", "Network")
        case .power: L.s("shell.metric.power", "Power")
        case .fan: L.s("shell.metric.fan", "Fan")
        case .battery: L.s("shell.metric.battery", "Battery")
        }
    }
    var shortTitle: String {
        switch self {
        case .cpuTemp: "CPU"
        case .cpuLoad: "CPU"
        case .gpuLoad: "GPU"
        case .memory: L.s("shell.metric.short.memory", "RAM")
        case .network: L.s("shell.metric.short.network", "NET")
        case .power: L.s("shell.metric.short.power", "PWR")
        case .fan: L.s("shell.metric.short.fan", "FAN")
        case .battery: L.s("shell.metric.short.battery", "BAT")
        }
    }
    var symbol: String {
        switch self {
        case .cpuTemp: "thermometer.medium"
        case .cpuLoad: "cpu"
        case .gpuLoad: "square.3.layers.3d"
        case .memory: "memorychip"
        case .network: "arrow.up.arrow.down"
        case .power: "bolt"
        case .fan: "fan"
        case .battery: "battery.75percent"
        }
    }
    /// Page the metric belongs to (click target in the widget / menu).
    var page: PageID {
        switch self {
        case .cpuTemp, .fan: .thermal
        case .cpuLoad, .gpuLoad: .dashboard
        case .memory: .memory
        case .network: .network
        case .power, .battery: .power
        }
    }
    var pageTarget: String? {
        switch self {
        case .cpuTemp, .fan: "sensors"
        case .battery: "battery"
        default: nil
        }
    }
    /// History key used for sparklines and min/avg/max tooltips.
    var historyKey: MetricKey? {
        switch self {
        case .cpuTemp: .cpuTemp
        case .cpuLoad: .cpuLoad
        case .gpuLoad: .gpuLoad
        case .memory: .memoryUsedPercent
        case .network: .netDownBps
        case .power: .systemPower
        case .fan: .fan0RPM
        case .battery: .batteryPercent
        }
    }
}

/// Pure text rendering of metrics for the menu bar (compact) — unit-tested.
enum MenuBarText {
    static func text(for metric: MenuBarMetric, snapshot s: SensorSnapshot, unit: TemperatureUnit) -> String? {
        switch metric {
        case .cpuTemp:
            guard let c = s.cpuTemp else { return nil }
            return temperature(c, unit: unit)
        case .cpuLoad:
            return "\(Int(s.cpuLoad.rounded()))%"
        case .gpuLoad:
            guard let g = s.gpuLoad else { return nil }
            return "\(Int(g.rounded()))%"
        case .memory:
            guard s.memory.totalBytes > 0 else { return nil }
            return "\(Int(s.memory.usedPercent.rounded()))%"
        case .network:
            return "↓\(compactRate(s.netDownBps)) ↑\(compactRate(s.netUpBps))"
        case .power:
            guard let w = power(s) else { return nil }
            return w < 10 ? String(format: "%.1fW", locale: Locale(identifier: "en_US_POSIX"), w) : "\(Int(w.rounded()))W"
        case .fan:
            guard let f = s.fans.first else { return nil }
            return "\(Int(f.rpm.rounded()))rpm"
        case .battery:
            guard let b = s.battery else { return nil }
            return "\(Int(b.percent.rounded()))%"
        }
    }

    /// Whole-system power when measured, else CPU + GPU (+ ANE, DRAM) package power.
    static func power(_ s: SensorSnapshot) -> Double? {
        if let w = s.systemPower { return w }
        let parts = [s.cpuPower, s.gpuPower, s.anePower, s.dramPower].compactMap { $0 }
        return parts.isEmpty ? nil : parts.reduce(0, +)
    }

    /// "62°" or "144°F"-style short temperature (data stays in Celsius).
    static func temperature(_ celsius: Double, unit: TemperatureUnit) -> String {
        switch unit {
        case .celsius: return "\(Int(celsius.rounded()))°"
        case .fahrenheit: return "\(Int((celsius * 9 / 5 + 32).rounded()))°F"
        }
    }

    /// "0", "850K", "1.2M", "12M", "1.1G" (bytes per second, decimal units like Activity Monitor).
    static func compactRate(_ bps: Double) -> String {
        let v = max(0, bps)
        let posix = Locale(identifier: "en_US_POSIX")
        if v < 1_000 { return "0K" }
        if v < 1_000_000 { return "\(Int((v / 1_000).rounded()))K" }
        if v < 10_000_000 { return String(format: "%.1fM", locale: posix, v / 1_000_000) }
        if v < 1_000_000_000 { return "\(Int((v / 1_000_000).rounded()))M" }
        return String(format: "%.1fG", locale: posix, v / 1_000_000_000)
    }

    /// Severity used to colour a metric (dynamic colours) and for "show only on alert".
    static func severity(for metric: MenuBarMetric, snapshot s: SensorSnapshot, cpuLimits: ThermalLimits, gpuLimits: ThermalLimits) -> Severity {
        switch metric {
        case .cpuTemp:
            guard let c = s.cpuTemp else { return .notTested }
            return max(cpuLimits.severity(for: c), s.thermalPressure.rawValue >= ThermalPressure.serious.rawValue ? s.thermalPressure.severity : .ok)
        case .cpuLoad: return s.cpuLoad >= 95 ? .warning : .ok
        case .gpuLoad: return (s.gpuLoad ?? 0) >= 95 ? .warning : .ok
        case .memory: return s.memory.pressure == .normal ? .ok : s.memory.pressure.severity
        case .network, .power, .fan: return .ok
        case .battery:
            guard let b = s.battery, !b.externalConnected else { return .ok }
            return b.percent <= 10 ? .critical : (b.percent <= 20 ? .warning : .ok)
        }
    }

    /// Worst state over a set of metrics plus the global thermal pressure.
    static func alertState(metrics: [MenuBarMetric], snapshot s: SensorSnapshot, cpuLimits: ThermalLimits, gpuLimits: ThermalLimits) -> Severity {
        var list = metrics.map { severity(for: $0, snapshot: s, cpuLimits: cpuLimits, gpuLimits: gpuLimits) }
        if let g = s.gpuTemp { list.append(gpuLimits.severity(for: g)) }
        if s.thermalPressure.rawValue >= ThermalPressure.serious.rawValue { list.append(s.thermalPressure.severity) }
        return Severity.worst(list)
    }

    /// Metrics that can be shown on this Mac (fan only with fans, battery only on laptops).
    static func applicable(_ metrics: [MenuBarMetric], hasFans: Bool, hasBattery: Bool) -> [MenuBarMetric] {
        metrics.filter { m in
            switch m {
            case .fan: hasFans
            case .battery: hasBattery
            default: true
            }
        }
    }
}
