import Foundation

/// Everything the System Information page knows about this Mac. All fields are optional or empty when the
/// source did not answer: the page hides rows without a value instead of showing dashes.
/// Values are raw (bytes, MHz, identifiers); translation happens when rendering.
public struct HardwareInventory: Codable, Equatable {
    public var collected: Date = Date()
    public var osBuild: String = ""
    public var machine = MachineSection()
    public var chip = ChipInfo()
    public var memory = MemoryInfo()
    public var graphics: [GPUInfo] = []
    public var displays: [DisplayInfo] = []
    public var drives: [DriveInfo] = []
    public var storage: [DiskInfo] = []
    public var network: [NetworkInterfaceInfo] = []
    public var wifi: WiFiInfo?
    public var bluetooth: BluetoothInfo?
    public var usb: [BusDevice] = []
    public var thunderbolt: [BusDevice] = []
    public var thunderboltPorts: [ThunderboltPort] = []
    public var audio: [AudioDevice] = []
    public var cameras: [CameraInfo] = []
    public var battery: BatteryInfo?
    public var power: PowerInfo?
    public var os = OSInfo()
    public var protection = ProtectionInfo()
    /// Status of each slow `system_profiler` data type (key = data type name).
    public var slow: [String: SlowStatus] = [:]

    public init() {}

    /// Every serial-like identifier in the inventory (used by redaction).
    public var serials: [String] {
        var list: [String?] = [machine.serial, machine.platformUUID, machine.provisioningUDID, battery?.serial]
        list += drives.map(\.serial)
        list += displays.map(\.serial)
        list += cameras.map(\.uniqueID)
        list += (bluetooth?.devices ?? []).flatMap { [$0.serial, $0.address] }
        list.append(bluetooth?.controllerAddress)
        list += usb.map(\.serial)
        list += thunderbolt.map(\.serial)
        return list.compactMap { $0 }.map { $0.trimmingCharacters(in: .whitespaces) }.filter { $0.count >= 6 }
    }
}

public enum SlowStatus: String, Codable, Equatable, Sendable {
    case pending, ok, timedOut, failed
}

public struct MachineSection: Codable, Equatable {
    public var marketingName: String?       // "MacBook Pro (14-inch, 2024)"
    public var machineName: String?         // system_profiler machine_name: "MacBook Pro"
    public var modelIdentifier: String?     // "Mac16,8"
    public var modelNumber: String?         // "MX2H3RO/A"
    public var serial: String?
    public var platformUUID: String?
    public var provisioningUDID: String?
    public var computerName: String?
    public var localHostName: String?
    public var bootROM: String?
    public var chipType: String?
    public var memoryText: String?
    public var activationLock: Bool?
    public var formFactor: String?          // MachineInfo.FormFactor raw value
    public init() {}
}

public struct ChipInfo: Codable, Equatable {
    public var name: String?                // "Apple M4 Pro"
    public var performanceCores: Int?
    public var efficiencyCores: Int?
    public var totalCores: Int?
    public var maxPerformanceMHz: Double?
    public var maxEfficiencyMHz: Double?
    public var l1dPerformance: Int?         // bytes
    public var l2Performance: Int?
    public var l1dEfficiency: Int?
    public var l2Efficiency: Int?
    public var gpuCores: Int?
    public var neuralEngineCores: Int?
    public init() {}
}

public struct MemoryInfo: Codable, Equatable {
    public var totalBytes: UInt64?
    public var type: String?                // "LPDDR5"
    public var manufacturer: String?
    public var gpuWorkingSetBytes: UInt64?  // Metal recommendedMaxWorkingSetSize
    public init() {}
}

public struct GPUInfo: Codable, Equatable {
    public var name: String
    public var cores: Int?
    public var metalFamily: String?         // "Metal 4"
    public var vendor: String?
    public var bus: String?                 // "built-in"
    public var unifiedMemory: Bool?
    public var workingSetBytes: UInt64?
    public init(name: String) { self.name = name }
}

