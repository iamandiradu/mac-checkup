import Foundation
import SystemConfiguration
import CheckupCore

/// Energy mode from `pmset -g` (powermode 0/1/2, or lowpowermode on older systems).
enum EnergyMode: String, Codable, Equatable {
    case automatic, low, high
    var title: String {
        switch self {
        case .automatic: L.s("dash.sys.energyAuto", "Automatic")
        case .low: L.s("dash.sys.energyLow", "Low Power")
        case .high: L.s("dash.sys.energyHigh", "High Power")
        }
    }
}

/// OS / machine facts of the System card. Read once at launch (system_profiler takes 0.5–3 s) and cached.
struct SystemFacts: Codable, Equatable {
    var osName = "macOS"
    var osVersion: String?          // "27.2.1"
    var osBuild: String?            // "26B131"
    var architecture = "arm64"
    var installDate: Date?
    var lastUpdate: Date?
    var lastUpdateName: String?
    var sipEnabled: Bool?
    var secureBoot: String?         // "Full Security"
    var fileVaultOn: Bool?
    var firmware: String?           // boot_rom_version (iBoot)
    var modelName: String?          // "MacBook Pro"
    var modelIdentifier: String?    // "Mac16,8"
    var modelNumber: String?        // "MX2H3RO/A"
    var chip: String?
    var memoryBytes: UInt64?
    var cores: String?              // "12 (8 performance, 4 efficiency)"
    var computerName: String?
    var localHostName: String?
    var serialNumber: String?
    var energyMode: EnergyMode?
    var bluetooth: Bool?
    var activationLock: Bool?
    var mdmEnrolled: Bool?
    var bootMode: String?           // "normal_boot" / "safe_boot"

    /// Days since the last macOS update; > 60 is flagged.
    func daysSinceUpdate(now: Date = Date()) -> Int? {
        lastUpdate.map { Int(now.timeIntervalSince($0) / 86400) }
    }
    static let oldUpdateDays = 60
}

enum SystemFactsReader {
    /// Reads every fact. Slow (runs several tools): call off the main thread, once.
    static func read() async -> SystemFacts {
        var f = SystemFacts()
        let m = MachineInfo.current
        f.osVersion = Sysctl.string("kern.osproductversion")
        f.osBuild = Sysctl.string("kern.osversion")
        f.modelIdentifier = m.modelIdentifier
        f.modelName = m.marketingName
        f.chip = m.chipName
        f.memoryBytes = m.physicalMemoryBytes
        f.cores = coresText(performance: m.performanceCores, efficiency: m.efficiencyCores, total: m.logicalCores)
        f.serialNumber = IORegistry.platformExpertString("IOPlatformSerialNumber")
        f.computerName = SCDynamicStoreCopyComputerName(nil, nil) as String?
        f.localHostName = (SCDynamicStoreCopyLocalHostName(nil) as String?).map { $0 + ".local" }
        f.bluetooth = IORegistry.serviceExists(className: "IOBluetoothHCIController")
            || IORegistry.serviceExists(className: "AppleConvergedIPCOLYBTControl")
            || IORegistry.serviceExists(className: "IOBluetoothDevice")

        async let profiler = CommandRunner.run("/usr/sbin/system_profiler", ["-json", "-detailLevel", "mini", "SPHardwareDataType", "SPSoftwareDataType", "SPiBridgeDataType"], timeout: 25)
        async let csr = CommandRunner.run("/usr/bin/csrutil", ["status"], timeout: 5)
        async let fde = CommandRunner.run("/usr/bin/fdesetup", ["status"], timeout: 5)
        async let pm = CommandRunner.run("/usr/bin/pmset", ["-g"], timeout: 5)
        async let mdm = CommandRunner.run("/usr/bin/profiles", ["status", "-type", "enrollment"], timeout: 5)

        let p = await profiler
        if p.ok, let data = p.stdout.data(using: .utf8) { applyProfiler(data, to: &f) }
        if let sip = OwnChecks.parseSIP((await csr).stdout) { f.sipEnabled = sip == .enabled }
        f.fileVaultOn = OwnChecks.parseFileVault((await fde).stdout)
        f.energyMode = parseEnergyMode((await pm).stdout)
        f.mdmEnrolled = parseMDM((await mdm).stdout)

        if let raw = NSArray(contentsOfFile: "/Library/Receipts/InstallHistory.plist") as? [[String: Any]] {
            let h = parseInstallHistory(raw)
            f.installDate = h.installDate
            f.lastUpdate = h.lastUpdate
            f.lastUpdateName = h.lastUpdateName
        }
        return f
    }

