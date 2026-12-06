import Foundation
import CheckupCore

/// What a stress test loads.
public enum StressKind: String, Codable, CaseIterable, Sendable {
    case cpu, gpu, cpuGpu, system

    var usesCPU: Bool { self != .gpu }
    var usesGPU: Bool { self != .cpu }
    var usesMemoryAndDisk: Bool { self == .system }

    /// Logical cores left free so macOS keeps responding (SMD Win: 1 for CPU, 2 for System).
    var reservedCores: Int { self == .system ? 2 : 1 }

    var label: String {
        switch self {
        case .cpu: L.s("thermal.plan.kind.cpu", "CPU")
        case .gpu: L.s("thermal.plan.kind.gpu", "GPU")
        case .cpuGpu: L.s("thermal.plan.kind.cpugpu", "CPU + GPU")
        case .system: L.s("thermal.plan.kind.system", "System")
        }
    }
}

/// Standard = 100 % on the test threads; endurance = 80 ms work / 20 ms rest per 100 ms slice.
public enum StressIntensity: String, Codable, CaseIterable, Sendable {
    case standard, endurance

    /// Share of each 100 ms slice spent working.
    var duty: Double { self == .endurance ? 0.8 : 1.0 }

    var label: String {
        self == .endurance ? L.s("thermal.plan.intensity.endurance", "Endurance (80 %)") : L.s("thermal.plan.intensity.standard", "Standard")
    }
}

public enum StressStop: Codable, Equatable, Hashable, Sendable {
    case manual
    case after(minutes: Int)

    static let choices: [StressStop] = [.after(minutes: 3), .after(minutes: 10), .after(minutes: 30), .after(minutes: 60), .manual]

    var seconds: TimeInterval? {
        if case .after(let m) = self { return TimeInterval(m * 60) }
        return nil
    }

    var label: String {
        switch self {
        case .manual: return "∞"
        case .after(let m): return L.s("thermal.plan.minutes.short", "{0}m", m)
        }
    }
}

public struct StressPlan: Codable, Equatable, Sendable {
    public var kind: StressKind
    public var intensity: StressIntensity
    public var stop: StressStop

    public init(kind: StressKind = .cpu, intensity: StressIntensity = .standard, stop: StressStop = .after(minutes: 10)) {
        self.kind = kind; self.intensity = intensity; self.stop = stop
    }

    /// Number of CPU worker threads for this plan on a Mac with `logicalCores` cores (never below 1).
    func cpuThreads(logicalCores: Int) -> Int {
        guard kind.usesCPU else { return 0 }
        return max(1, logicalCores - kind.reservedCores)
    }

    /// The sentence under the plan bar that says exactly what the test does (SMD Win StressPlan sentence builder).
    var sentence: String {
        var parts: [String] = []
        switch kind {
        case .cpu: parts.append(L.s("thermal.plan.say.cpu", "All processor cores under full load"))
        case .gpu: parts.append(L.s("thermal.plan.say.gpu", "Graphics under full load (Metal)"))
        case .cpuGpu: parts.append(L.s("thermal.plan.say.both", "Processor and graphics under full load at the same time; they share one chip, cooler and power budget, so this is the realistic worst case"))
        case .system: parts.append(L.s("thermal.plan.say.system", "Processor, graphics, memory and disk at the same time, the highest power draw"))
        }
        if intensity == .endurance {
            parts.append(L.s("thermal.plan.say.endurance", "held at 80 % so the temperature settles, for tests of 30 minutes or more"))
        } else {
            switch kind {
            case .cpu, .cpuGpu: parts.append(L.s("thermal.plan.say.std", "one core stays free so macOS keeps responding"))
            case .system: parts.append(L.s("thermal.plan.say.systemstd", "two cores stay free for the memory and disk work"))
            case .gpu: parts.append(L.s("thermal.plan.say.gpustd", "full load"))
            }
        }
        var s = parts.joined(separator: ", ") + ". "
        if let sec = stop.seconds {
            s += L.s("thermal.plan.say.stopsafter", "Stops automatically after {0} min.", Int(sec / 60))
        } else {
            s += L.s("thermal.plan.say.untilstopped", "Runs until stopped.")
        }
        if kind == .system && MachineInfo.current.isLaptop {
            s += " " + L.s("thermal.plan.say.charger", "Connect the charger for this test.")
        }
        return s
    }
}

/// Why a test ended.
public enum StressEnd: String, Codable, Sendable {
    case completed, stoppedByUser, thermalSafety, integrityError, sleep, deviceLost, error

    var isSafetyStop: Bool { self == .thermalSafety }
}

