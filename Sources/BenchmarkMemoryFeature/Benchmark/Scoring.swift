import Foundation
import CheckupCore

/// Raw values → 0–10 marks, general mark, performance class, advice and suspect-value detection.
/// A port of SMD Win's BenchmarkScore: `mark = 6 + log(value / reference) / log(step)`, clamped to 1…10 and
/// rounded to one decimal. The reference ("6") stays a decent desktop PC of about 2018 so a mark keeps its meaning;
/// steps were widened where Apple silicon would otherwise sit at the top of the scale for every model.
/// The marks are first estimates and are not comparable with SMD Win marks.
enum Scoring {
    static let minMark = 1.0, maxMark = 10.0

    struct Scale: Equatable, Sendable {
        var reference: Double
        var step: Double
        var lowerIsBetter = false
    }

    // processor value: one Intel i5-4570 core = 1.0 (Mandelbrot work ÷ 4e8 and FFT ÷ 5500, geometric mean)
    static let cpuSingle = Scale(reference: 1.6, step: 1.32)
    static let cpuMulti = Scale(reference: 7.9, step: 1.5)
    // zlib (Compression framework) is about twice as fast as .NET's Deflate "optimal" on the same core
    static let cpuCompress = Scale(reference: 300, step: 1.5)              // MB/s, all cores
    static let memBandwidth = Scale(reference: 20, step: 1.7)              // GB/s read (unified memory reaches 60–800)
    static let memLatency = Scale(reference: 95, step: 1.3, lowerIsBetter: true)   // ns
    static let diskSeqRead = Scale(reference: 650, step: 1.67)             // MB/s
    static let diskSeqWrite = Scale(reference: 500, step: 1.67)            // MB/s
    static let disk4KRead = Scale(reference: 80, step: 2.0)                // MB/s, one request at a time
    static let gpuRender = Scale(reference: 100, step: 2.2)                // frames/s
    static let gpuCompute = Scale(reference: 4000, step: 2.2)              // GFLOPS
    static let gpuMemory = Scale(reference: 160, step: 1.57)               // GB/s

    /// Field → scale for each component, in display order. The processor's main test is "all cores".
    static func fields(_ test: BenchTest) -> [(field: String, scale: Scale)] {
        switch test {
        case .processor: return [("cpuSingle", cpuSingle), ("cpuMulti", cpuMulti), ("cpuCompressMBps", cpuCompress)]
        case .memory: return [("memReadGBps", memBandwidth), ("memLatencyNs", memLatency)]
        case .storage: return [("diskSeqReadMBps", diskSeqRead), ("diskSeqWriteMBps", diskSeqWrite), ("disk4KReadIOPS", disk4KRead)]
        case .graphics: return [("gpuRenderFPS", gpuRender), ("gpuComputeScore", gpuCompute), ("gpuMemoryGBps", gpuMemory)]
        }
    }

    /// The mark of one value (1…10, one decimal); nil when missing or not valid.
    static func mark(_ value: Double?, _ s: Scale) -> Double? {
        guard let value, value.isFinite, value > 0 else { return nil }
        let ratio = s.lowerIsBetter ? s.reference / value : value / s.reference
        let m = 6 + log(ratio) / log(s.step)
        return round1(min(maxMark, max(minMark, m)))
    }

    /// Value used for a field's mark (4K is scored in MB/s, memory bandwidth falls back to the copy speed).
    static func scoredValue(_ field: String, raw: RawBenchValues) -> Double? {
        switch field {
        case "disk4KReadIOPS": return raw.disk4KReadMBps
        case "memReadGBps": return raw.memBandwidthGBps
        default: return raw.value(field)
        }
    }

    /// Marks of each test of a component, nil where not measured.
    static func subMarks(_ test: BenchTest, raw: RawBenchValues) -> [(field: String, mark: Double?)] {
        fields(test).map { ($0.field, mark(scoredValue($0.field, raw: raw), $0.scale)) }
    }

    /// Component mark = mean of its tests' marks (0…10 bounds; nil when nothing was measured).
    static func mark(_ test: BenchTest, raw: RawBenchValues) -> Double? {
        mean(subMarks(test, raw: raw).map(\.mark))
    }

    /// General mark: each measured component weighs the same; missing components are left out and the others reweighted.
    static func general(_ marks: [BenchTest: Double]) -> Double {
        mean(BenchTest.allCases.map { marks[$0] }) ?? 0
    }

    static func mean(_ values: [Double?]) -> Double? {
        let ok = values.compactMap { $0 }
        guard !ok.isEmpty else { return nil }
        return round1(ok.reduce(0, +) / Double(ok.count))
    }

    static func round1(_ v: Double) -> Double { (v * 10).rounded() / 10 }

