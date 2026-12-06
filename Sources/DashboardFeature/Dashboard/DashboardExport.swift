import Foundation
import CheckupCore

/// "Export current state as JSON": the live snapshot plus the cached facts, written to the reports folder as
/// MacCheckup_Snapshot_yyyyMMdd_HHmmss.json.
enum DashboardExport {
    struct Model: Codable, Equatable {
        struct Machine: Codable, Equatable {
            var model: String?
            var modelIdentifier: String
            var chip: String
            var memoryBytes: UInt64
            var performanceCores: Int
            var efficiencyCores: Int
            var macOS: String?
            var build: String?
            var uptimeSeconds: Double
        }
        struct CPU: Codable, Equatable {
            var loadPercent: Double
            var performanceLoadPercent: Double?
            var efficiencyLoadPercent: Double?
            var temperatureC: Double?
            var powerW: Double?
            var performanceMHz: Double?
            var efficiencyMHz: Double?
            var thermalPressure: String
        }
        struct GPU: Codable, Equatable {
            var loadPercent: Double?
            var temperatureC: Double?
            var powerW: Double?
            var mhz: Double?
            var memoryBytes: UInt64?
            var device: String?
            var display: String?
        }
        struct Memory: Codable, Equatable {
            var totalBytes: UInt64
            var usedBytes: UInt64
            var compressedBytes: UInt64
            var cachedBytes: UInt64
            var swapUsedBytes: UInt64
            var pressure: String
        }
        struct Storage: Codable, Equatable {
            var readBytesPerSecond: Double
            var writeBytesPerSecond: Double
            var ssdTemperatureC: Double?
            var volumes: [VolumeUsage]
        }
        struct Network: Codable, Equatable {
            var downBytesPerSecond: Double
            var upBytesPerSecond: Double
            var link: LinkFacts?
        }
        struct Battery: Codable, Equatable {
            var percent: Double
            var charging: Bool
            var externalPower: Bool
            var healthPercent: Double?
            var cycleCount: Int?
            var minutesRemaining: Int?
        }
        struct Health: Codable, Equatable {
            var lastRun: Date?
            var verdict: String
            var severity: String
            var score: Int?
        }

        var app: String
        var version: String
        var generated: Date
        var machine: Machine
        var cpu: CPU
        var gpu: GPU
        var memory: Memory
        var storage: Storage
        var network: Network
        var battery: Battery?
        var temperatures: [TemperatureReading]
        var topCPU: [AppUsage]
        var topMemory: [AppUsage]
        var processCount: Int
        var health: Health
    }

    static func model(snapshot s: SensorSnapshot, machine m: MachineInfo, volumes: [VolumeUsage], link: LinkFacts?, gpu: GPUFacts?,
                      topCPU: [AppUsage], topMemory: [AppUsage], processCount: Int, health: HealthRunRecord?, date: Date = Date()) -> Model {
        let verdict = health.map { HealthScore.verdict($0.results) }
        return Model(
            app: AppPaths.appName, version: AppVersion.version, generated: date,
            machine: .init(model: m.marketingName, modelIdentifier: m.modelIdentifier, chip: m.chipName, memoryBytes: m.physicalMemoryBytes,
                           performanceCores: m.performanceCores, efficiencyCores: m.efficiencyCores,
                           macOS: Sysctl.string("kern.osproductversion"), build: Sysctl.string("kern.osversion"), uptimeSeconds: m.uptime),
            cpu: .init(loadPercent: s.cpuLoad, performanceLoadPercent: s.pClusterLoad, efficiencyLoadPercent: s.eClusterLoad,
                       temperatureC: s.cpuTemp, powerW: s.cpuPower, performanceMHz: s.cluster(.performance)?.mhz,
                       efficiencyMHz: s.cluster(.efficiency)?.mhz, thermalPressure: "\(s.thermalPressure)"),
            gpu: .init(loadPercent: s.gpuLoad, temperatureC: s.gpuTemp, powerW: s.gpuPower, mhz: s.gpuMHz, memoryBytes: s.gpuMemoryBytes,
                       device: gpu?.deviceName, display: gpu?.resolution),
            memory: .init(totalBytes: s.memory.totalBytes, usedBytes: s.memory.usedBytes, compressedBytes: s.memory.compressedBytes,
                          cachedBytes: s.memory.cachedBytes, swapUsedBytes: s.memory.swapUsedBytes, pressure: "\(s.memory.pressure)"),
            storage: .init(readBytesPerSecond: s.diskReadBps, writeBytesPerSecond: s.diskWriteBps, ssdTemperatureC: s.ssdTemp, volumes: volumes),
            network: .init(downBytesPerSecond: s.netDownBps, upBytesPerSecond: s.netUpBps, link: link),
            battery: s.battery.map { .init(percent: $0.percent, charging: $0.isCharging, externalPower: $0.externalConnected,
                                           healthPercent: $0.healthPercent, cycleCount: $0.cycleCount, minutesRemaining: $0.minutesRemaining) },
            temperatures: s.temperatures,
            topCPU: topCPU, topMemory: topMemory, processCount: processCount,
            health: .init(lastRun: health?.date, verdict: verdict?.headline ?? "not run", severity: "\(verdict?.severity ?? .notTested)",
                          score: health.map { HealthScore.score($0.results) }))
    }

    static func encode(_ model: Model) throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return try e.encode(model)
    }

    static func fileURL(date: Date = Date()) -> URL {
        AppPaths.reportsEffective.appendingPathComponent("MacCheckup_Snapshot_\(AppPaths.fileStamp(date, seconds: true)).json")
    }

    /// Writes the file and reveals it in Finder. Returns the URL or an error message.
    @MainActor
    static func exportNow(store: DashboardStore) -> Result<URL, Error> {
        guard let s = store.snapshot else {
            return .failure(NSError(domain: "MacCheckup", code: 1, userInfo: [NSLocalizedDescriptionKey: L.s("dash.export.noData", "No sensor data yet. Try again in a few seconds.")]))
        }
        let m = model(snapshot: s, machine: MachineInfo.current, volumes: store.volumes, link: store.link, gpu: store.gpuFacts,
                      topCPU: store.topCPU, topMemory: store.topMemory, processCount: store.processCount, health: HealthRunner.shared.lastRecord)
        do {
            let url = fileURL()
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try encode(m).write(to: url, options: .atomic)
            ActivityLog.shared.add(tool: L.s("dash.export.tool", "Dashboard export"), note: url.lastPathComponent)
            ReportExporter.reveal(url)
            return .success(url)
        } catch {
            return .failure(error)
        }
    }
}
