import Foundation
import CheckupCore

public enum ThrottleKind: String, Codable, Sendable {
    case thermal, fanless, lowPower, battery, powerLimit, unknown
}

/// One plain-language throttling verdict. Built at render time (texts follow the current language).
public struct ThrottleFinding: Equatable, Sendable {
    public var severity: Severity
    public var title: String
    public var explanation: String
    public var advice: String
    public var kind: ThrottleKind = .unknown
    public var fromMHz: Double?
    public var toMHz: Double?

    /// Short chip text ("Temperature limit", "Power limit").
    var chip: String {
        switch kind {
        case .thermal, .fanless: L.s("thermal.throttle.chip.temp", "Temperature limit")
        case .powerLimit: L.s("thermal.throttle.chip.power", "Power limit")
        case .lowPower: L.s("thermal.throttle.chip.lowpower", "Low Power Mode")
        case .battery: L.s("thermal.throttle.chip.battery", "On battery")
        case .unknown: L.s("thermal.throttle.chip.unknown", "Slower than usual")
        }
    }
}

/// Throttling detection for Apple silicon (pure). There is no PROCHOT flag or per-reason register, so reasons are
/// inferred: macOS thermal pressure at serious or above, a `pmset -g therm` CPU speed limit below 100, or the
/// P-cluster frequency more than 15 % below its recent maximum while the load stays at 90 % or more.
public enum ThrottleDetector {
    /// Load at which a sample counts as "real load" for the reference frequency (SMD Win: 55 %).
    static let referenceLoad = 55.0
    /// Load at which a frequency drop counts.
    static let busyLoad = 90.0
    /// Frequency below this share of the reference = slowed down.
    static let dropRatio = 0.85
    /// Recent samples averaged for the current frequency.
    static let recentCount = 5

    public static func evaluate(samples: [SensorSnapshot], underLoad: Bool) -> ThrottleFinding? {
        evaluate(samples: samples, underLoad: underLoad, speedLimit: nil, hasFans: true, limits: ThermalLimits.resolve(manual: nil))
    }

    public static func evaluate(samples: [SensorSnapshot], underLoad: Bool, speedLimit: Int?, hasFans: Bool, limits: ThermalLimits) -> ThrottleFinding? {
        guard let last = samples.last else { return nil }
        let pressureHigh = last.thermalPressure.rawValue >= ThermalPressure.serious.rawValue
        let speedLimited = (speedLimit ?? 100) < 100
        let drop = frequencyDrop(samples: samples)
        let hot = (last.cpuTemp ?? 0) >= limits.warning
        let fmt = { (mhz: Double) in Format.number(mhz / 1000, decimals: 1) }

        if pressureHigh || speedLimited || (drop != nil && hot) {
            if !hasFans && !pressureHigh && !speedLimited, let d = drop {
                return ThrottleFinding(
                    severity: .info,
                    title: L.s("thermal.throttle.fanless.title", "Slowing down to stay cool (fanless design)"),
                    explanation: L.s("thermal.throttle.fanless.text", "This Mac has no fan; it cools passively and slows down when hot. The processor went from {0} to {1} GHz at {2}.", fmt(d.from), fmt(d.to), last.cpuTemp.map { Format.temperature($0) } ?? "?"),
                    advice: L.s("thermal.throttle.fanless.advice", "This is normal under long load. A cool room and a hard surface help."),
                    kind: .fanless, fromMHz: d.from, toMHz: d.to)
            }
            let explanation: String
            if let d = drop, let t = last.cpuTemp {
                explanation = L.s("thermal.throttle.thermal.text", "The processor slowed from {0} to {1} GHz because the chip reached {2}. macOS lowers the speed to protect it.", fmt(d.from), fmt(d.to), Format.temperature(t))
            } else if speedLimited, let lim = speedLimit {
                explanation = L.s("thermal.throttle.thermal.limit", "macOS limits the processor to {0} % of its speed because of heat.", lim)
            } else {
                explanation = L.s("thermal.throttle.thermal.pressure", "macOS reports {0} thermal pressure, so it lowers the speed to protect the chip.", pressureName(last.thermalPressure))
            }
            return ThrottleFinding(
                severity: last.thermalPressure == .critical ? .critical : .warning,
                title: L.s("thermal.throttle.thermal.title", "The processor is slowing down because it is hot"),
                explanation: explanation,
                advice: L.s("thermal.throttle.thermal.advice", "A blocked vent or dust in the fan can cause this. Keep the vents free and use the Mac on a hard surface."),
                kind: .thermal, fromMHz: drop?.from, toMHz: drop?.to)
        }
        if last.lowPowerMode && (underLoad || drop != nil) {
            return ThrottleFinding(
                severity: .info,
                title: L.s("thermal.throttle.lowpower.title", "Low Power Mode keeps the speed down"),
                explanation: L.s("thermal.throttle.lowpower.text", "Low Power Mode is on, so macOS reduces performance on purpose to save energy and heat."),
                advice: L.s("thermal.throttle.lowpower.advice", "For full speed, switch the energy mode to Automatic (below or in System Settings > Battery)."),
                kind: .lowPower, fromMHz: drop?.from, toMHz: drop?.to)
        }
        guard let d = drop else { return nil }
        if last.onBattery {
            return ThrottleFinding(
                severity: .info,
                title: L.s("thermal.throttle.battery.title", "Running slower on battery"),
                explanation: L.s("thermal.throttle.battery.text", "On battery the processor went from {0} to {1} GHz to save energy.", fmt(d.from), fmt(d.to)),
                advice: L.s("thermal.throttle.battery.advice", "Connect the charger for full speed."),
                kind: .battery, fromMHz: d.from, toMHz: d.to)
        }
        if last.cpuLoad >= busyLoad || underLoad {
            return ThrottleFinding(
                severity: .info,
                title: L.s("thermal.throttle.power.title", "Speed settles under long load (normal)"),
                explanation: L.s("thermal.throttle.power.text", "The processor slowed from {0} to {1} GHz to stay within the power the chip allows when all cores are busy. The temperature is fine.", fmt(d.from), fmt(d.to)),
                advice: L.s("thermal.throttle.power.advice", "This is expected behaviour. No action needed."),
                kind: .powerLimit, fromMHz: d.from, toMHz: d.to)
        }
        return ThrottleFinding(
            severity: .info,
            title: L.s("thermal.throttle.unknown.title", "The processor runs slower than it can"),
            explanation: L.s("thermal.throttle.unknown.text", "The processor runs at {0} GHz instead of {1} GHz without a clear reason.", fmt(d.to), fmt(d.from)),
            advice: L.s("thermal.throttle.unknown.advice", "If this keeps happening, restart the Mac and test again."),
            kind: .unknown, fromMHz: d.from, toMHz: d.to)
    }

