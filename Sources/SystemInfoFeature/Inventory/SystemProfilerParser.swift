import Foundation

/// Pure parsers for `system_profiler -json <DataType>` output. Every function accepts the whole JSON document
/// (one or several data types) and tolerates missing keys, empty arrays and unknown values.
public enum SystemProfilerParser {

    // MARK: helpers

    /// Top-level array of one data type.
    static func items(_ json: Data, _ type: String) -> [[String: Any]] {
        guard let root = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any] else { return [] }
        return root[type] as? [[String: Any]] ?? []
    }

    static func str(_ d: [String: Any], _ key: String) -> String? {
        if let s = d[key] as? String {
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : t
        }
        if let n = d[key] as? NSNumber { return n.stringValue }
        return nil
    }

    static func int(_ d: [String: Any], _ key: String) -> Int? {
        if let n = d[key] as? NSNumber { return n.intValue }
        if let s = d[key] as? String { return Int(s.filter { $0.isNumber || $0 == "-" }) }
        return nil
    }

    static func uint64(_ d: [String: Any], _ key: String) -> UInt64? {
        if let n = d[key] as? NSNumber { return n.uint64Value }
        if let s = d[key] as? String { return UInt64(s) }
        return nil
    }

    static func yes(_ d: [String: Any], _ key: String) -> Bool? {
        guard let s = str(d, key)?.lowercased() else { return nil }
        if ["yes", "true", "spdisplays_yes", "spaudio_yes", "attrib_on", "attrib_yes", "enabled"].contains(s) || s.hasSuffix("_yes") || s.hasSuffix("_enabled") { return true }
        if ["no", "false", "spdisplays_no", "attrib_off", "attrib_no", "disabled"].contains(s) || s.hasSuffix("_no") || s.hasSuffix("_disabled") { return false }
        return nil
    }

    /// Removes system_profiler's internal prefixes: "spdisplays_built-in-liquid-retina-xdr" -> "Built-in Liquid Retina XDR".
    static func pretty(_ raw: String?) -> String? {
        guard var s = raw, !s.isEmpty else { return nil }
        for prefix in ["spdisplays_", "sppci_vendor_", "sppci_", "spairport_security_mode_", "spairport_", "coreaudio_device_type_", "spaudio_", "spnvme_"] where s.hasPrefix(prefix) {
            s = String(s.dropFirst(prefix.count))
        }
        let words = s.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ").split(separator: " ")
        let upper: Set<String> = ["xdr", "hdr", "usb", "lcd", "led", "hdmi", "wpa", "wpa2", "wpa3", "psk", "ssd", "nvme", "dp"]
        return words.map { w -> String in
            let l = w.lowercased()
            if upper.contains(l) { return l.uppercased() }
            if let special = ["builtin": "Built-in", "displayport": "DisplayPort", "airplay": "AirPlay", "thunderbolt": "Thunderbolt"][l] { return special }
            if l == "built" { return "Built" }
            return l.prefix(1).uppercased() + l.dropFirst()
        }.joined(separator: " ").replacingOccurrences(of: "Built In", with: "Built-in")
    }

    /// "500,28 GB" / "24 GB" -> bytes (decimal units, either decimal separator).
    static func bytes(fromSize s: String?) -> UInt64? {
        guard let s else { return nil }
        let parts = s.split(separator: " ")
        guard parts.count >= 2, let v = Double(parts[0].replacingOccurrences(of: ",", with: ".")) else { return nil }
        let unit = parts[1].uppercased()
        let mult: Double
        switch unit {
        case "KB": mult = 1e3
        case "MB": mult = 1e6
        case "GB": mult = 1e9
        case "TB": mult = 1e12
        default: return nil
        }
        return UInt64(v * mult)
    }

    // MARK: SPHardwareDataType

    public static func hardware(_ json: Data) -> MachineSection? {
        guard let h = items(json, "SPHardwareDataType").first else { return nil }
        var m = MachineSection()
        m.machineName = str(h, "machine_name")
        m.modelIdentifier = str(h, "machine_model")
        m.modelNumber = str(h, "model_number")
        m.serial = str(h, "serial_number")
        m.platformUUID = str(h, "platform_UUID")
        m.provisioningUDID = str(h, "provisioning_UDID")
        m.bootROM = str(h, "boot_rom_version")
        m.chipType = str(h, "chip_type")
        m.memoryText = str(h, "physical_memory")
        if let a = str(h, "activation_lock_status") { m.activationLock = a.contains("enabled") }
        return m
    }

    /// "proc 12:0:8:4" -> (total 12, performance 8, efficiency 4).
    public static func processorCounts(_ json: Data) -> (total: Int, performance: Int, efficiency: Int)? {
        guard let h = items(json, "SPHardwareDataType").first, let s = str(h, "number_processors") else { return nil }
        let nums = s.replacingOccurrences(of: "proc", with: "").trimmingCharacters(in: .whitespaces)
            .split(separator: ":").compactMap { Int($0) }
        guard let total = nums.first else { return nil }
        if nums.count >= 4 { return (total, nums[2], nums[3]) }
        return (total, total, 0)
    }

    // MARK: SPMemoryDataType

    public static func memory(_ json: Data) -> MemoryInfo? {
        guard let m = items(json, "SPMemoryDataType").first else { return nil }
        var info = MemoryInfo()
        info.type = str(m, "dimm_type")
        info.manufacturer = str(m, "dimm_manufacturer")
        info.totalBytes = bytes(fromSize: str(m, "SPMemoryDataType"))
        if info.type == nil, info.manufacturer == nil, info.totalBytes == nil { return nil }
        return info
    }

    // MARK: SPDisplaysDataType

    /// GPUs (top level) with their attached displays.
    public static func gpus(_ json: Data) -> [GPUInfo] {
        items(json, "SPDisplaysDataType").map { g in
            var gpu = GPUInfo(name: str(g, "sppci_model") ?? str(g, "_name") ?? "GPU")
            gpu.cores = int(g, "sppci_cores")
            gpu.metalFamily = pretty(str(g, "spdisplays_mtlgpufamilysupport")).map { $0.replacingOccurrences(of: "Metal", with: "Metal ").replacingOccurrences(of: "  ", with: " ").trimmingCharacters(in: .whitespaces) }
            gpu.vendor = pretty(str(g, "spdisplays_vendor"))
            gpu.bus = pretty(str(g, "sppci_bus"))
            return gpu
        }
    }

    public static func displays(_ json: Data) -> [DisplayInfo] {
        var out: [DisplayInfo] = []
        for g in items(json, "SPDisplaysDataType") {
            for d in g["spdisplays_ndrvs"] as? [[String: Any]] ?? [] {
                var info = DisplayInfo(name: str(d, "_name") ?? "Display")
                let conn = str(d, "spdisplays_connection_type") ?? ""
                info.builtIn = conn.contains("internal") || (str(d, "spdisplays_display_type") ?? "").contains("built-in")
                info.main = yes(d, "spdisplays_main") ?? false
                if let r = str(d, "_spdisplays_resolution") {
                    let parts = r.components(separatedBy: "@")
                    info.resolution = parts[0].trimmingCharacters(in: .whitespaces)
                    if parts.count > 1 { info.refreshHz = Double(parts[1].filter { $0.isNumber || $0 == "." }) }
                }
                info.pixels = str(d, "_spdisplays_pixels")
                info.type = pretty(str(d, "spdisplays_display_type"))
                if !conn.isEmpty, !info.builtIn { info.connection = pretty(conn) }
                info.serial = str(d, "_spdisplays_display-serial-number")
                if let hdr = str(d, "spdisplays_hdr") { info.hdr = hdr.contains("yes") || hdr.contains("enabled") }
                out.append(info)
            }
        }
        return out
    }

    // MARK: SPStorageDataType

    public static func storage(_ json: Data) -> [DiskInfo] {
        items(json, "SPStorageDataType").map { v in
            var d = DiskInfo(name: str(v, "_name") ?? "Volume")
            d.bsdName = str(v, "bsd_name")
            d.mountPoint = str(v, "mount_point")
            d.fileSystem = str(v, "file_system")
            d.sizeBytes = uint64(v, "size_in_bytes")
            d.freeBytes = uint64(v, "free_space_in_bytes")
            d.writable = yes(v, "writable")
            if let p = v["physical_drive"] as? [String: Any] {
                d.deviceName = str(p, "device_name")
                d.isInternal = yes(p, "is_internal_disk")
                d.protocolName = str(p, "protocol")
                d.mediumType = str(p, "medium_type")
                d.smartStatus = str(p, "smart_status")
            }
            return d
        }
    }

    // MARK: SPNVMeDataType

    public static func nvme(_ json: Data) -> [DriveInfo] {
        var out: [DriveInfo] = []
        for controller in items(json, "SPNVMeDataType") {
            for n in controller["_items"] as? [[String: Any]] ?? [] {
                var d = DriveInfo(name: str(n, "device_model") ?? str(n, "_name") ?? "SSD")
                d.bsdName = str(n, "bsd_name")
                d.sizeBytes = uint64(n, "size_in_bytes") ?? bytes(fromSize: str(n, "size"))
                d.revision = str(n, "device_revision")
                d.serial = str(n, "device_serial")
                d.smartStatus = str(n, "smart_status")
                d.trim = yes(n, "spnvme_trim_support")
                d.isInternal = !(yes(n, "detachable_drive") ?? false) && !(yes(n, "removable_media") ?? false)
                d.protocolName = "NVMe"
                out.append(d)
            }
        }
        return out
    }

    // MARK: SPUSBDataType / SPUSBHostDataType

    /// Devices of the legacy SPUSBDataType tree (buses themselves are skipped).
    public static func usb(_ json: Data) -> [BusDevice] {
        var out: [BusDevice] = []
        func walk(_ list: [[String: Any]], depth: Int) {
            for n in list {
                if depth > 0 {
                    var d = BusDevice(name: str(n, "_name") ?? "USB device")
                    d.vendor = str(n, "manufacturer") ?? str(n, "USBDeviceKeyVendorName")
                    d.speed = pretty(str(n, "device_speed")) ?? str(n, "USBDeviceKeyLinkSpeed")
                    d.serial = str(n, "serial_num") ?? str(n, "USBDeviceKeySerialNumber")
                    d.builtIn = (str(n, "Built-in_Device") ?? "").lowercased() == "yes"
                    d.bus = "USB"
                    d.depth = depth - 1
                    out.append(d)
                }
                walk(n["_items"] as? [[String: Any]] ?? [], depth: depth + 1)
            }
        }
        walk(items(json, "SPUSBDataType"), depth: 0)
        walk(items(json, "SPUSBHostDataType"), depth: 0)
        return out
    }

    // MARK: SPThunderboltDataType

    /// Devices connected over Thunderbolt/USB4 (the Mac's own controllers are skipped).
    public static func thunderbolt(_ json: Data) -> [BusDevice] {
        var out: [BusDevice] = []
        func walk(_ list: [[String: Any]], depth: Int) {
            for n in list {
                if depth > 0 {
                    var d = BusDevice(name: str(n, "device_name_key") ?? str(n, "_name") ?? "Thunderbolt device")
                    d.vendor = str(n, "vendor_name_key")
                    d.speed = str(n, "mode_key") ?? (n["receptacle_upstream_ambiguous_tag"] as? [String: Any]).flatMap { str($0, "current_speed_key") }
                    d.serial = str(n, "switch_uid_key")
                    d.bus = "Thunderbolt"
                    d.depth = depth - 1
                    out.append(d)
                }
                walk(n["_items"] as? [[String: Any]] ?? [], depth: depth + 1)
            }
        }
        walk(items(json, "SPThunderboltDataType"), depth: 0)
        return out
    }

    /// The Mac's own Thunderbolt/USB4 ports with their speed and whether something is plugged in.
    public static func thunderboltPorts(_ json: Data) -> [ThunderboltPort] {
        items(json, "SPThunderboltDataType").compactMap { bus in
            guard let r = bus["receptacle_1_tag"] as? [String: Any] else { return nil }
            let id = str(r, "receptacle_id_key") ?? str(bus, "_name") ?? "?"
            let connected = !(str(r, "receptacle_status_key") ?? "").contains("no_devices")
            return ThunderboltPort(id: id, speed: str(r, "current_speed_key"), connected: connected)
        }.sorted { $0.id < $1.id }
    }

    // MARK: SPBluetoothDataType

    public static func bluetoothController(_ json: Data) -> BluetoothInfo? {
        guard let root = items(json, "SPBluetoothDataType").first else { return nil }
        var info = BluetoothInfo()
        if let c = root["controller_properties"] as? [String: Any] {
            info.chipset = str(c, "controller_chipset")
            info.firmware = str(c, "controller_firmwareVersion")
            info.transport = str(c, "controller_transport")
            info.poweredOn = yes(c, "controller_state")
            info.controllerAddress = str(c, "controller_address")
        }
        info.devices = bluetooth(json)
        return info
    }

    public static func bluetooth(_ json: Data) -> [BluetoothDevice] {
        var out: [BluetoothDevice] = []
        for root in items(json, "SPBluetoothDataType") {
            for (key, connected) in [("device_connected", true), ("device_not_connected", false)] {
                for entry in root[key] as? [[String: Any]] ?? [] {
                    for (name, value) in entry {
                        let p = value as? [String: Any] ?? [:]
                        var d = BluetoothDevice(name: name, connected: connected)
                        d.kind = str(p, "device_minorType")
                        d.address = str(p, "device_address")
                        d.firmware = str(p, "device_firmwareVersion")
                        d.serial = str(p, "device_serialNumber")
                        d.battery = int(p, "device_batteryLevelMain") ?? int(p, "device_batteryLevel")
                        out.append(d)
                    }
                }
            }
        }
        return out.sorted { ($0.connected ? 0 : 1, $0.name) < ($1.connected ? 0 : 1, $1.name) }
    }

    // MARK: SPAudioDataType

    public static func audio(_ json: Data) -> [AudioDevice] {
        var out: [AudioDevice] = []
        for group in items(json, "SPAudioDataType") {
            for a in group["_items"] as? [[String: Any]] ?? [] {
                var d = AudioDevice(name: str(a, "_name") ?? "Audio device")
                d.manufacturer = str(a, "coreaudio_device_manufacturer")
                d.inputs = int(a, "coreaudio_device_input")
                d.outputs = int(a, "coreaudio_device_output")
                d.transport = pretty(str(a, "coreaudio_device_transport"))
                d.sampleRate = (a["coreaudio_device_srate"] as? NSNumber)?.doubleValue
                d.defaultInput = yes(a, "coreaudio_default_audio_input_device") ?? false
                d.defaultOutput = yes(a, "coreaudio_default_audio_output_device") ?? false
                out.append(d)
            }
        }
        return out
    }

    // MARK: SPCameraDataType

    public static func cameras(_ json: Data) -> [CameraInfo] {
        items(json, "SPCameraDataType").map { c in
            var cam = CameraInfo(name: str(c, "_name") ?? "Camera")
            cam.model = str(c, "spcamera_model-id")
            cam.uniqueID = str(c, "spcamera_unique-id")
            return cam
        }
    }

    // MARK: SPPowerDataType

    public static func battery(_ json: Data) -> BatteryInfo? {
        guard let b = items(json, "SPPowerDataType").first(where: { str($0, "_name") == "spbattery_information" }) else { return nil }
        var info = BatteryInfo()
        if let c = b["sppower_battery_charge_info"] as? [String: Any] {
            info.percent = (c["sppower_battery_state_of_charge"] as? NSNumber)?.doubleValue
            info.charging = yes(c, "sppower_battery_is_charging")
            info.fullyCharged = yes(c, "sppower_battery_fully_charged")
        }
        if let h = b["sppower_battery_health_info"] as? [String: Any] {
            info.cycleCount = int(h, "sppower_battery_cycle_count")
            info.condition = str(h, "sppower_battery_health")
            if let cap = str(h, "sppower_battery_health_maximum_capacity") { info.healthPercent = Double(cap.filter { $0.isNumber || $0 == "." }) }
        }
        if let m = b["sppower_battery_model_info"] as? [String: Any] { info.serial = str(m, "sppower_battery_serial_number") }
        return info
    }

    public static func power(_ json: Data) -> PowerInfo? {
        let list = items(json, "SPPowerDataType")
        guard !list.isEmpty else { return nil }
        var p = PowerInfo()
        if let ac = list.first(where: { str($0, "_name") == "sppower_ac_charger_information" }) {
            p.adapterWatts = int(ac, "sppower_ac_charger_watts")
            p.adapterName = str(ac, "sppower_ac_charger_name")
            p.adapterConnected = yes(ac, "sppower_battery_charger_connected")
        }
        if let settings = list.first(where: { str($0, "_name") == "sppower_information" }) {
            // The profile of the power source in use decides the current mode.
            let ac = settings["AC Power"] as? [String: Any]
            let batt = settings["Battery Power"] as? [String: Any]
            let current = (ac.flatMap { yes($0, "Current Power Source") } ?? false) ? ac : (batt.flatMap { yes($0, "Current Power Source") } ?? false) ? batt : (ac ?? batt)
            if let current {
                p.lowPowerMode = yes(current, "LowPowerMode")
                p.highPowerMode = yes(current, "HighPowerMode")
            }
        }
        return p
    }

    // MARK: SPAirPortDataType / SPNetworkDataType

    public static func wifi(_ json: Data) -> WiFiInfo? {
        guard let root = items(json, "SPAirPortDataType").first,
              let iface = (root["spairport_airport_interfaces"] as? [[String: Any]])?.first(where: { $0["spairport_wireless_card_type"] != nil || $0["spairport_status_information"] != nil }) else { return nil }
        var w = WiFiInfo()
        w.interface = str(iface, "_name")
        w.connected = (str(iface, "spairport_status_information") ?? "").contains("connected")
        w.supportedPHY = str(iface, "spairport_supported_phymodes")
        w.cardType = str(iface, "spairport_wireless_card_type").map { $0.replacingOccurrences(of: "spairport_wireless_card_type_", with: "") }
        w.countryCode = str(iface, "spairport_wireless_country_code")
        w.macAddress = str(iface, "spairport_wireless_mac_address")
        if let c = iface["spairport_current_network_information"] as? [String: Any] {
            w.phyMode = str(c, "spairport_network_phymode")
            w.channel = str(c, "spairport_network_channel")
            w.rateMbps = (c["spairport_network_rate"] as? NSNumber)?.doubleValue
            w.security = pretty(str(c, "spairport_security_mode"))
            if let name = str(c, "_name"), name != "<redacted>" { w.ssid = name }
            if let sn = str(c, "spairport_signal_noise") {
                let nums = sn.components(separatedBy: "/").compactMap { Int($0.filter { $0.isNumber || $0 == "-" }) }
                if nums.count == 2 { w.rssi = nums[0]; w.noise = nums[1] }
            }
        }
        return w
    }

    public static func networkServices(_ json: Data) -> [NetworkInterfaceInfo] {
        items(json, "SPNetworkDataType").compactMap { s in
            guard let bsd = str(s, "interface") else { return nil }
            var n = NetworkInterfaceInfo(name: str(s, "_name") ?? bsd, bsdName: bsd)
            n.kind = str(s, "type")
            if let eth = s["Ethernet"] as? [String: Any] { n.macAddress = str(eth, "MAC Address") }
            if let ip = s["ip_address"] as? [String] { n.ipv4 = ip }
            return n
        }
    }

    // MARK: SPSoftwareDataType / SPiBridgeDataType

    public static func software(_ json: Data) -> (os: OSInfo, localHostName: String?, sip: Bool?)? {
        guard let s = items(json, "SPSoftwareDataType").first else { return nil }
        var os = OSInfo()
        if let v = str(s, "os_version") {
            // "macOS 27.2.1 (26B131)"
            let scanner = v.replacingOccurrences(of: "macOS", with: "").trimmingCharacters(in: .whitespaces)
            let parts = scanner.components(separatedBy: "(")
            os.productVersion = parts.first?.trimmingCharacters(in: .whitespaces)
            if parts.count > 1 { os.build = parts[1].replacingOccurrences(of: ")", with: "").trimmingCharacters(in: .whitespaces) }
        }
        os.kernel = str(s, "kernel_version")
        os.bootVolume = str(s, "boot_volume")
        os.bootMode = str(s, "boot_mode").map { $0.replacingOccurrences(of: "_boot", with: "") }
        if let vm = str(s, "secure_vm") { os.secureVM = vm.contains("enabled") }
        var sip: Bool?
        if let i = str(s, "system_integrity") { sip = i.contains("enabled") }
        return (os, str(s, "local_host_name"), sip)
    }

    public static func secureBoot(_ json: Data) -> String? {
        guard let b = items(json, "SPiBridgeDataType").first else { return nil }
        return str(b, "ibridge_secure_boot")
    }
}
