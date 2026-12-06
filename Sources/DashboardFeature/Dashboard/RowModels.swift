import Foundation
import CheckupCore

// MARK: - View-model types

/// Coloured state word of a row ("Idle", "Normal", "Hot"…).
struct RowStatus: Equatable {
    var severity: Severity
    var text: String
}

/// Time window of the Dashboard charts (seconds). Applies to the Dashboard only.
enum DashboardWindow: Int, CaseIterable, Codable {
    case s60 = 60, m5 = 300, m15 = 900, m60 = 3600

    var title: String {
        switch self {
        case .s60: L.s("dash.window.1m", "Last 1 min")
        case .m5: L.s("dash.window.5m", "Last 5 min")
        case .m15: L.s("dash.window.15m", "Last 15 min")
        case .m60: L.s("dash.window.60m", "Last 60 min")
        }
    }
    var short: String {
        switch self {
        case .s60: "1m"
        case .m5: "5m"
        case .m15: "15m"
        case .m60: "60m"
        }
    }
}

/// Which component a row shows. Also decides where a click navigates.
enum RowKind: String, CaseIterable, Codable {
    case cpu, gpu, memory, storage, network, battery

    var page: PageID {
        switch self {
        case .cpu, .gpu: .thermal
        case .memory: .memory
        case .storage: .storage
        case .network: .network
        case .battery: .power
        }
    }
    /// Deep-link target of the page (nil = page default).
    var target: String? {
        switch self {
        case .cpu, .gpu: "sensors"
        case .storage: "overview"
        case .network: "overview"
        case .battery: "battery"
        case .memory: nil
        }
    }
    var symbol: String {
        switch self {
        case .cpu: "cpu"
        case .gpu: "square.stack.3d.up"
        case .memory: "memorychip"
        case .storage: "internaldrive"
        case .network: "network"
        case .battery: "battery.75percent"
        }
    }
    var title: String {
        switch self {
        case .cpu: L.s("dash.row.cpu", "Processor")
        case .gpu: L.s("dash.row.gpu", "Graphics")
        case .memory: L.s("dash.row.memory", "Memory")
        case .storage: L.s("dash.row.storage", "Storage")
        case .network: L.s("dash.row.network", "Network")
        case .battery: L.s("dash.row.battery", "Battery")
        }
    }
}

/// One line of the DETAILS column. Lines whose value cannot be read are not created.
struct RowDetail: Equatable, Identifiable {
    var label: String
    var value: String
    var severity: Severity? = nil
    /// 0…1 usage bar drawn under the line (volume space use).
    var usage: Double? = nil
    /// 0…4 Wi-Fi signal bars drawn beside the value.
    var signalBars: Int? = nil
    var id: String { label }
}

/// One footer cell. The footer always keeps its four cells; an unreadable value shows "—".
struct RowFooterCell: Equatable, Identifiable {
    var label: String
    var value: String?
    var id: String { label }
    var display: String { value ?? "—" }
}

/// What the history chart of a row draws.
enum RowChart: Equatable {
    /// One metric; `temperature` uses the steady temperature scale.
    case metric(MetricKey, temperature: Bool)
    /// Percent metric with a fixed 0…100 scale.
    case percent(MetricKey)
    /// Sum of two rate metrics (disk read + write).
    case sum(MetricKey, MetricKey)
    /// Two rate lines (download, upload) on one auto-scaled axis with a 1 MB/s floor.
    case pair(MetricKey, MetricKey)
}

/// Everything one Dashboard row shows. Built by the pure `RowModels` functions.
struct ComponentRowModel: Equatable {
    var kind: RowKind
    /// 0…1 for the dial.
    var dialFraction: Double
    var dialLabel: String
    var dialSeverity: Severity?
    var bigValue: String
    var bigCaption: String?
    var status: RowStatus
    /// Severity that drives the delayed alert outline (warning/critical sources only).
    var alertSeverity: Severity
    /// Short badge beside the title ("Slowed down by heat").
    var badge: String?
    var details: [RowDetail]
    var footer: [RowFooterCell]
    var chart: RowChart
}