    /// Share (0…100) of samples in which the Mac was throttled.
    public static func throttledPercent(samples: [SensorSnapshot]) -> Double {
        guard !samples.isEmpty else { return 0 }
        let ref = referenceMHz(samples)
        let n = samples.filter { isThrottled($0, reference: ref) }.count
        return Double(n) / Double(samples.count) * 100
    }

    /// Most frequent reason among the throttled samples (saved with each stress record).
    static func mainReason(samples: [SensorSnapshot], limits: ThermalLimits) -> ThrottleKind? {
        let ref = referenceMHz(samples)
        var counts: [ThrottleKind: Int] = [:]
        for s in samples where isThrottled(s, reference: ref) {
            let k: ThrottleKind
            if s.thermalPressure.rawValue >= ThermalPressure.serious.rawValue || (s.cpuTemp ?? 0) >= limits.warning { k = .thermal }
            else if s.lowPowerMode { k = .lowPower }
            else if s.onBattery { k = .battery }
            else { k = .powerLimit }
            counts[k, default: 0] += 1
        }
        return counts.max { $0.value < $1.value }?.key
    }

    static func isThrottled(_ s: SensorSnapshot, reference: Double?) -> Bool {
        if s.thermalPressure.rawValue >= ThermalPressure.serious.rawValue { return true }
        guard let ref = reference, let mhz = pMHz(s), load(s) >= busyLoad else { return false }
        return mhz < ref * dropRatio
    }

    static func load(_ s: SensorSnapshot) -> Double { s.pClusterLoad ?? s.cpuLoad }

    static func pMHz(_ s: SensorSnapshot) -> Double? {
        guard let c = s.cluster(.performance), c.activeRatio > 0, c.mhz > 0 else { return nil }
        return c.mhz
    }

    /// Highest P-cluster frequency seen under real load.
    static func referenceMHz(_ samples: [SensorSnapshot]) -> Double? {
        samples.filter { load($0) >= referenceLoad }.compactMap(pMHz).max()
    }

    /// (reference, current) when the recent busy frequency is more than 15 % below the reference.
    static func frequencyDrop(samples: [SensorSnapshot]) -> (from: Double, to: Double)? {
        guard let ref = referenceMHz(samples) else { return nil }
        let recent = samples.suffix(recentCount)
        let busy = recent.filter { load($0) >= busyLoad }.compactMap(pMHz)
        guard busy.count >= 3, busy.count * 2 >= recent.count else { return nil }
        let avg = busy.reduce(0, +) / Double(busy.count)
        return avg < ref * dropRatio ? (ref, avg) : nil
    }

    static func pressureName(_ p: ThermalPressure) -> String {
        switch p {
        case .nominal: L.s("thermal.pressure.nominal", "normal")
        case .fair: L.s("thermal.pressure.fair", "moderate")
        case .serious: L.s("thermal.pressure.serious", "serious")
        case .critical: L.s("thermal.pressure.critical", "critical")
        }
    }
}

/// `pmset -g therm` reader (CPU_Speed_Limit, CPU_Scheduler_Limit, CPU_Available_CPUs, warning levels).
public struct PmsetTherm: Equatable, Sendable {
    public var speedLimit: Int?
    public var schedulerLimit: Int?
    public var availableCPUs: Int?
    public var thermalWarningLevel: Int?
    public var performanceWarningLevel: Int?

    /// Pure parser.
    public static func parse(_ text: String) -> PmsetTherm {
        var r = PmsetTherm()
        func intAfter(_ key: String) -> Int? {
            guard let range = text.range(of: key) else { return nil }
            let rest = text[range.upperBound...].drop { $0 == " " || $0 == "\t" || $0 == "=" || $0 == ":" }
            return Int(rest.prefix { $0.isNumber })
        }
        r.speedLimit = intAfter("CPU_Speed_Limit")
        r.schedulerLimit = intAfter("CPU_Scheduler_Limit")
        r.availableCPUs = intAfter("CPU_Available_CPUs")
        if let rng = text.range(of: "Thermal warning level set to ") {
            r.thermalWarningLevel = Int(text[rng.upperBound...].prefix { $0.isNumber })
        }
        if let rng = text.range(of: "Performance warning level set to ") {
            r.performanceWarningLevel = Int(text[rng.upperBound...].prefix { $0.isNumber })
        }
        return r
    }

    public static func read() async -> PmsetTherm {
        let r = await CommandRunner.run("/usr/bin/pmset", ["-g", "therm"], timeout: 5)
        return parse(r.stdout)
    }
}
