import Foundation
import IOKit
import Darwin

/// Public-API readers (safe mode uses only these): CPU load, memory, network and disk counters.
public final class HostStats {
    private var previousTicks: [[UInt32]] = []
    private var previousNet: (rx: UInt64, tx: UInt64, time: TimeInterval)?
    private var previousDisk: (read: UInt64, write: UInt64, time: TimeInterval)?
    private var previousVM: (pageins: UInt64, swapins: UInt64, time: TimeInterval)?

    public init() {}

    /// Forget rate baselines (after wake from sleep) so the next read does not show a false spike or zero.
    public func resetBaselines() {
        previousTicks = []; previousNet = nil; previousDisk = nil; previousVM = nil
    }

    // MARK: CPU

    /// Per-core load in percent since the previous call (empty on the first call).
    public func cpuLoadPerCore() -> [Double] {
        var count: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        guard host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &count, &info, &infoCount) == KERN_SUCCESS,
              let info else { return [] }
        defer { vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), vm_size_t(infoCount) * vm_size_t(MemoryLayout<integer_t>.stride)) }
        var ticks: [[UInt32]] = []
        for i in 0..<Int(count) {
            let base = i * Int(CPU_STATE_MAX)
            ticks.append((0..<Int(CPU_STATE_MAX)).map { UInt32(bitPattern: info[base + $0]) })
        }
        defer { previousTicks = ticks }
        guard previousTicks.count == ticks.count else { return [] }
        return zip(ticks, previousTicks).map { HostStats.load(current: $0, previous: $1) }
    }

    /// Pure: load % from two tick arrays [user, system, idle, nice] (wrap-safe).
    public static func load(current: [UInt32], previous: [UInt32]) -> Double {
        guard current.count == 4, previous.count == 4 else { return 0 }
        let d = (0..<4).map { Double(current[$0] &- previous[$0]) }
        let total = d.reduce(0, +)
        guard total > 0 else { return 0 }
        return min(100, max(0, (total - d[Int(CPU_STATE_IDLE)]) / total * 100))
    }

    /// Splits per-core load into (efficiency average, performance average). Efficiency cores come first
    /// in the logical CPU order on Apple silicon.
    public static func clusterLoads(perCore: [Double], efficiencyCores: Int) -> (e: Double?, p: Double?) {
        guard !perCore.isEmpty else { return (nil, nil) }
        let e = Array(perCore.prefix(max(0, efficiencyCores)))
        let p = Array(perCore.dropFirst(max(0, efficiencyCores)))
        func avg(_ a: [Double]) -> Double? { a.isEmpty ? nil : a.reduce(0, +) / Double(a.count) }
        return (avg(e), avg(p))
    }

    // MARK: Memory

    public func memory() -> MemoryStats {
        var m = MemoryStats()
        m.totalBytes = MachineInfo.current.physicalMemoryBytes
        var stats = vm_statistics64()
        var size = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
        let kr = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(size)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &size) }
        }
        let page = UInt64(vm_kernel_page_size)
        if kr == KERN_SUCCESS {
            let app = UInt64(stats.internal_page_count) &- UInt64(stats.purgeable_count)
            m.appBytes = (UInt64(stats.internal_page_count) >= UInt64(stats.purgeable_count) ? app : 0) * page
            m.wiredBytes = UInt64(stats.wire_count) * page
            m.compressedBytes = UInt64(stats.compressor_page_count) * page
            m.cachedBytes = (UInt64(stats.external_page_count) + UInt64(stats.purgeable_count)) * page
            m.freeBytes = UInt64(stats.free_count) * page
            m.usedBytes = min(m.totalBytes, m.appBytes + m.wiredBytes + m.compressedBytes)
            let now = ProcessInfo.processInfo.systemUptime
            if let prev = previousVM, now > prev.time {
                let dt = now - prev.time
                m.pageInsPerSecond = Double(stats.pageins &- prev.pageins) / dt
                m.swapInsPerSecond = Double(stats.swapins &- prev.swapins) / dt
            }
            previousVM = (stats.pageins, stats.swapins, now)
        }
        var swap = xsw_usage()
        var swapSize = MemoryLayout<xsw_usage>.size
        if sysctlbyname("vm.swapusage", &swap, &swapSize, nil, 0) == 0 {
            m.swapUsedBytes = swap.xsu_used
            m.swapTotalBytes = swap.xsu_total
        }
        if let level = Sysctl.int("kern.memorystatus_vm_pressure_level"), let p = MemoryPressure(rawValue: level) {
            m.pressure = p
        }
        return m
    }

    // MARK: Network (all physical interfaces)

    /// Interfaces excluded from the physical total.
    public static func isVirtualInterface(_ name: String) -> Bool {
        ["lo", "utun", "awdl", "llw", "anpi", "ap", "bridge", "vmnet", "gif", "stf", "ipsec", "ppp", "vmenet"].contains { name.hasPrefix($0) }
    }

    /// (download, upload) bytes per second since the previous call.
    public func networkRates() -> (down: Double, up: Double) {
        var rx: UInt64 = 0, tx: UInt64 = 0
        var addrs: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&addrs) == 0, let first = addrs else { return (0, 0) }
        defer { freeifaddrs(addrs) }
        var p: UnsafeMutablePointer<ifaddrs>? = first
        while let cur = p {
            defer { p = cur.pointee.ifa_next }
            guard let sa = cur.pointee.ifa_addr, sa.pointee.sa_family == UInt8(AF_LINK), let data = cur.pointee.ifa_data else { continue }
            let name = String(cString: cur.pointee.ifa_name)
            if HostStats.isVirtualInterface(name) { continue }
            let d = data.assumingMemoryBound(to: if_data.self).pointee
            rx += UInt64(d.ifi_ibytes); tx += UInt64(d.ifi_obytes)
        }
        let now = ProcessInfo.processInfo.systemUptime
        defer { previousNet = (rx, tx, now) }
        guard let prev = previousNet, now > prev.time else { return (0, 0) }
        let dt = now - prev.time
        // if_data counters are 32-bit per interface: a rollback is treated as zero delta.
        let dr = rx >= prev.rx ? Double(rx - prev.rx) : 0
        let du = tx >= prev.tx ? Double(tx - prev.tx) : 0
        return (dr / dt, du / dt)
    }

    // MARK: Disk (sum of all block storage drivers)

    public func diskRates() -> (read: Double, write: Double) {
        var read: UInt64 = 0, write: UInt64 = 0
        for props in IORegistry.allProperties(className: "IOBlockStorageDriver") {
            guard let s = props["Statistics"] as? [String: Any] else { continue }
            read += (s["Bytes (Read)"] as? NSNumber)?.uint64Value ?? 0
            write += (s["Bytes (Write)"] as? NSNumber)?.uint64Value ?? 0
        }
        let now = ProcessInfo.processInfo.systemUptime
        defer { previousDisk = (read, write, now) }
        guard let prev = previousDisk, now > prev.time else { return (0, 0) }
        let dt = now - prev.time
        return (read >= prev.read ? Double(read - prev.read) / dt : 0, write >= prev.write ? Double(write - prev.write) / dt : 0)
    }

    // MARK: GPU (IOAccelerator PerformanceStatistics)

    public func gpuStats() -> (utilization: Double?, memoryBytes: UInt64?) {
        for props in IORegistry.allProperties(className: "IOAccelerator") {
            guard let perf = props["PerformanceStatistics"] as? [String: Any] else { continue }
            let util = (perf["Device Utilization %"] as? NSNumber)?.doubleValue
            let mem = (perf["In use system memory"] as? NSNumber)?.uint64Value
            if util != nil || mem != nil { return (util, mem) }
        }
        return (nil, nil)
    }
}