typealias CPURowModel = ComponentRowModel
typealias GPURowModel = ComponentRowModel
typealias MemoryRowModel = ComponentRowModel
typealias StorageRowModel = ComponentRowModel
typealias NetworkRowModel = ComponentRowModel
typealias BatteryRowModel = ComponentRowModel

/// App row of the activity card / top apps (built from core `ProcessGroup`).
struct AppUsage: Equatable, Codable, Identifiable {
    var name: String
    var cpuPercent: Double
    var footprintBytes: UInt64
    var processCount: Int
    var id: String { name }

    init(name: String, cpuPercent: Double, footprintBytes: UInt64, processCount: Int = 1) {
        self.name = name; self.cpuPercent = cpuPercent; self.footprintBytes = footprintBytes; self.processCount = processCount
    }
    init(_ g: ProcessGroup) {
        self.init(name: g.name, cpuPercent: g.cpuPercent, footprintBytes: g.footprintBytes, processCount: g.pids.count)
    }
}

/// Space use of one mounted volume.
struct VolumeUsage: Equatable, Codable, Identifiable {
    var name: String
    var path: String
    var totalBytes: UInt64
    var availableBytes: UInt64
    var isInternal: Bool
    var isBoot: Bool
    var id: String { path }
    var usedBytes: UInt64 { totalBytes > availableBytes ? totalBytes - availableBytes : 0 }
    var usedPercent: Double { totalBytes == 0 ? 0 : Double(usedBytes) / Double(totalBytes) * 100 }
}

/// Active network link facts (slow facts, refreshed every few seconds).
struct LinkFacts: Equatable, Codable {
    enum Kind: String, Codable { case wifi, ethernet, thunderbolt, cellular, other }
    var interface: String          // "en0"
    var kind: Kind
    var displayName: String?       // "Wi-Fi", "Thunderbolt Ethernet"
    var ipv4: String?
    var router: String?
    var dns: [String]
    var mac: String?
    var rssi: Int?
    var ssid: String?
    var connected: Bool
}

/// GPU / display facts (slow facts).
struct GPUFacts: Equatable, Codable {
    var deviceName: String?        // Metal device name, "Apple M4 Pro"
    var coreCount: Int?
    var allocatedBytes: UInt64?    // Metal currentAllocatedSize of this process (not shown)
    var displayName: String?
    var resolution: String?        // "3024 × 1964"
    var refreshHz: Int?
    var osBuild: String?
}

// MARK: - Pure row builders

enum RowModels {
    /// Status word thresholds (SMD Win StatusRules): disk warn 85 % / crit 95 %.
    static let diskWarnPercent = 85.0, diskCritPercent = 95.0
    /// Wi-Fi quality below this (%) is shown in the warning colour.
    static let weakSignalPercent = 30.0
    /// Network chart floor: 1 MB/s.
    static let networkFloor = 1_048_576.0

    // MARK: CPU

