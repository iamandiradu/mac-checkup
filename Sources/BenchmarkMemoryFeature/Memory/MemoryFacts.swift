import Foundation
import Darwin
import CheckupCore

/// Memory hardware facts. Apple silicon has unified memory inside the chip package: no slots, no modules.
struct MemoryFacts: Equatable, Sendable {
    var totalBytes: UInt64
    var type: String?            // "LPDDR5"
    var manufacturer: String?    // "Micron"
    var chipName: String
    var pageSize: Int
    var swap: SwapUsage?
    var compression: CompressionStats?
    /// Theoretical bandwidth of the chip class, GB/s.
    var bandwidthGBps: Double?

    /// Reads everything except system_profiler (which `load()` adds off the main thread).
    static func readFast() -> MemoryFacts {
        let m = MachineInfo.current
        return MemoryFacts(totalBytes: m.physicalMemoryBytes, type: nil, manufacturer: nil, chipName: m.chipName,
                           pageSize: Sysctl.int("hw.pagesize") ?? Int(vm_kernel_page_size),
                           swap: readSwapStruct(),
                           compression: CompressionStats.read(), bandwidthGBps: bandwidthClass(chip: m.chipName))
    }

    /// Full read including `system_profiler SPMemoryDataType -json` (type and maker). Slow (~0.5 s): call off the main thread.
    static func load() async -> MemoryFacts {
        var f = readFast()
        let r = await CommandRunner.run("/usr/sbin/system_profiler", ["-json", "SPMemoryDataType"], timeout: 20)
        if r.ok, let sp = parseSPMemory(Data(r.stdout.utf8)) {
            f.type = sp.type; f.manufacturer = sp.manufacturer
        }
        return f
    }

    // MARK: Parsers (pure)

    struct SwapUsage: Equatable, Sendable {
        var totalBytes: UInt64
        var usedBytes: UInt64
        var freeBytes: UInt64
        var encrypted: Bool
    }

    /// Parses `sysctl vm.swapusage` text: "total = 4096.00M  used = 2641.44M  free = 1454.56M  (encrypted)".
    static func parseSwapUsage(_ text: String) -> SwapUsage? {
        func value(_ name: String) -> UInt64? {
            guard let r = text.range(of: name + " = ") else { return nil }
            let rest = text[r.upperBound...]
            let token = rest.prefix { !$0.isWhitespace }
            guard let unit = token.last, let num = Double(token.dropLast()) else { return nil }
            let mult: Double
            switch unit {
            case "K": mult = 1024
            case "M": mult = 1024 * 1024
            case "G": mult = 1024 * 1024 * 1024
            case "T": mult = 1024 * 1024 * 1024 * 1024
            default: return nil
            }
            return UInt64(num * mult)
        }
        guard let t = value("total"), let u = value("used"), let f = value("free") else { return nil }
        return SwapUsage(totalBytes: t, usedBytes: u, freeBytes: f, encrypted: text.contains("encrypted"))
    }

    private static func readSwapStruct() -> SwapUsage? {
        var swap = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        guard sysctlbyname("vm.swapusage", &swap, &size, nil, 0) == 0 else { return nil }
        return SwapUsage(totalBytes: swap.xsu_total, usedBytes: swap.xsu_used, freeBytes: swap.xsu_avail, encrypted: swap.xsu_encrypted != 0)
    }

    struct SPMemory: Equatable { var type: String?; var manufacturer: String?; var size: String? }

    /// Parses `system_profiler -json SPMemoryDataType` (Apple silicon: one entry with dimm_type, dimm_manufacturer).
    static func parseSPMemory(_ data: Data) -> SPMemory? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = obj["SPMemoryDataType"] as? [[String: Any]], let first = list.first else { return nil }
        func clean(_ v: Any?) -> String? {
            guard let s = v as? String, !s.isEmpty, !s.lowercased().hasPrefix("empty"), s != "Unknown" else { return nil }
            return s
        }
        var sp = SPMemory(type: clean(first["dimm_type"]), manufacturer: clean(first["dimm_manufacturer"]), size: clean(first["SPMemoryDataType"]))
        // Intel-era layout: nested _items per bank (not expected on Apple silicon, kept tolerant)
        if sp.type == nil, let items = first["_items"] as? [[String: Any]], let i = items.first {
            sp.type = clean(i["dimm_type"]); sp.manufacturer = clean(i["dimm_manufacturer"]); sp.size = clean(i["dimm_size"])
        }
        return sp
    }

    /// Theoretical memory bandwidth of the chip class (GB/s), from Apple's published figures.
    /// Ultra and Max variants with a cut-down GPU share the same memory bus as their family's figure below.
    static func bandwidthClass(chip: String) -> Double? {
        let c = chip.lowercased()
        guard c.contains("apple m") else { return nil }
        let gen: Int? = ["m5": 5, "m4": 4, "m3": 3, "m2": 2, "m1": 1].first { c.contains($0.key) }?.value
        guard let gen else { return nil }
        let tier = c.contains("ultra") ? "ultra" : c.contains("max") ? "max" : c.contains("pro") ? "pro" : "base"
        let table: [Int: [String: Double]] = [
            1: ["base": 68, "pro": 200, "max": 400, "ultra": 800],
            2: ["base": 100, "pro": 200, "max": 400, "ultra": 800],
            3: ["base": 100, "pro": 150, "max": 400, "ultra": 819],
            4: ["base": 120, "pro": 273, "max": 546],
            5: ["base": 153],
        ]
        return table[gen]?[tier]
    }

    /// Typical pointer-chasing latency range (ns) on Apple silicon unified memory.
    static func typicalLatency(type: String?) -> ClosedRange<Double> {
        switch type?.uppercased() {
        case "LPDDR4X": return 90...130
        case "LPDDR5X": return 85...125
        default: return 85...130
        }
    }
}

/// Memory compressor figures from host_statistics64.
struct CompressionStats: Equatable, Sendable {
    /// Pages the compressor holds (compressed size).
    var compressedPages: UInt64
    /// Pages of data that went in (uncompressed size).
    var uncompressedPages: UInt64
    /// Free + inactive + purgeable + speculative pages: what a test can claim without pushing others out.
    var availablePages: UInt64
    var pageSize: UInt64

    var ratio: Double? { compressedPages > 0 ? Double(uncompressedPages) / Double(compressedPages) : nil }
    var availableBytes: UInt64 { availablePages * pageSize }

    static func read() -> CompressionStats? {
        var stats = vm_statistics64()
        var size = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
        let kr = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(size)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &size) }
        }
        guard kr == KERN_SUCCESS else { return nil }
        let avail = UInt64(stats.free_count) + UInt64(stats.inactive_count) + UInt64(stats.purgeable_count) + UInt64(stats.speculative_count)
        return CompressionStats(compressedPages: UInt64(stats.compressor_page_count), uncompressedPages: stats.total_uncompressed_pages_in_compressor,
                                availablePages: avail, pageSize: UInt64(vm_kernel_page_size))
    }
}
