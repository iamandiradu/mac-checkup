import Foundation
import CheckupCore

/// Text the user can paste into an issue so sensor naming and IOReport mapping can be extended for new chips.
/// Contains no serial number, user name or host name.
enum UnknownHardwareReport {
    static func build() async -> String {
        let m = MachineInfo.current
        let sensors = HIDTemperature.read()
        let smcCount = SMC.shared.isAvailable ? SMC.shared.keyCount : 0
        let dvfs = DVFSTables.current
        let sources = await MainActor.run { SensorHub.shared.sources }
        let snapshot = await MainActor.run { SensorHub.shared.latest }
        return render(machine: (m.modelIdentifier, m.chipName, m.marketingName, m.performanceCores, m.efficiencyCores, m.physicalMemoryBytes),
                      macOS: ProcessInfo.processInfo.operatingSystemVersionString,
                      sensors: sensors.map { ($0.name, $0.celsius) },
                      smcKeys: smcCount, dvfs: (dvfs.efficiency.count, dvfs.performance.count, dvfs.gpu.count, dvfs.all.map(\.count)),
                      sources: sources, clusters: snapshot?.clusters.map { "\($0.kind.rawValue) max \(Int($0.maxMHz)) MHz" } ?? [])
    }

    /// Pure rendering (unit-tested): unmapped sensor names are those SensorNaming puts in `.other`.
    static func render(machine: (model: String, chip: String, marketing: String?, p: Int, e: Int, memory: UInt64),
                       macOS: String, sensors: [(name: String, celsius: Double)], smcKeys: Int,
                       dvfs: (e: Int, p: Int, gpu: Int, all: [Int]), sources: SensorSources, clusters: [String]) -> String {
        var l: [String] = []
        l.append("Mac Checkup unknown-hardware report (\(AppVersion.display))")
        l.append("Model identifier: \(machine.model)")
        l.append("Chip: \(machine.chip)")
        if let mk = machine.marketing { l.append("Marketing name: \(mk)") }
        l.append("Cores: \(machine.p) performance + \(machine.e) efficiency")
        l.append("Memory: \(machine.memory / 1_073_741_824) GB")
        l.append("macOS: \(macOS)")
        l.append("")
        l.append("Sources: IOReport \(sources.ioReport ? "yes" : "no"), HID sensors \(sources.hidTemperatureSensors), SMC \(sources.smc ? "yes" : "no"), fans \(sources.fans), battery \(sources.battery ? "yes" : "no"), safe mode \(sources.safeMode ? "yes" : "no")")
        l.append("SMC keys: \(smcKeys)")
        l.append("DVFS tables: E \(dvfs.e) states, P \(dvfs.p) states, GPU \(dvfs.gpu) states; all tables: \(dvfs.all.map(String.init).joined(separator: ", "))")
        if !clusters.isEmpty { l.append("Clusters: " + clusters.joined(separator: "; ")) }
        l.append("")
        let unmapped = sensors.filter { SensorNaming.group(for: $0.name) == .other }.map(\.name)
        let uniqueUnmapped = Array(Set(unmapped)).sorted()
        l.append("Temperature sensors: \(sensors.count) (\(uniqueUnmapped.count) without a known group)")
        for name in uniqueUnmapped { l.append("  unmapped: \(name)") }
        let groups = Dictionary(grouping: sensors, by: { SensorNaming.group(for: $0.name).rawValue })
        for (g, list) in groups.sorted(by: { $0.key < $1.key }) where g != TemperatureGroup.other.rawValue {
            l.append("  \(g): " + Array(Set(list.map(\.name))).sorted().joined(separator: ", "))
        }
        return l.joined(separator: "\n")
    }

    /// Saves the report into <data>/unknown-hardware/<model>.txt and returns the file.
    static func save(_ text: String) throws -> URL {
        let model = MachineInfo.current.modelIdentifier.replacingOccurrences(of: "/", with: "-")
        let url = AppPaths.folder("unknown-hardware").appendingPathComponent("\(model)-\(AppPaths.fileStamp()).txt")
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }
}