    static func performanceClass(_ general: Double) -> PerformanceClass {
        PerformanceClass.allCases.first { general < $0.to } ?? .workstation
    }

    /// Where the mark sits on the class bar (0…1): each class takes the same width.
    static func classPosition(_ mark: Double) -> Double {
        let c = performanceClass(mark)
        let inside = min(1, max(0, (mark - c.from) / (c.to - c.from)))
        return (Double(c.index) + inside) / Double(PerformanceClass.allCases.count)
    }

    /// Continuous red → green colour of a mark (SMD Win stops), as "#RRGGBB".
    static func scaleColorHex(_ mark: Double) -> String {
        let stops: [(Double, Double, Double, Double)] = [(0, 220, 38, 38), (2.5, 249, 115, 22), (4.7, 234, 179, 8), (6.8, 132, 204, 22), (10, 22, 163, 74)]
        let m = min(10, max(0, mark))
        for i in 1..<stops.count where m <= stops[i].0 {
            let a = stops[i - 1], z = stops[i]
            let f = (m - a.0) / (z.0 - a.0)
            let r = Int(a.1 + (z.1 - a.1) * f), g = Int(a.2 + (z.2 - a.2) * f), b = Int(a.3 + (z.3 - a.3) * f)
            return String(format: "#%02X%02X%02X", r, g, b)
        }
        return "#16A34A"
    }

    // MARK: Suspect values

    /// Values that cannot be right on Apple silicon (conservative, only clear cases).
    static func suspects(raw: RawBenchValues, context: PreCheckState) -> [SuspectValue] {
        var list: [SuspectValue] = []
        func flag(_ test: BenchTest, _ field: String, _ bad: Bool, _ key: String) {
            if bad, let v = raw.value(field) { list.append(SuspectValue(test: test, field: field, value: v, reasonKey: key)) }
        }
        if context.logicalCores > 1, let s = raw.cpuSingle, let m = raw.cpuMulti, s > 0, m > 0 {
            flag(.processor, "cpuMulti", m < s * 0.9, "bench.suspect.multiBelowSingle")
        }
        // unified memory on any Apple silicon chip reads well above 30 GB/s
        if let bw = raw.memReadGBps { flag(.memory, "memReadGBps", bw > 0 && bw < 5, "bench.suspect.memSlow") }
        if let lat = raw.memLatencyNs { flag(.memory, "memLatencyNs", lat > 400, "bench.suspect.latencyHigh") }
        if let r = raw.diskSeqReadMBps { flag(.storage, "diskSeqReadMBps", r > 0 && r < 3, "bench.suspect.diskSlow") }
        if let mem = raw.gpuMemoryGBps { flag(.graphics, "gpuMemoryGBps", mem > 0 && mem < 5, "bench.suspect.gpuMemSlow") }
        if let gf = raw.gpuComputeScore, let fps = raw.gpuRenderFPS, gf > 0, fps > 0 {
            flag(.graphics, "gpuComputeScore", gf > fps * 400, "bench.suspect.computeVsRender")
            flag(.graphics, "gpuRenderFPS", fps < 1 && gf > 200, "bench.suspect.renderVsCompute")
        }
        return list
    }

    /// Marks with suspect values left out.
    static func marks(raw: RawBenchValues, suspects: [SuspectValue], tests: [BenchTest]) -> [BenchTest: Double] {
        let clean = raw.removing(Set(suspects.map(\.field)))
        var out: [BenchTest: Double] = [:]
        for t in tests { if let m = mark(t, raw: clean) { out[t] = m } }
        return out
    }

    // MARK: Advice

    /// Localization keys of the advice lines (one per component at most, only when useful).
    static func advice(marks: [BenchTest: Double], context: PreCheckState) -> [String] {
        let byTest = adviceByTest(marks: marks, raw: RawBenchValues(), context: context)
        return BenchTest.runOrder.compactMap { byTest[$0] }
    }