    static func cpu(_ s: SensorSnapshot, limits: ThermalLimits, topProcess: String?) -> CPURowModel {
        let tempSev = s.cpuTemp.map { limits.severity(for: $0) } ?? .ok
        let thermalSev: Severity = s.thermalPressure == .critical ? .critical : (s.thermalPressure == .serious ? .warning : .ok)
        let sev = max(tempSev, thermalSev)
        let status = computeStatus(load: s.cpuLoad, severity: sev, throttled: s.thermalPressure.rawValue >= ThermalPressure.serious.rawValue)

        var details: [RowDetail] = []
        details.append(RowDetail(label: L.s("dash.cpu.load", "Load"), value: Format.percent(s.cpuLoad)))
        if let p = s.pClusterLoad {
            var v = Format.percent(p)
            if let c = s.cluster(.performance), c.mhz > 0 { v += " · " + Format.frequency(mhz: c.mhz) }
            details.append(RowDetail(label: L.s("dash.cpu.pcores", "Performance cores"), value: v))
        }
        if let e = s.eClusterLoad {
            var v = Format.percent(e)
            if let c = s.cluster(.efficiency), c.mhz > 0 { v += " · " + Format.frequency(mhz: c.mhz) }
            details.append(RowDetail(label: L.s("dash.cpu.ecores", "Efficiency cores"), value: v))
        }
        if let w = s.cpuPower { details.append(RowDetail(label: L.s("dash.cpu.power", "Power"), value: Format.watts(w))) }
        if let t = s.cpuTemp {
            details.append(RowDetail(label: L.s("dash.cpu.hottest", "Hottest sensor"), value: Format.temperature(t), severity: tempSev >= .warning ? tempSev : nil))
        }
        if s.thermalPressure != .nominal {
            details.append(RowDetail(label: L.s("dash.cpu.thermal", "Thermal state"), value: thermalText(s.thermalPressure), severity: s.thermalPressure.severity))
        }
        if let topProcess { details.append(RowDetail(label: L.s("dash.cpu.top", "Top process"), value: topProcess)) }

        let clock = s.cluster(.performance).flatMap { $0.mhz > 0 ? Format.frequency(mhz: $0.mhz) : nil }
        let footer = [
            RowFooterCell(label: L.s("dash.cpu.clock", "Clock"), value: clock),
            RowFooterCell(label: L.s("dash.cpu.power", "Power"), value: s.cpuPower.map(Format.watts)),
            RowFooterCell(label: L.s("dash.cpu.hottest", "Hottest sensor"), value: s.cpuTemp.map { Format.temperature($0) }),
            RowFooterCell(label: L.s("dash.cpu.top", "Top process"), value: topProcess),
        ]
        return ComponentRowModel(
            kind: .cpu, dialFraction: s.cpuLoad / 100, dialLabel: Format.percent(s.cpuLoad), dialSeverity: nil,
            bigValue: s.cpuTemp.map { Format.temperature($0) } ?? Format.percent(s.cpuLoad),
            bigCaption: s.cpuTemp != nil ? L.s("dash.caption.temperature", "temperature") : L.s("dash.caption.load", "load"),
            status: status, alertSeverity: sev,
            badge: s.thermalPressure.rawValue >= ThermalPressure.serious.rawValue ? L.s("dash.badge.throttled", "Slowed down by heat") : nil,
            details: details, footer: footer,
            chart: s.cpuTemp != nil ? .metric(.cpuTemp, temperature: true) : .percent(.cpuLoad))
    }

    // MARK: GPU

    static func gpu(_ s: SensorSnapshot, limits: ThermalLimits, facts: GPUFacts?) -> GPURowModel {
        let load = s.gpuLoad ?? 0
        let tempSev = s.gpuTemp.map { limits.severity(for: $0) } ?? .ok
        let status = computeStatus(load: load, severity: tempSev, throttled: false)
        var details: [RowDetail] = []
        if let l = s.gpuLoad { details.append(RowDetail(label: L.s("dash.gpu.load", "Load"), value: Format.percent(l))) }
        if let t = s.gpuTemp {
            details.append(RowDetail(label: L.s("dash.gpu.temp", "Temperature"), value: Format.temperature(t), severity: tempSev >= .warning ? tempSev : nil))
        }
        if let m = s.gpuMemoryBytes, m > 0 {
            details.append(RowDetail(label: L.s("dash.gpu.memory", "GPU memory in use (shared with RAM)"), value: Format.bytes(m)))
        }
        if let f = s.gpuMHz, f > 0 { details.append(RowDetail(label: L.s("dash.gpu.clock", "Clock"), value: Format.frequency(mhz: f))) }
        if let w = s.gpuPower { details.append(RowDetail(label: L.s("dash.gpu.power", "Power"), value: Format.watts(w))) }
        if let n = facts?.deviceName {
            let v = facts?.coreCount.map { L.s("dash.gpu.cores", "{0} · {1} cores", n, $0) } ?? n
            details.append(RowDetail(label: L.s("dash.gpu.device", "Metal device"), value: v))
        }
        if let r = facts?.resolution { details.append(RowDetail(label: L.s("dash.gpu.display", "Display"), value: r)) }
        if let b = facts?.osBuild { details.append(RowDetail(label: L.s("dash.gpu.driver", "Graphics driver (macOS build)"), value: b)) }

        // Clock, or power draw when the clock cannot be read (SMD Win rule).
        let clockCell: RowFooterCell = (s.gpuMHz ?? 0) > 0
            ? RowFooterCell(label: L.s("dash.gpu.clock", "Clock"), value: Format.frequency(mhz: s.gpuMHz!))
            : RowFooterCell(label: L.s("dash.gpu.power", "Power"), value: s.gpuPower.map(Format.watts))
        let footer = [
            clockCell,
            RowFooterCell(label: L.s("dash.gpu.memoryShort", "GPU memory"), value: s.gpuMemoryBytes.flatMap { $0 > 0 ? Format.bytes($0) : nil }),
            RowFooterCell(label: L.s("dash.gpu.temp", "Temperature"), value: s.gpuTemp.map { Format.temperature($0) }),
            RowFooterCell(label: L.s("dash.gpu.display", "Display"), value: facts?.resolution),
        ]
        return ComponentRowModel(
            kind: .gpu, dialFraction: load / 100, dialLabel: s.gpuLoad.map { Format.percent($0) } ?? "—", dialSeverity: nil,
            bigValue: s.gpuTemp.map { Format.temperature($0) } ?? (s.gpuLoad.map { Format.percent($0) } ?? "—"),
            bigCaption: s.gpuTemp != nil ? L.s("dash.caption.temperature", "temperature") : L.s("dash.caption.load", "load"),
            status: s.gpuLoad == nil && s.gpuTemp == nil ? RowStatus(severity: .notTested, text: L.s("dash.status.noSensor", "No sensor data")) : status,
            alertSeverity: tempSev, badge: nil, details: details, footer: footer,
            chart: s.gpuTemp != nil ? .metric(.gpuTemp, temperature: true) : .percent(.gpuLoad))
    }