/// AppleSmartBattery reader (nil on desktop Macs).
public enum BatteryReader {
    public static func read() -> BatteryState? {
        guard let p = IORegistry.properties(className: "AppleSmartBattery") else { return nil }
        return parse(p)
    }

    /// Pure parser of the AppleSmartBattery property dictionary (unit-tested).
    public static func parse(_ p: [String: Any]) -> BatteryState? {
        func num(_ k: String) -> Double? { (p[k] as? NSNumber)?.doubleValue }
        guard let current = num("CurrentCapacity"), let maxCap = num("MaxCapacity"), maxCap > 0 else { return nil }
        var s = BatteryState(percent: min(100, current / maxCap * 100),
                             isCharging: (p["IsCharging"] as? Bool) ?? false,
                             externalConnected: (p["ExternalConnected"] as? Bool) ?? false,
                             fullyCharged: (p["FullyCharged"] as? Bool) ?? false)
        if let mv = num("Voltage"), mv > 0 {
            s.voltage = mv / 1000
            // Amperage is a signed 64-bit value stored unsigned: reinterpret.
            if let raw = p["Amperage"] as? NSNumber {
                let ma = Double(raw.int64Value)
                s.watts = ma / 1000 * mv / 1000
            }
        }
        s.cycleCount = num("CycleCount").map(Int.init)
        s.designCycleCount = num("DesignCycleCount9C").map(Int.init)
        if let raw = num("AppleRawMaxCapacity") ?? num("NominalChargeCapacity"), let design = num("DesignCapacity"), design > 0 {
            s.healthPercent = min(100, raw / design * 100)
        }
        if let t = num("Temperature"), t > 0 { s.temperatureCelsius = t / 100 }
        if let t = num("TimeRemaining"), t > 0, t < 65535 { s.minutesRemaining = Int(t) }
        if let adapter = p["AdapterDetails"] as? [String: Any] {
            s.adapterWatts = (adapter["Watts"] as? NSNumber)?.intValue
            s.adapterName = adapter["Name"] as? String
        }
        return s
    }
}
