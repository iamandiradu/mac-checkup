import Foundation
import CheckupCore

/// The four components of the Benchmark page, in run order (processor, memory, graphics, storage as in SMD Win).
enum BenchTest: String, Codable, CaseIterable, CodingKeyRepresentable, Sendable {
    case processor, memory, storage, graphics

    /// Order the tests run in: graphics before storage (SMD Win order), with a cooling pause before graphics.
    static let runOrder: [BenchTest] = [.processor, .memory, .graphics, .storage]

    var title: String {
        switch self {
        case .processor: return L.s("bench.test.processor", "Processor")
        case .memory: return L.s("bench.test.memory", "Memory")
        case .storage: return L.s("bench.test.storage", "Storage")
        case .graphics: return L.s("bench.test.graphics", "Graphics")
        }
    }

    var symbol: String {
        switch self {
        case .processor: return "cpu"
        case .memory: return "memorychip"
        case .storage: return "internaldrive"
        case .graphics: return "cube.transparent"
        }
    }

    /// Expected seconds per component (for "time left").
    var expectedSeconds: Double {
        switch self {
        case .processor: return 28
        case .memory: return 12
        case .storage: return 20
        case .graphics: return 16
        }
    }

    var info: String {
        switch self {
        case .processor: return L.s("bench.test.processor.info", "Mandelbrot and FFT calculations on one core and on all cores, plus compressing text-like data. Then 4 more seconds on all cores show whether the speed holds under load.")
        case .memory: return L.s("bench.test.memory.info", "How fast the processor reads memory (GB/s) and how long one random access takes (ns).")
        case .storage: return L.s("bench.test.storage.info", "Sequential reading and writing and 4K random reads on the chosen volume, with a temporary file that is deleted at the end.")
        case .graphics: return L.s("bench.test.graphics.info", "A 3D scene drawn off-screen at 1920 × 1080, floating-point compute and copying data in graphics memory, measured with GPU timestamps.")
        }
    }
}

/// Raw measured values. Every field is optional; the unit is in the name.
struct RawBenchValues: Codable, Equatable, Sendable {
    // processor ("points": one Intel i5-4570 core = 1.0, same scale as SMD Win)
    var cpuSingle: Double?
    var cpuMulti: Double?
    var cpuCompressMBps: Double?
    /// Share of the all-cores speed kept after ~20 s of load (0…1).
    var cpuSustainedRatio: Double?
    var cpuCalcErrors: Int?
    // memory
    var memCopyGBps: Double?
    var memReadGBps: Double?
    var memWriteGBps: Double?
    var memLatencyNs: Double?
    // storage
    var diskSeqReadMBps: Double?
    var diskSeqWriteMBps: Double?
    var disk4KReadIOPS: Double?
    var disk4KWriteIOPS: Double?
    /// Speed of the last quarter of the sequential write ÷ the first quarter.
    var diskWriteHoldRatio: Double?
    // graphics
    var gpuComputeScore: Double?     // GFLOPS (FP32)
    var gpuRenderFPS: Double?
    var gpuMemoryGBps: Double?

    init() {}

    /// 4K random read in MB/s (the unit of the SMD Win scale).
    var disk4KReadMBps: Double? { disk4KReadIOPS.map { $0 * 4096 / 1_000_000 } }

    /// Memory bandwidth used for the mark: read speed (as SMD Win), else copy speed.
    var memBandwidthGBps: Double? { memReadGBps ?? memCopyGBps }

    /// Field names (stable, used for suspects and the record).
    static let fieldNames: [String] = ["cpuSingle", "cpuMulti", "cpuCompressMBps", "memReadGBps", "memCopyGBps", "memLatencyNs",
                                       "diskSeqReadMBps", "diskSeqWriteMBps", "disk4KReadIOPS", "gpuRenderFPS", "gpuComputeScore", "gpuMemoryGBps"]