    // MARK: Memory

    static func memory(_ s: SensorSnapshot, topApps: [ProcessGroup]) -> MemoryRowModel {
        memory(s, apps: topApps.map(AppUsage.init))
    }

    static func memory(_ s: SensorSnapshot, apps: [AppUsage]) -> MemoryRowModel {
        let m = s.memory
        let sev = memorySeverity(m)
        let text: String
        switch sev {
        case .critical: text = L.s("dash.status.memCritical", "Very low")
        case .warning: text = L.s("dash.status.memPressure", "Under pressure")
        default: text = m.usedPercent < 60 ? L.s("dash.status.normal", "Normal") : L.s("dash.status.wellUsed", "Well used")
        }
        var details: [RowDetail] = []
        if m.totalBytes > 0 {
            details.append(RowDetail(label: L.s("dash.mem.inUse", "In use"), value: Format.bytes(m.usedBytes) + " / " + Format.bytes(m.totalBytes)))
            details.append(RowDetail(label: L.s("dash.mem.pressure", "Memory pressure"), value: pressureText(m.pressure), severity: m.pressure == .normal ? nil : m.pressure.severity))
        }
        if m.cachedBytes > 0 { details.append(RowDetail(label: L.s("dash.mem.cached", "Cached files"), value: Format.bytes(m.cachedBytes))) }
        if m.compressedBytes > 0 { details.append(RowDetail(label: L.s("dash.mem.compressed", "Compressed"), value: Format.bytes(m.compressedBytes))) }
        if m.swapTotalBytes > 0 || m.swapUsedBytes > 0 {
            details.append(RowDetail(label: L.s("dash.mem.swap", "Swap used"), value: Format.bytes(m.swapUsedBytes)))
        }
        details.append(RowDetail(label: L.s("dash.mem.type", "Type"), value: L.s("dash.mem.unified", "Unified memory (on-package)")))
        let top3 = Array(apps.sorted { $0.footprintBytes > $1.footprintBytes }.prefix(3))
        if !top3.isEmpty {
            details.append(RowDetail(label: L.s("dash.mem.topApps", "Top apps"),
                                     value: top3.map { "\($0.name) \(Format.bytes($0.footprintBytes))" }.joined(separator: ", ")))
        }
        let footer = [
            RowFooterCell(label: L.s("dash.mem.inUse", "In use"), value: m.totalBytes > 0 ? Format.bytes(m.usedBytes) : nil),
            RowFooterCell(label: L.s("dash.mem.swap", "Swap used"), value: m.swapTotalBytes > 0 || m.swapUsedBytes > 0 ? Format.bytes(m.swapUsedBytes) : nil),
            RowFooterCell(label: L.s("dash.mem.pressure", "Memory pressure"), value: m.totalBytes > 0 ? pressureText(m.pressure) : nil),
            RowFooterCell(label: L.s("dash.mem.topApp", "Top app"), value: top3.first?.name),
        ]
        return ComponentRowModel(
            kind: .memory, dialFraction: m.usedPercent / 100, dialLabel: Format.percent(m.usedPercent), dialSeverity: sev >= .warning ? sev : nil,
            bigValue: m.totalBytes > 0 ? Format.bytes(m.usedBytes) : "—",
            bigCaption: m.totalBytes > 0 ? L.s("dash.mem.ofTotal", "of {0}", Format.bytes(m.totalBytes)) : nil,
            status: RowStatus(severity: sev, text: text), alertSeverity: sev, badge: nil,
            details: details, footer: footer, chart: .percent(.memoryUsedPercent))
    }