public struct DisplayInfo: Codable, Equatable {
    public var name: String
    public var builtIn: Bool = false
    public var main: Bool = false
    public var resolution: String?          // "1800 x 1169"
    public var pixels: String?              // "3600 x 2338"
    public var refreshHz: Double?
    public var type: String?                // "Built-in Liquid Retina XDR"
    public var connection: String?
    public var hdr: Bool?
    public var maxEDR: Double?
    public var scale: Double?
    public var colorSpace: String?
    public var serial: String?
    public init(name: String) { self.name = name }
}

/// A physical drive (NVMe from SPNVMeDataType, or another physical device behind a volume).
public struct DriveInfo: Codable, Equatable {
    public var name: String
    public var bsdName: String?
    public var sizeBytes: UInt64?
    public var revision: String?
    public var serial: String?
    public var smartStatus: String?         // "Verified", "Failing"
    public var trim: Bool?
    public var isInternal: Bool = true
    public var protocolName: String?        // "Apple Fabric", "USB", "Thunderbolt"
    public init(name: String) { self.name = name }

    public var smartFailing: Bool {
        guard let s = smartStatus?.lowercased() else { return false }
        return s.contains("fail") || s.contains("about to")
    }
}

/// A mounted volume (SPStorageDataType).
public struct DiskInfo: Codable, Equatable {
    public var name: String
    public var bsdName: String?
    public var mountPoint: String?
    public var fileSystem: String?
    public var sizeBytes: UInt64?
    public var freeBytes: UInt64?
    public var deviceName: String?
    public var isInternal: Bool?
    public var protocolName: String?
    public var mediumType: String?          // "ssd", "rotational"
    public var smartStatus: String?
    public var writable: Bool?
    public init(name: String) { self.name = name }

    public var isDiskImage: Bool { (protocolName ?? "").lowercased().contains("disk image") }
    /// System helper volumes that the user never sees in Finder.
    public var isHiddenSystemVolume: Bool {
        guard let m = mountPoint else { return true }
        if m == "/" || m.hasPrefix("/Volumes/") { return false }
        return true
    }
    public var usedFraction: Double? {
        guard let s = sizeBytes, s > 0, let f = freeBytes else { return nil }
        return min(1, max(0, Double(s - min(s, f)) / Double(s)))
    }
}

public struct NetworkInterfaceInfo: Codable, Equatable {
    public var name: String                 // "Wi-Fi", "Thunderbolt Bridge"
    public var bsdName: String              // "en0"
    public var kind: String?                // "AirPort", "Ethernet", "Bridge"
    public var macAddress: String?
    public var ipv4: [String] = []
    public var ipv6: [String] = []
    public var active: Bool = false
    public init(name: String, bsdName: String) { self.name = name; self.bsdName = bsdName }
}

public struct WiFiInfo: Codable, Equatable {
    public var interface: String?
    public var connected: Bool = false
    public var phyMode: String?             // "802.11ax"
    public var supportedPHY: String?
    public var channel: String?             // "140 (5GHz, 20MHz)"
    public var rateMbps: Double?
    public var rssi: Int?
    public var noise: Int?
    public var security: String?
    public var cardType: String?
    public var countryCode: String?
    public var macAddress: String?
    public var ssid: String?
    public init() {}

    /// Wi-Fi generation from the PHY mode and channel band ("Wi-Fi 6E"). Pure.
    public static func generation(phyMode: String?, channel: String?) -> String? {
        guard let p = phyMode?.lowercased() else { return nil }
        let six = (channel ?? "").lowercased().contains("6ghz")
        if p.contains("be") { return "Wi-Fi 7" }
        if p.contains("ax") { return six ? "Wi-Fi 6E" : "Wi-Fi 6" }
        if p.contains("ac") { return "Wi-Fi 5" }
        if p.hasSuffix("n") || p.contains("11n") { return "Wi-Fi 4" }
        return nil
    }
    public var generation: String? { WiFiInfo.generation(phyMode: phyMode, channel: channel) }
}

