import Foundation
import CheckupCore

/// Outcome of one stress run. Stores raw values only; texts are built when shown.
public struct StressResult: Codable, Equatable, Sendable {
    public var plan: StressPlan
    public var started: Date
    public var duration: TimeInterval
    public var end: StressEnd
    public var cpuErrors = 0
    public var gpuErrors = 0
    public var memoryErrors = 0
    public var diskFaults = 0
    public var maxCPU: Double?
    public var avgCPU: Double?
    public var maxGPU: Double?
    public var avgGPU: Double?
    public var throttledPercent: Double?
    public var throttleReason: ThrottleKind?
    /// Safety stop details: component ("cpu"/"gpu"/"pressure"), temperature and limit.
    public var safetyComponent: String?
    public var safetyTemp: Double?
    public var safetyLimit: Double?
    /// Technical message (GPU error text, first worker fault).
    public var detail: String?
    public var gpuPassesPerSecond: Double?
    public var cpuThreads: Int = 0
    public var memoryMB: Int?

    public init(plan: StressPlan, started: Date, duration: TimeInterval, end: StressEnd) {
        self.plan = plan; self.started = started; self.duration = duration; self.end = end
    }

    public var integrityErrors: Int { cpuErrors + gpuErrors + memoryErrors }

    /// Minimum run length that is saved for the Health check (SMD Win: 20 s).
    static let minimumRecordSeconds: TimeInterval = 20

    /// Health severity of the run.
    var severity: Severity {
        if integrityErrors > 0 || end == .deviceLost || end == .integrityError { return .critical }
        if end == .thermalSafety { return .warning }
        if end == .error { return .warning }
        if (throttledPercent ?? 0) >= 20 && throttleReason == .thermal { return .warning }
        return .ok
    }

    /// Passed = no integrity errors and the hardware did not fail. A safety stop is not a failure.
    var passed: Bool {
        integrityErrors == 0 && end != .deviceLost && end != .integrityError && end != .error
    }

    /// Records written to `TestResultStore` (empty for runs shorter than 20 s). The combined test records
    /// both a CPU and a GPU result; the full-system test records `system-stress`.
    func testRecords(machineID: String = MachineInfo.current.machineID) -> [TestRecord] {
        guard duration >= Self.minimumRecordSeconds else { return [] }
        let note: String? = {
            switch end {
            case .thermalSafety: return "stopped-for-safety"
            case .sleep: return "stopped-by-sleep"
            case .deviceLost: return "gpu-device-lost"
            case .error: return detail.map { "error: " + $0 } ?? "error"
            default: return nil
            }
        }()
        func record(_ kind: String, errors: Int, maxT: Double?, avgT: Double?, throttle: Double?) -> TestRecord {
            var r = TestRecord(kind: kind, date: started, durationSeconds: duration, passed: passed, integrityErrors: errors,
                               maxTemperature: maxT, averageTemperature: avgT, throttledPercent: throttle, note: note)
            r.machineID = machineID
            return r
        }
        switch plan.kind {
        case .cpu: return [record("cpu-stress", errors: cpuErrors, maxT: maxCPU, avgT: avgCPU, throttle: throttledPercent)]
        case .gpu: return [record("gpu-stress", errors: gpuErrors, maxT: maxGPU, avgT: avgGPU, throttle: nil)]
        case .cpuGpu:
            return [record("cpu-stress", errors: cpuErrors, maxT: maxCPU, avgT: avgCPU, throttle: throttledPercent),
                    record("gpu-stress", errors: gpuErrors, maxT: maxGPU, avgT: avgGPU, throttle: nil)]
        case .system:
            let maxT = [maxCPU, maxGPU].compactMap { $0 }.max()
            return [record("system-stress", errors: integrityErrors, maxT: maxT, avgT: avgCPU, throttle: throttledPercent)]
        }
    }

    // MARK: Texts

    /// One-line verdict (toast, result card, PDF).
    var verdict: String {
        let mins = Format.duration(duration)
        switch end {
        case .thermalSafety:
            if safetyComponent == "pressure" {
                return L.s("thermal.result.safety.pressure", "Stress test stopped: macOS reported critical thermal pressure. Check the cooling before testing again.")
            }
            let comp = safetyComponent == "gpu" ? L.s("thermal.word.gpu", "graphics") : L.s("thermal.word.cpu", "processor")
            return L.s("thermal.result.safety", "Stress test stopped: the {0} reached {1}, at or above its limit ({2}). Check the cooling before testing again.",
                       comp, safetyTemp.map { Format.temperature($0) } ?? "?", safetyLimit.map { Format.temperature($0) } ?? "?")
        case .sleep:
            return L.s("thermal.result.sleep", "Stress test stopped: the Mac went to sleep. Start it again if you want to continue.")
        case .deviceLost:
            return L.s("thermal.result.devicelost", "The graphics test stopped: the GPU reported an error or was restarted during the test. This can point to a graphics problem.")
        case .error:
            return L.s("thermal.result.error", "The test stopped because of a technical problem after {0}.", mins)
        case .integrityError, .completed, .stoppedByUser:
            if integrityErrors > 0 {
                return L.s("thermal.result.errors", "Finished after {0} with {1} calculation errors. A healthy Mac makes none: this points to a hardware problem.", mins, integrityErrors)
            }
            if end == .stoppedByUser {
                return L.s("thermal.result.stopped", "Stopped after {0}, no calculation errors.", mins)
            }
            return L.s("thermal.result.ok", "Finished after {0}, no calculation errors.", mins)
        }
    }

    var throttleText: String? {
        guard let p = throttledPercent else { return nil }
        if p < 1 { return L.s("thermal.result.nothrottle", "No throttling") }
        let reason: String = {
            switch throttleReason {
            case .thermal, .fanless: return L.s("thermal.throttle.chip.temp", "Temperature limit")
            case .lowPower: return L.s("thermal.throttle.chip.lowpower", "Low Power Mode")
            case .battery: return L.s("thermal.throttle.chip.battery", "On battery")
            case .powerLimit: return L.s("thermal.throttle.chip.power", "Power limit")
            case .unknown, .none: return L.s("thermal.throttle.chip.unknown", "Slower than usual")
            }
        }()
        return L.s("thermal.result.throttled", "{0} of the time ({1})", Format.percent(p), reason)
    }
}

/// Persists the last result (`stress-last.json`) so it survives restarts and feeds diagnostics.
enum StressResultFile {
    static var url: URL { AppPaths.file("stress-last.json") }
    static func save(_ r: StressResult) {
        do { try AppPaths.writeJSON(r, to: url) } catch { AppLog.swallowed(error) }
    }
    static func load() -> StressResult? { AppPaths.readJSON(StressResult.self, from: url) }
}