    /// macOS uses RAM aggressively: status follows the kernel's memory pressure, not the raw percent.
    static func memorySeverity(_ m: MemoryStats) -> Severity {
        guard m.totalBytes > 0 else { return .notTested }
        return m.pressure.severity
    }

    // MARK: Storage

    static func storage(_ s: SensorSnapshot, volumes: [VolumeUsage]) -> StorageRowModel {
        let boot = volumes.first { $0.isBoot } ?? volumes.first { $0.isInternal }
        let used = boot?.usedPercent ?? 0
        let spaceSev = diskSeverity(usedPercent: used, known: boot != nil)
        let rate = s.diskReadBps + s.diskWriteBps
        let text: String
        switch spaceSev {
        case .critical: text = L.s("dash.status.full", "Almost full")
        case .warning: text = L.s("dash.status.fillingUp", "Filling up")
        default: text = rate > 20 * 1_048_576 ? L.s("dash.status.busy", "Busy") : (rate > 512 * 1024 ? L.s("dash.status.active", "Active") : L.s("dash.status.idle", "Idle"))
        }
        var details: [RowDetail] = [
            RowDetail(label: L.s("dash.disk.read", "Read"), value: Format.rate(s.diskReadBps)),
            RowDetail(label: L.s("dash.disk.write", "Write"), value: Format.rate(s.diskWriteBps)),
        ]
        if let t = s.ssdTemp { details.append(RowDetail(label: L.s("dash.disk.temp", "SSD temperature"), value: Format.temperature(t))) }
        for v in volumes.prefix(4) {
            let sev = diskSeverity(usedPercent: v.usedPercent, known: true)
            details.append(RowDetail(label: v.name,
                                     value: L.s("dash.disk.freeOf", "{0} free of {1}", Format.bytes(v.availableBytes), Format.bytes(v.totalBytes)),
                                     severity: sev >= .warning ? sev : nil, usage: min(1, max(0, v.usedPercent / 100))))
        }
        let footer = [
            RowFooterCell(label: L.s("dash.disk.read", "Read"), value: Format.rate(s.diskReadBps)),
            RowFooterCell(label: L.s("dash.disk.write", "Write"), value: Format.rate(s.diskWriteBps)),
            RowFooterCell(label: L.s("dash.disk.temp", "SSD temperature"), value: s.ssdTemp.map { Format.temperature($0) }),
            RowFooterCell(label: L.s("dash.disk.free", "Free"), value: boot.map { Format.bytes($0.availableBytes) }),
        ]
        return ComponentRowModel(
            kind: .storage, dialFraction: used / 100, dialLabel: boot != nil ? Format.percent(used) : "—", dialSeverity: spaceSev >= .warning ? spaceSev : nil,
            bigValue: Format.rate(rate), bigCaption: L.s("dash.caption.diskActivity", "read + write"),
            status: RowStatus(severity: spaceSev == .notTested ? .ok : spaceSev, text: text), alertSeverity: spaceSev,
            badge: nil, details: details, footer: footer, chart: .sum(.diskReadBps, .diskWriteBps))
    }

    static func diskSeverity(usedPercent: Double, known: Bool) -> Severity {
        guard known else { return .notTested }
        return usedPercent >= diskCritPercent ? .critical : (usedPercent >= diskWarnPercent ? .warning : .ok)
    }

    // MARK: Network