public struct BluetoothInfo: Codable, Equatable {
    public var chipset: String?
    public var firmware: String?
    public var transport: String?
    public var poweredOn: Bool?
    public var controllerAddress: String?
    public var devices: [BluetoothDevice] = []
    public init() {}
}

public struct BluetoothDevice: Codable, Equatable {
    public var name: String
    public var connected: Bool
    public var kind: String?                // "Mouse", "Keyboard", "Headphones"
    public var address: String?
    public var firmware: String?
    public var battery: Int?
    public var serial: String?
    public init(name: String, connected: Bool) { self.name = name; self.connected = connected }
}

/// USB or Thunderbolt device.
public struct BusDevice: Codable, Equatable {
    public var name: String
    public var vendor: String?
    public var speed: String?
    public var serial: String?
    public var builtIn: Bool = false
    public var bus: String?                 // "USB", "Thunderbolt"
    public var depth: Int = 0
    public init(name: String) { self.name = name }
}

public struct ThunderboltPort: Codable, Equatable {
    public var id: String
    public var speed: String?
    public var connected: Bool
    public init(id: String, speed: String?, connected: Bool) { self.id = id; self.speed = speed; self.connected = connected }
}

public struct AudioDevice: Codable, Equatable {
    public var name: String
    public var manufacturer: String?
    public var inputs: Int?
    public var outputs: Int?
    public var transport: String?           // "Built-in", "USB", "Bluetooth"
    public var sampleRate: Double?
    public var defaultInput: Bool = false
    public var defaultOutput: Bool = false
    public init(name: String) { self.name = name }
}

public struct CameraInfo: Codable, Equatable {
    public var name: String
    public var model: String?
    public var uniqueID: String?
    public init(name: String) { self.name = name }
}

public struct BatteryInfo: Codable, Equatable {
    public var percent: Double?
    public var healthPercent: Double?
    public var cycleCount: Int?
    public var designCycleCount: Int?
    public var condition: String?           // "Good", "Service Recommended"
    public var charging: Bool?
    public var fullyCharged: Bool?
    public var serial: String?
    public var temperatureCelsius: Double?
    public init() {}

    public var needsService: Bool {
        guard let c = condition?.lowercased() else { return false }
        return c.contains("service") || c.contains("replace") || c.contains("poor") || c.contains("check")
    }
}

public struct PowerInfo: Codable, Equatable {
    public var adapterWatts: Int?
    public var adapterName: String?
    public var adapterConnected: Bool?
    public var lowPowerMode: Bool?
    public var highPowerMode: Bool?
    public init() {}
}

public struct OSInfo: Codable, Equatable {
    public var productVersion: String?      // "27.2.1"
    public var build: String?               // "26B131"
    public var kernel: String?
    public var bootVolume: String?
    public var bootMode: String?            // "normal", "safe"
    public var setupDate: Date?             // first setup (/var/db/.AppleSetupDone)
    public var lastUpdate: Date?            // newest macOS entry in InstallHistory.plist
    public var lastUpdateName: String?
    public var bootTime: Date?
    public var secureVM: Bool?
    public init() {}

    public var major: Int? { productVersion.flatMap { Int($0.split(separator: ".").first ?? "") } }
}

public struct ProtectionInfo: Codable, Equatable {
    public var sip: Bool?
    public var secureBoot: String?          // "Full Security", "Reduced Security", "Permissive Security"
    public var fileVault: Bool?
    public var firewall: Bool?
    public var gatekeeper: Bool?
    public init() {}

    public var secureBootFull: Bool? {
        guard let s = secureBoot?.lowercased(), !s.isEmpty else { return nil }
        return s.contains("full")
    }
    /// (active, known) over the five protections.
    public var score: (active: Int, known: Int) {
        let list: [Bool?] = [sip, secureBootFull, fileVault, firewall, gatekeeper]
        let known = list.compactMap { $0 }
        return (known.filter { $0 }.count, known.count)
    }
}