/// Live figures shown in the running banner and on the cards.
public struct StressLiveStats: Equatable, Sendable {
    public var maxCPU: Double?
    public var avgCPU: Double?
    public var maxGPU: Double?
    public var avgGPU: Double?
    public var cpuErrors = 0
    public var gpuErrors = 0
    public var memoryErrors = 0
    public var diskFaults = 0
    public var throttledPercent: Double = 0
    public var cpuThreads = 0
    public var gpuPassesPerSecond: Double?
    public var memoryMB: Int?
    public var memorySkipped = false
    public var diskReadMBps: Double?
    public var diskSkipped = false

    public init() {}

    var totalErrors: Int { cpuErrors + gpuErrors + memoryErrors }
}

/// Pure timing rules: duty cycle slices and the shared auto-stop deadline.
enum StressTiming {
    static let slice: TimeInterval = 0.1

    /// (work, rest) seconds of one 100 ms slice.
    static func sliceSplit(intensity: StressIntensity) -> (work: TimeInterval, rest: TimeInterval) {
        let work = slice * intensity.duty
        return (work, slice - work)
    }

    /// True when the test must stop now. A deadline changed while running applies at once
    /// (if already exceeded the test stops immediately).
    static func deadlineReached(elapsed: TimeInterval, stop: StressStop) -> Bool {
        guard let s = stop.seconds else { return false }
        return elapsed >= s
    }

    /// Seconds left, nil for "until stopped".
    static func remaining(elapsed: TimeInterval, stop: StressStop) -> TimeInterval? {
        stop.seconds.map { max(0, $0 - elapsed) }
    }

    /// Progress 0…1 for the thin line under the dial (nil for "until stopped").
    static func progress(elapsed: TimeInterval, stop: StressStop) -> Double? {
        stop.seconds.map { $0 > 0 ? min(1, elapsed / $0) : 1 }
    }
}

/// Thermal safety stop (pure). SMD Win: a component more than 10 °C above its alert limit for three
/// consecutive reads stops every test. Here the alert limit is `limits.warning` and `critical` is warning + 10,
/// so the rule is "at or above the critical limit for 3 s". Critical macOS thermal pressure stops at once.
public enum ThermalSafety {
    public static let requiredSeconds: Double = 3

    public static func shouldStop(cpu: Double?, gpu: Double?, limits: ThermalLimits, pressure: ThermalPressure, secondsAbove: Double) -> Bool {
        shouldStop(cpu: cpu, gpu: gpu, cpuLimits: limits, gpuLimits: limits, pressure: pressure, secondsAbove: secondsAbove)
    }

    public static func shouldStop(cpu: Double?, gpu: Double?, cpuLimits: ThermalLimits, gpuLimits: ThermalLimits,
                                  pressure: ThermalPressure, secondsAbove: Double) -> Bool {
        if pressure == .critical { return true }
        guard isAbove(cpu: cpu, gpu: gpu, cpuLimits: cpuLimits, gpuLimits: gpuLimits) != nil else { return false }
        return secondsAbove >= requiredSeconds
    }

    /// Which component is at or above its critical limit right now (nil = none).
    static func isAbove(cpu: Double?, gpu: Double?, cpuLimits: ThermalLimits, gpuLimits: ThermalLimits) -> (component: String, temp: Double, limit: Double)? {
        if let c = cpu, c >= cpuLimits.critical { return ("cpu", c, cpuLimits.critical) }
        if let g = gpu, g >= gpuLimits.critical { return ("gpu", g, gpuLimits.critical) }
        return nil
    }
}

/// Thread-safe counters shared between worker threads and the controller.
final class StressCounters: @unchecked Sendable {
    private let lock = NSLock()
    private var _errors = 0
    private var _work: UInt64 = 0
    private var _faults = 0
    private var _faultMessage: String?

    var errors: Int { lock.lock(); defer { lock.unlock() }; return _errors }
    var work: UInt64 { lock.lock(); defer { lock.unlock() }; return _work }
    var faults: Int { lock.lock(); defer { lock.unlock() }; return _faults }
    var faultMessage: String? { lock.lock(); defer { lock.unlock() }; return _faultMessage }

    func addError(_ n: Int = 1) { lock.lock(); _errors += n; lock.unlock() }
    func addWork(_ n: UInt64) { lock.lock(); _work &+= n; lock.unlock() }
    /// A technical fault (not corruption). Only the first message is kept (surfaced once per session).
    func addFault(_ message: String) {
        lock.lock(); _faults += 1; if _faultMessage == nil { _faultMessage = message }; lock.unlock()
    }
}

/// Stop flag readable from worker threads.
final class StopFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var _stopped = false
    var isStopped: Bool { lock.lock(); defer { lock.unlock() }; return _stopped }
    func stop() { lock.lock(); _stopped = true; lock.unlock() }
}

/// Monotonic seconds (mach_absolute_time based).
enum MonoClock {
    private static let timebase: Double = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return Double(info.numer) / Double(info.denom) / 1e9
    }()
    static func now() -> Double { Double(mach_absolute_time()) * timebase }
}