    static func network(_ s: SensorSnapshot, link: LinkFacts?, peak: Double) -> NetworkRowModel {
        let connected = link?.connected ?? (s.netDownBps + s.netUpBps > 0)
        let scale = max(peak, networkFloor)
        let total = s.netDownBps + s.netUpBps
        let status: RowStatus
        if !connected {
            status = RowStatus(severity: .warning, text: L.s("dash.status.notConnected", "Not connected"))
        } else if total > 1_048_576 {
            status = RowStatus(severity: .ok, text: L.s("dash.status.busy", "Busy"))
        } else if total > 10 * 1024 {
            status = RowStatus(severity: .ok, text: L.s("dash.status.active", "Active"))
        } else {
            status = RowStatus(severity: .ok, text: L.s("dash.status.idle", "Idle"))
        }
        var details: [RowDetail] = []
        if !connected {
            details.append(RowDetail(label: L.s("dash.net.state", "State"), value: L.s("dash.status.notConnected", "Not connected"), severity: .warning))
        }
        if let link {
            let name = link.displayName ?? kindName(link.kind)
            details.append(RowDetail(label: L.s("dash.net.adapter", "Connection"), value: "\(name) (\(link.interface))"))
            if let q = signalQuality(rssi: link.rssi) {
                var v = L.s("dash.net.signalValue", "{0} % ({1} dBm)", Int(q.rounded()), link.rssi ?? 0)
                if let ssid = link.ssid { v = ssid + " · " + v }
                details.append(RowDetail(label: L.s("dash.net.signal", "Wi-Fi signal"), value: v, severity: q < weakSignalPercent ? .warning : nil,
                                         signalBars: signalBars(quality: q)))
            }
            if let ip = link.ipv4 { details.append(RowDetail(label: L.s("dash.net.ip", "IP address"), value: ip)) }
            if let line = gatewayDNSLine(gateway: link.router, dns: link.dns) {
                details.append(RowDetail(label: gatewayDNSLabel(gateway: link.router, dns: link.dns), value: line))
            }
            if let mac = link.mac { details.append(RowDetail(label: L.s("dash.net.mac", "MAC address"), value: mac)) }
        }
        let signal = signalQuality(rssi: link?.rssi).map { Format.percent($0) }
        let footer = [
            RowFooterCell(label: L.s("dash.net.down", "Download"), value: Format.rate(s.netDownBps)),
            RowFooterCell(label: L.s("dash.net.up", "Upload"), value: Format.rate(s.netUpBps)),
            RowFooterCell(label: L.s("dash.net.signal", "Wi-Fi signal"), value: signal),
            RowFooterCell(label: L.s("dash.net.ip", "IP address"), value: link?.ipv4),
        ]
        return ComponentRowModel(
            kind: .network, dialFraction: min(1, s.netDownBps / scale), dialLabel: Format.percent(min(100, s.netDownBps / scale * 100)), dialSeverity: nil,
            bigValue: Format.rate(s.netDownBps), bigCaption: L.s("dash.net.upCaption", "down · {0} up", Format.rate(s.netUpBps)),
            status: status, alertSeverity: .ok, badge: nil, details: details, footer: footer,
            chart: .pair(.netDownBps, .netUpBps))
    }

    /// Auto-scaling peak of the network chart: nice upper bound of the window's highest rate, never below 1 MB/s.
    static func networkPeak(_ histories: [[Double?]]) -> Double {
        let maxValue = histories.flatMap { $0.compactMap { $0 } }.max() ?? 0
        return ChartScale.niceMax(maxValue, floor: networkFloor)
    }

    /// Router and DNS on one line; collapsed when the router is also the only DNS server.
    static func gatewayDNSLine(gateway: String?, dns: [String]) -> String? {
        let servers = dns.filter { !$0.isEmpty }
        let gw = (gateway?.isEmpty ?? true) ? nil : gateway
        switch (gw, servers.isEmpty) {
        case (nil, true): return nil
        case (nil, false): return servers.joined(separator: ", ")
        case (let g?, true): return g
        case (let g?, false):
            if servers == [g] { return g }
            return g + " · " + servers.joined(separator: ", ")
        }
    }