    static func coresText(performance: Int, efficiency: Int, total: Int) -> String? {
        guard total > 0 else { return nil }
        if performance > 0, efficiency > 0 {
            return L.s("dash.sys.coresSplit", "{0} ({1} performance, {2} efficiency)", total, performance, efficiency)
        }
        return "\(total)"
    }

    /// Pure: applies `system_profiler -json SPHardwareDataType SPSoftwareDataType SPiBridgeDataType`.
    static func applyProfiler(_ data: Data, to f: inout SystemFacts) {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
        if let hw = (root["SPHardwareDataType"] as? [[String: Any]])?.first {
            if let v = hw["machine_name"] as? String { f.modelName = v }
            if let v = hw["machine_model"] as? String { f.modelIdentifier = v }
            if let v = hw["model_number"] as? String { f.modelNumber = v }
            if let v = hw["boot_rom_version"] as? String { f.firmware = v }
            if let v = hw["chip_type"] as? String { f.chip = v }
            if let v = hw["activation_lock_status"] as? String {
                f.activationLock = v.contains("enabled") ? true : (v.contains("disabled") ? false : nil)
            }
        }
        if let sw = (root["SPSoftwareDataType"] as? [[String: Any]])?.first {
            if let v = sw["os_version"] as? String, let parsed = parseOSVersion(v) {
                f.osVersion = parsed.version; f.osBuild = parsed.build ?? f.osBuild
            }
            if let v = sw["boot_mode"] as? String { f.bootMode = v }
            if let v = sw["system_integrity"] as? String, f.sipEnabled == nil { f.sipEnabled = v.contains("enabled") }
        }
        if let ib = (root["SPiBridgeDataType"] as? [[String: Any]])?.first {
            if let v = ib["ibridge_secure_boot"] as? String { f.secureBoot = v }
            if let v = ib["ibridge_sb_sip"] as? String, f.sipEnabled == nil { f.sipEnabled = v.lowercased().hasPrefix("enabled") }
        }
    }

    /// "macOS 27.2.1 (26B131)" → ("27.2.1", "26B131").
    static func parseOSVersion(_ s: String) -> (version: String, build: String?)? {
        let parts = s.split(separator: " ")
        guard let version = parts.first(where: { $0.first?.isNumber == true }) else { return nil }
        let build = s.range(of: #"\(([^)]+)\)"#, options: .regularExpression).map { String(s[$0].dropFirst().dropLast()) }
        return (String(version), build)
    }

    /// Pure: `pmset -g` → energy mode. "powermode 1" = Low Power, "2" = High Power; older "lowpowermode 1".
    static func parseEnergyMode(_ output: String) -> EnergyMode? {
        for line in output.split(separator: "\n") {
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard parts.count >= 2 else { continue }
            if parts[0] == "powermode" {
                switch parts[1] { case "1": return .low; case "2": return .high; case "0": return .automatic; default: break }
            }
            if parts[0] == "lowpowermode" { return parts[1] == "1" ? .low : .automatic }
        }
        return nil
    }

    /// Pure: `profiles status -type enrollment` → enrolled in MDM.
    static func parseMDM(_ output: String) -> Bool? {
        for line in output.split(separator: "\n") where line.contains("MDM enrollment:") {
            return line.contains("Yes")
        }
        return nil
    }

    /// Pure: InstallHistory.plist entries → first macOS install date and last macOS update.
    static func parseInstallHistory(_ entries: [[String: Any]]) -> (installDate: Date?, lastUpdate: Date?, lastUpdateName: String?) {
        let os = entries.compactMap { e -> (Date, String)? in
            guard let d = e["date"] as? Date, let n = e["displayName"] as? String else { return nil }
            let lower = n.lowercased()
            guard lower.hasPrefix("macos") || lower.contains("background security improvement") || lower.contains("rapid security response") else { return nil }
            return (d, n)
        }.sorted { $0.0 < $1.0 }
        let all = entries.compactMap { $0["date"] as? Date }.sorted()
        return (os.first?.0 ?? all.first, os.last?.0, os.last?.1)
    }
}