    static func adviceByTest(marks: [BenchTest: Double], raw: RawBenchValues, context: PreCheckState) -> [BenchTest: String] {
        var out: [BenchTest: String] = [:]
        if let m = marks[.processor] {
            if context.lowPowerMode && !context.energyModeRaised { out[.processor] = "bench.advice.cpu.lowPower" }
            else if context.onBattery && m < 4 { out[.processor] = "bench.advice.cpu.battery" }
            else if let keep = raw.cpuSustainedRatio, keep < 0.8 { out[.processor] = "bench.advice.cpu.slowsUnderLoad" }
            else if context.thermalSlowdown { out[.processor] = "bench.advice.cpu.slowsUnderLoad" }
            else if m < 3 { out[.processor] = "bench.advice.cpu.limit" }
        }
        if marks[.memory] != nil || context.memoryPressureDuringTest {
            let gb = Double(context.memoryBytes) / 1_073_741_824
            if context.memoryBytes > 0 && gb < 8.5 { out[.memory] = "bench.advice.mem.small" }
            else if context.memoryPressureDuringTest { out[.memory] = "bench.advice.mem.pressure" }
        }
        if let m = marks[.storage] {
            let writeMark = mark(raw.diskSeqWriteMBps, diskSeqWrite)
            if m < 4 && context.storageExternal { out[.storage] = "bench.advice.disk.externalSlow" }
            else if m < 4 { out[.storage] = context.storageVolumeFull ? "bench.advice.disk.internalFull" : "bench.advice.disk.internalSlow" }
            else if (raw.diskWriteHoldRatio ?? 1) < 0.5 || (writeMark ?? 10) < 3.5 { out[.storage] = "bench.advice.disk.writeSlows" }
        }
        if let m = marks[.graphics], m < 3.5 { out[.graphics] = "bench.advice.gpu.weak" }
        return out
    }

    // MARK: Thermal slowdown

    struct CPUSample: Equatable, Sendable {
        var mhz: Double?
        var maxMHz: Double?
        var celsius: Double?
        var thermalPressure: Int = 0
    }

    /// "The processor slowed down from heat": the clock dropped below 80 % of its maximum while the die was at or above
    /// 95 °C, or the average speed under load stayed under 85 % of the maximum with the die at 90 °C or more, or macOS
    /// reported serious thermal pressure. (SMD Win used 85 / 80 °C; Apple silicon runs hotter by design.)
    static func thermalSlowdown(_ samples: [CPUSample]) -> Bool {
        if samples.contains(where: { $0.thermalPressure >= 2 }) { return true }
        let loaded = samples.filter { ($0.mhz ?? 0) > 0 && ($0.maxMHz ?? 0) > 0 }
        guard !loaded.isEmpty else { return false }
        if loaded.contains(where: { $0.mhz! < 0.8 * $0.maxMHz! && ($0.celsius ?? 0) >= 95 }) { return true }
        let avgRatio = loaded.map { $0.mhz! / $0.maxMHz! }.reduce(0, +) / Double(loaded.count)
        let hottest = loaded.compactMap(\.celsius).max() ?? 0
        return avgRatio < 0.85 && hottest >= 90
    }

    // MARK: Units

    static func unit(_ field: String) -> String {
        switch field {
        case "cpuSingle", "cpuMulti": return L.s("bench.unit.points", "points")
        case "cpuCompressMBps", "diskSeqReadMBps", "diskSeqWriteMBps", "disk4KReadIOPS": return "MB/s"
        case "memReadGBps", "memCopyGBps", "gpuMemoryGBps": return "GB/s"
        case "memLatencyNs": return "ns"
        case "gpuRenderFPS": return L.s("bench.unit.fps", "frames/s")
        case "gpuComputeScore": return "GFLOPS"
        default: return ""
        }
    }

    static func fieldTitle(_ field: String) -> String {
        switch field {
        case "cpuSingle": return L.s("bench.field.cpuSingle", "One core")
        case "cpuMulti": return L.s("bench.field.cpuMulti", "All cores")
        case "cpuCompressMBps": return L.s("bench.field.compress", "Compression")
        case "memReadGBps", "memCopyGBps": return L.s("bench.field.bandwidth", "Read speed")
        case "memLatencyNs": return L.s("bench.field.latency", "Latency")
        case "diskSeqReadMBps": return L.s("bench.field.seqRead", "Sequential read")
        case "diskSeqWriteMBps": return L.s("bench.field.seqWrite", "Sequential write")
        case "disk4KReadIOPS": return L.s("bench.field.rand4k", "4K random read")
        case "gpuRenderFPS": return L.s("bench.field.render", "3D render")
        case "gpuComputeScore": return L.s("bench.field.compute", "Compute")
        case "gpuMemoryGBps": return L.s("bench.field.gpuMemory", "Graphics memory")
        default: return field
        }
    }

    /// Display text of a field's value in its scored unit (4K shown in MB/s). Invariant decimals.
    static func valueText(_ field: String, raw: RawBenchValues) -> String? {
        guard let v = scoredValue(field, raw: raw) else { return nil }
        let decimals: Int
        switch field {
        case "cpuSingle", "cpuMulti": decimals = 2
        case "memReadGBps", "memCopyGBps", "gpuMemoryGBps", "disk4KReadIOPS": decimals = 1
        default: decimals = 0
        }
        return Format.number(v, decimals: decimals) + " " + unit(field)
    }
}