    static func gatewayDNSLabel(gateway: String?, dns: [String]) -> String {
        let servers = dns.filter { !$0.isEmpty }
        let gw = (gateway?.isEmpty ?? true) ? nil : gateway
        if let gw, servers == [gw] { return L.s("dash.net.routerAndDns", "Router and DNS") }
        if gw == nil { return L.s("dash.net.dns", "DNS") }
        if servers.isEmpty { return L.s("dash.net.router", "Router") }
        return L.s("dash.net.routerDns", "Router · DNS")
    }

    /// RSSI (dBm) to a 0…100 quality: -50 dBm or better = 100 %, -100 dBm = 0 %.
    static func signalQuality(rssi: Int?) -> Double? {
        guard let rssi, rssi < 0 else { return nil }
        return min(100, max(0, 2 * Double(rssi + 100)))
    }

    /// 0…4 bars from quality.
    static func signalBars(quality: Double) -> Int {
        quality >= 75 ? 4 : quality >= 50 ? 3 : quality >= 30 ? 2 : quality > 0 ? 1 : 0
    }

    static func kindName(_ k: LinkFacts.Kind) -> String {
        switch k {
        case .wifi: "Wi-Fi"
        case .ethernet: "Ethernet"
        case .thunderbolt: "Thunderbolt"
        case .cellular: L.s("dash.net.cellular", "Cellular")
        case .other: L.s("dash.net.other", "Network")
        }
    }

    // MARK: Battery

    static func battery(_ b: BatteryState?) -> BatteryRowModel? {
        guard let b else { return nil }
        let sev = batterySeverity(percent: b.percent, charging: b.isCharging)
        let state = batteryStateText(b)
        let onBattery = !b.externalConnected
        let timeLeft: String? = onBattery ? b.minutesRemaining.map { Format.duration(TimeInterval($0 * 60)) } : nil
        var details: [RowDetail] = [RowDetail(label: L.s("dash.bat.state", "State"), value: state)]
        if let timeLeft { details.append(RowDetail(label: L.s("dash.bat.timeLeft", "Time left"), value: timeLeft)) }
        if let w = b.watts, abs(w) >= 0.1 {
            details.append(RowDetail(label: w > 0 ? L.s("dash.bat.charging", "Charging power") : L.s("dash.bat.drain", "Power draw"), value: Format.watts(abs(w))))
        }
        if let a = b.adapterWatts, b.externalConnected, a > 0 {
            details.append(RowDetail(label: L.s("dash.bat.adapter", "Power adapter"), value: "\(a) W" + (b.adapterName.map { " · " + $0 } ?? "")))
        }
        if let h = b.healthPercent {
            details.append(RowDetail(label: L.s("dash.bat.health", "Maximum capacity"), value: Format.percent(h), severity: h < 40 ? .critical : (h < 70 ? .warning : nil)))
        }
        if let c = b.cycleCount {
            let v = b.designCycleCount.map { "\(c) / \($0)" } ?? "\(c)"
            details.append(RowDetail(label: L.s("dash.bat.cycles", "Cycles"), value: v))
        }
        if let t = b.temperatureCelsius { details.append(RowDetail(label: L.s("dash.bat.temp", "Temperature"), value: Format.temperature(t))) }
        let footer = [
            RowFooterCell(label: L.s("dash.bat.state", "State"), value: state),
            RowFooterCell(label: L.s("dash.bat.timeLeft", "Time left"), value: timeLeft),
            RowFooterCell(label: L.s("dash.bat.health", "Maximum capacity"), value: b.healthPercent.map { Format.percent($0) }),
            RowFooterCell(label: L.s("dash.bat.cycles", "Cycles"), value: b.cycleCount.map(String.init)),
        ]
        let statusText: String
        switch sev {
        case .critical: statusText = L.s("dash.status.batCritical", "Very low")
        case .warning: statusText = L.s("dash.status.batLow", "Low")
        default: statusText = state
        }
        return ComponentRowModel(
            kind: .battery, dialFraction: b.percent / 100, dialLabel: Format.percent(b.percent), dialSeverity: sev >= .warning ? sev : nil,
            bigValue: Format.percent(b.percent), bigCaption: timeLeft.map { L.s("dash.bat.leftCaption", "{0} left", $0) },
            status: RowStatus(severity: sev, text: statusText), alertSeverity: sev, badge: nil,
            details: details, footer: footer, chart: .percent(.batteryPercent))
    }