    /// A copy with the named fields removed (suspect values are left out of the marks).
    func removing(_ fields: Set<String>) -> RawBenchValues {
        var r = self
        for f in fields {
            switch f {
            case "cpuSingle": r.cpuSingle = nil
            case "cpuMulti": r.cpuMulti = nil
            case "cpuCompressMBps": r.cpuCompressMBps = nil
            case "memReadGBps": r.memReadGBps = nil
            case "memCopyGBps": r.memCopyGBps = nil
            case "memLatencyNs": r.memLatencyNs = nil
            case "diskSeqReadMBps": r.diskSeqReadMBps = nil
            case "diskSeqWriteMBps": r.diskSeqWriteMBps = nil
            case "disk4KReadIOPS": r.disk4KReadIOPS = nil
            case "gpuRenderFPS": r.gpuRenderFPS = nil
            case "gpuComputeScore": r.gpuComputeScore = nil
            case "gpuMemoryGBps": r.gpuMemoryGBps = nil
            default: break
            }
        }
        return r
    }

    func value(_ field: String) -> Double? {
        switch field {
        case "cpuSingle": return cpuSingle
        case "cpuMulti": return cpuMulti
        case "cpuCompressMBps": return cpuCompressMBps
        case "memReadGBps": return memReadGBps
        case "memCopyGBps": return memCopyGBps
        case "memLatencyNs": return memLatencyNs
        case "diskSeqReadMBps": return diskSeqReadMBps
        case "diskSeqWriteMBps": return diskSeqWriteMBps
        case "disk4KReadIOPS": return disk4KReadIOPS
        case "gpuRenderFPS": return gpuRenderFPS
        case "gpuComputeScore": return gpuComputeScore
        case "gpuMemoryGBps": return gpuMemoryGBps
        default: return nil
        }
    }

    /// Merges the values that `other` measured into this one.
    mutating func merge(_ o: RawBenchValues) {
        cpuSingle = o.cpuSingle ?? cpuSingle; cpuMulti = o.cpuMulti ?? cpuMulti
        cpuCompressMBps = o.cpuCompressMBps ?? cpuCompressMBps; cpuSustainedRatio = o.cpuSustainedRatio ?? cpuSustainedRatio
        cpuCalcErrors = o.cpuCalcErrors ?? cpuCalcErrors
        memCopyGBps = o.memCopyGBps ?? memCopyGBps; memReadGBps = o.memReadGBps ?? memReadGBps
        memWriteGBps = o.memWriteGBps ?? memWriteGBps; memLatencyNs = o.memLatencyNs ?? memLatencyNs
        diskSeqReadMBps = o.diskSeqReadMBps ?? diskSeqReadMBps; diskSeqWriteMBps = o.diskSeqWriteMBps ?? diskSeqWriteMBps
        disk4KReadIOPS = o.disk4KReadIOPS ?? disk4KReadIOPS; disk4KWriteIOPS = o.disk4KWriteIOPS ?? disk4KWriteIOPS
        diskWriteHoldRatio = o.diskWriteHoldRatio ?? diskWriteHoldRatio
        gpuComputeScore = o.gpuComputeScore ?? gpuComputeScore; gpuRenderFPS = o.gpuRenderFPS ?? gpuRenderFPS
        gpuMemoryGBps = o.gpuMemoryGBps ?? gpuMemoryGBps
    }
}

/// What the Mac is good for at a given general mark.
enum PerformanceClass: String, Codable, CaseIterable, Sendable {
    case basic, everyday, capable, fast, workstation

    /// Lower bound of the class on the 0…10 scale.
    var from: Double {
        switch self { case .basic: return 0; case .everyday: return 4; case .capable: return 5.5; case .fast: return 7; case .workstation: return 8.5 }
    }
    var to: Double {
        switch self { case .basic: return 4; case .everyday: return 5.5; case .capable: return 7; case .fast: return 8.5; case .workstation: return 10 }
    }
    var index: Int { PerformanceClass.allCases.firstIndex(of: self) ?? 0 }

    var title: String {
        switch self {
        case .basic: return L.s("bench.class.basic", "Entry level")
        case .everyday: return L.s("bench.class.everyday", "Standard")
        case .capable: return L.s("bench.class.capable", "Advanced")
        case .fast: return L.s("bench.class.fast", "High performance")
        case .workstation: return L.s("bench.class.workstation", "Workstation")
        }
    }
    var goodFor: String {
        switch self {
        case .basic: return L.s("bench.class.basic.for", "web, e-mail, documents")
        case .everyday: return L.s("bench.class.everyday.for", "office work, video calls")
        case .capable: return L.s("bench.class.capable.for", "multitasking, photo editing")
        case .fast: return L.s("bench.class.fast.for", "video editing, development, games")
        case .workstation: return L.s("bench.class.workstation.for", "3D rendering, AI, large projects")
        }
    }
}