    /// Green while charging, yellow below 20 %, red below 10 %.
    static func batterySeverity(percent: Double, charging: Bool) -> Severity {
        if charging { return .ok }
        if percent < 10 { return .critical }
        if percent < 20 { return .warning }
        return .ok
    }

    /// The battery state shown once (not repeated in caption and footer with different words).
    static func batteryStateText(_ b: BatteryState) -> String {
        if b.isCharging { return L.s("dash.bat.stateCharging", "Charging") }
        if b.externalConnected { return b.fullyCharged || b.percent >= 99 ? L.s("dash.bat.stateCharged", "Charged") : L.s("dash.bat.stateNotCharging", "Plugged in, not charging") }
        return L.s("dash.bat.stateOnBattery", "On battery")
    }

    // MARK: Shared

    /// Status word from load and the temperature/throttle severity.
    static func computeStatus(load: Double, severity: Severity, throttled: Bool) -> RowStatus {
        if severity == .critical { return RowStatus(severity: .critical, text: throttled ? L.s("dash.status.throttled", "Slowed down") : L.s("dash.status.hot", "Hot")) }
        if severity == .warning { return RowStatus(severity: .warning, text: throttled ? L.s("dash.status.throttled", "Slowed down") : L.s("dash.status.warm", "Warm")) }
        if load < 10 { return RowStatus(severity: .ok, text: L.s("dash.status.idle", "Idle")) }
        if load < 70 { return RowStatus(severity: .ok, text: L.s("dash.status.normal", "Normal")) }
        return RowStatus(severity: .ok, text: L.s("dash.status.busy", "Busy"))
    }

    static func thermalText(_ p: ThermalPressure) -> String {
        switch p {
        case .nominal: L.s("dash.thermal.nominal", "Normal")
        case .fair: L.s("dash.thermal.fair", "Warm, no slowdown")
        case .serious: L.s("dash.thermal.serious", "Slowed down to cool off")
        case .critical: L.s("dash.thermal.critical", "Strongly slowed down")
        }
    }

    static func pressureText(_ p: MemoryPressure) -> String {
        switch p {
        case .normal: L.s("dash.pressure.normal", "Normal")
        case .warning: L.s("dash.pressure.warning", "Elevated")
        case .critical: L.s("dash.pressure.critical", "Critical")
        }
    }
}

// MARK: - Delayed alert outline

/// A row outline turns to the status colour only after the row has been at warning or worse for `delay`
/// seconds; it clears as soon as the row is fine again. Pure value type (unit-tested).
struct AlertOutlineTracker: Equatable {
    var delay: TimeInterval = 5
    private(set) var since: Date?
    private(set) var outline: Severity?

    init(delay: TimeInterval = 5) { self.delay = delay }

    /// Feeds the current worst severity of the row's sources; returns the outline to draw (nil = none).
    mutating func update(_ severity: Severity, now: Date = Date()) -> Severity? {
        guard severity >= .warning else { since = nil; outline = nil; return nil }
        if since == nil { since = now }
        if let since, now.timeIntervalSince(since) >= delay { outline = severity }
        return outline
    }
}

// MARK: - Chart gaps

enum ChartGaps {
    /// Fills runs of nil up to `maxGap` long that have a value on both sides with a straight line
    /// (background recording "Reduced" leaves such holes). Longer gaps stay empty.
    static func interpolate(_ values: [Double?], maxGap: Int) -> [Double?] {
        var out = values
        var i = 0
        while i < out.count {
            guard out[i] == nil else { i += 1; continue }
            var j = i
            while j < out.count, out[j] == nil { j += 1 }
            let len = j - i
            if i > 0, j < out.count, len <= maxGap, let a = out[i - 1], let b = out[j] {
                for k in 0..<len {
                    let t = Double(k + 1) / Double(len + 1)
                    out[i + k] = a + (b - a) * t
                }
            }
            i = j
        }
        return out
    }

    /// Min and max over the window (ignores gaps).
    static func minMax(_ values: [Double?]) -> (min: Double, max: Double)? {
        let v = values.compactMap { $0 }
        guard let lo = v.min(), let hi = v.max() else { return nil }
        return (lo, hi)
    }
}