/// A value that cannot be right (a measuring problem, not a slow Mac): shown with "?" and left out of the mark.
struct SuspectValue: Codable, Equatable, Hashable, Sendable {
    var test: BenchTest
    var field: String
    var value: Double
    /// Localization key of the reason.
    var reasonKey: String
}

/// Conditions before and during the test (pre-check tiles, advice, suspect rules). Pure data.
struct PreCheckState: Codable, Equatable, Sendable {
    var hasBattery: Bool = false
    var onBattery: Bool = false
    var lowPowerMode: Bool = false
    /// 0 nominal … 3 critical (ProcessInfo.ThermalState raw value).
    var thermalState: Int = 0
    var freeSpaceBytes: UInt64?
    var neededSpaceBytes: UInt64?
    /// Lowest of the last 5 CPU load readings minus the app's own use, percent.
    var cpuLoadPercent: Double?
    var memoryPressure: MemoryPressure = .normal
    var logicalCores: Int = ProcessInfo.processInfo.activeProcessorCount
    var memoryBytes: UInt64 = 0
    /// Low Power Mode was temporarily turned off / High Power turned on for the test.
    var energyModeRaised: Bool = false
    /// The chosen storage volume is external.
    var storageExternal: Bool = false
    var storageVolumeFull: Bool = false
    /// The processor slowed down from heat during the run.
    var thermalSlowdown: Bool = false
    /// Memory pressure was warning/critical during the memory test.
    var memoryPressureDuringTest: Bool = false

    init() {}
}

enum PreCheckID: String, Codable, CaseIterable, Sendable {
    case power, lowPower, thermal, freeSpace, cpuLoad, memoryPressure
}

/// One pre-check tile: green when fine, amber with what to do.
struct PreCheckTile: Identifiable, Equatable, Sendable {
    var id: PreCheckID
    var ok: Bool
    var titleKey: String
    var hintKey: String
    var args: [String] = []
    /// Lowers the marks when not ok (kept with the run as a "conditions" pill).
    var lowersMarks: Bool { !ok }
}

/// One live step of a running benchmark.
struct BenchStep: Equatable, Sendable {
    enum Phase: String, Codable, Sendable { case preparing, measuring, cooling, cleaning }
    var test: BenchTest?
    var phase: Phase
    /// "Latency", "3D render" (already localised text is avoided: keys).
    var subKey: String
    var subIndex: Int
    var subCount: Int
    /// Live value text (localised at creation time is fine: it changes every 250 ms and is never cached).
    var live: String?
}

/// One finished (or stopped) benchmark run.
struct BenchRun: Codable, Identifiable, Equatable, Sendable {
    var id: UUID
    var date: Date
    var machine: String
    var raw: RawBenchValues
    var marks: [BenchTest: Double]
    var general: Double
    /// Localization keys of the conditions that lowered the marks (pre-check tiles that were amber).
    var notes: [String]
    var duration: Double = 0
    var cancelled: Bool = false
    var suspects: [SuspectValue] = []
    /// Per-test error / skip reason (localization key), the other tests are still reported.
    var testErrors: [BenchTest: String] = [:]
    var tested: [BenchTest] = []
    var maxCPUTemp: Double?
    var maxGPUTemp: Double?
    var thermalSlowdown: Bool?
    /// Highest P-cluster MHz seen / DVFS max, when the processor stayed well below its max.
    var cpuPeakMHz: Double?
    var cpuMaxMHz: Double?
    var volumeName: String?
    var gpuName: String?
    var recordFile: String?
    /// Conditions before and during the run (for the advice lines after a restart). Optional: older records lack it.
    var conditions: PreCheckState?

    init(id: UUID = UUID(), date: Date = Date(), machine: String, raw: RawBenchValues, marks: [BenchTest: Double], general: Double, notes: [String]) {
        self.id = id; self.date = date; self.machine = machine; self.raw = raw; self.marks = marks; self.general = general; self.notes = notes
    }
}
