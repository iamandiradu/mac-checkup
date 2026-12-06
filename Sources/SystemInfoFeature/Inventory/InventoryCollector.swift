import Foundation
import AppKit
import CheckupCore
import IOKit
import Metal
import CoreAudio
import CoreWLAN
import AVFoundation
import SystemConfiguration

/// Collects the inventory. `fast()` uses cheap APIs only (well under a second) so the page can show the
/// header at once; `slow(types:)` runs `system_profiler -json` per data type in parallel and merges the result.
public enum InventoryCollector {

    /// Data types read in the background, one process each (so one slow type cannot hide the others).
    public static let slowTypes = [
        "SPHardwareDataType", "SPMemoryDataType", "SPNVMeDataType", "SPStorageDataType", "SPDisplaysDataType",
        "SPPowerDataType", "SPAirPortDataType", "SPNetworkDataType", "SPBluetoothDataType", "SPUSBDataType",
        "SPUSBHostDataType", "SPThunderboltDataType", "SPAudioDataType", "SPCameraDataType", "SPiBridgeDataType",
        "SPSoftwareDataType",
    ]
    public static let slowTimeout: TimeInterval = 20

    // MARK: fast facts

    public static func fast() async -> HardwareInventory {
        var inv = HardwareInventory()
        let mi = MachineInfo.current
        inv.osBuild = Sysctl.string("kern.osversion") ?? ""
        inv.machine.modelIdentifier = mi.modelIdentifier
        inv.machine.formFactor = mi.formFactor.rawValue
        inv.machine.marketingName = ModelTable.marketingName(identifier: mi.modelIdentifier, productName: mi.marketingName, machineName: nil)
        inv.machine.serial = IORegistry.platformExpertString("IOPlatformSerialNumber")
        inv.machine.platformUUID = IORegistry.platformExpertString("IOPlatformUUID")
        inv.machine.computerName = SCDynamicStoreCopyComputerName(nil, nil) as String?
        inv.machine.localHostName = SCDynamicStoreCopyLocalHostName(nil) as String?
        inv.machine.chipType = mi.chipName

        inv.chip = chipFacts(mi)
        inv.memory.totalBytes = mi.physicalMemoryBytes
        if let dev = MTLCreateSystemDefaultDevice() {
            var g = GPUInfo(name: dev.name)
            g.unifiedMemory = dev.hasUnifiedMemory
            g.workingSetBytes = dev.recommendedMaxWorkingSetSize
            g.metalFamily = metalFamily(dev)
            inv.graphics = [g]
            inv.memory.gpuWorkingSetBytes = dev.recommendedMaxWorkingSetSize
        }
        inv.displays = await MainActor.run { screens() }
        inv.network = interfaces()
        inv.wifi = coreWLAN()
        inv.audio = coreAudioDevices()
        inv.cameras = cameraDevices()
        if let b = BatteryReader.read() {
            var info = BatteryInfo()
            info.percent = b.percent
            info.healthPercent = b.healthPercent
            info.cycleCount = b.cycleCount
            info.designCycleCount = b.designCycleCount
            info.charging = b.isCharging
            info.fullyCharged = b.fullyCharged
            info.temperatureCelsius = b.temperatureCelsius
            inv.battery = info
            var p = PowerInfo()
            p.adapterWatts = b.adapterWatts
            p.adapterName = b.adapterName
            p.adapterConnected = b.externalConnected
            inv.power = p
        }
        if inv.power == nil { inv.power = PowerInfo() }
        inv.power?.lowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled

        inv.os.productVersion = Sysctl.string("kern.osproductversion")
        inv.os.build = Sysctl.string("kern.osversion")
        inv.os.kernel = Sysctl.string("kern.osrelease").map { "Darwin \($0)" }
        inv.os.bootTime = mi.bootTime
        inv.os.setupDate = (try? FileManager.default.attributesOfItem(atPath: "/var/db/.AppleSetupDone"))?[.modificationDate] as? Date
        if let last = InstallHistory.read() { inv.os.lastUpdate = last.date; inv.os.lastUpdateName = last.name }
        inv.protection = await protection()
        for t in slowTypes { inv.slow[t] = .pending }
        return inv
    }

    static func chipFacts(_ mi: MachineInfo) -> ChipInfo {
        var c = ChipInfo()
        c.name = mi.chipName
        c.performanceCores = Sysctl.int("hw.perflevel0.physicalcpu") ?? mi.performanceCores
        c.efficiencyCores = (Sysctl.int("hw.nperflevels") ?? 1) > 1 ? (Sysctl.int("hw.perflevel1.physicalcpu") ?? mi.efficiencyCores) : 0
        c.totalCores = Sysctl.int("hw.physicalcpu") ?? mi.logicalCores
        c.l1dPerformance = Sysctl.int("hw.perflevel0.l1dcachesize")
        c.l2Performance = Sysctl.int("hw.perflevel0.l2cachesize")
        c.l1dEfficiency = Sysctl.int("hw.perflevel1.l1dcachesize")
        c.l2Efficiency = Sysctl.int("hw.perflevel1.l2cachesize")
        let dvfs = DVFSTables.current
        c.maxPerformanceMHz = dvfs.performance.max()
        c.maxEfficiencyMHz = dvfs.efficiency.max()
        c.neuralEngineCores = ChipFacts.neuralEngineCores(chipName: mi.chipName)
        return c
    }

    static func metalFamily(_ dev: MTLDevice) -> String? {
        if #available(macOS 26.0, *), dev.supportsFamily(.metal4) { return "Metal 4" }
        if dev.supportsFamily(.metal3) { return "Metal 3" }
        return nil
    }

    // MARK: displays (NSScreen)

    @MainActor
    static func screens() -> [DisplayInfo] {
        NSScreen.screens.enumerated().map { idx, s in
            var d = DisplayInfo(name: s.localizedName)
            let id = (s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
            d.builtIn = id != 0 && CGDisplayIsBuiltin(id) != 0
            d.main = idx == 0
            d.resolution = "\(Int(s.frame.width)) x \(Int(s.frame.height))"
            d.scale = Double(s.backingScaleFactor)
            d.pixels = "\(Int(s.frame.width * s.backingScaleFactor)) x \(Int(s.frame.height * s.backingScaleFactor))"
            if s.maximumFramesPerSecond > 0 { d.refreshHz = Double(s.maximumFramesPerSecond) }
            let edr = Double(s.maximumPotentialExtendedDynamicRangeColorComponentValue)
            d.maxEDR = edr
            d.hdr = edr > 1.0
            d.colorSpace = s.colorSpace?.localizedName
            return d
        }
    }

    // MARK: network (getifaddrs)

    static func interfaces() -> [NetworkInterfaceInfo] {
        var list: [String: NetworkInterfaceInfo] = [:]
        var order: [String] = []
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return [] }
        defer { freeifaddrs(head) }
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let p = cursor {
            defer { cursor = p.pointee.ifa_next }
            let name = String(cString: p.pointee.ifa_name)
            guard name.hasPrefix("en") || name.hasPrefix("bridge") else { continue }
            if list[name] == nil { list[name] = NetworkInterfaceInfo(name: name, bsdName: name); order.append(name) }
            let up = (Int32(p.pointee.ifa_flags) & IFF_UP) != 0 && (Int32(p.pointee.ifa_flags) & IFF_RUNNING) != 0
            guard let addr = p.pointee.ifa_addr else { continue }
            switch Int32(addr.pointee.sa_family) {
            case AF_LINK:
                addr.withMemoryRebound(to: sockaddr_dl.self, capacity: 1) { dl in
                    let len = Int(dl.pointee.sdl_alen)
                    guard len == 6 else { return }
                    // The address follows the interface name inside sdl_data, which can run past the
                    // 12-byte tuple declared in Swift, so read through a raw pointer.
                    guard let dataOffset = MemoryLayout<sockaddr_dl>.offset(of: \sockaddr_dl.sdl_data) else { return }
                    let base = UnsafeRawPointer(dl).advanced(by: dataOffset + Int(dl.pointee.sdl_nlen))
                    let mac = (0..<6).map { String(format: "%02x", base.load(fromByteOffset: $0, as: UInt8.self)) }.joined(separator: ":")
                    list[name]?.macAddress = mac
                }
            case AF_INET, AF_INET6:
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                let len = socklen_t(addr.pointee.sa_family == UInt8(AF_INET) ? MemoryLayout<sockaddr_in>.size : MemoryLayout<sockaddr_in6>.size)
                if getnameinfo(addr, len, &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                    let ip = String(cString: host)
                    if addr.pointee.sa_family == UInt8(AF_INET) { list[name]?.ipv4.append(ip) } else { list[name]?.ipv6.append(ip) }
                    if up { list[name]?.active = true }
                }
            default: break
            }
        }
        return order.compactMap { list[$0] }
    }

    // MARK: Wi-Fi (CoreWLAN)

    static func coreWLAN() -> WiFiInfo? {
        guard let iface = CWWiFiClient.shared().interface() else { return nil }
        var w = WiFiInfo()
        w.interface = iface.interfaceName
        w.macAddress = iface.hardwareAddress()
        let phy = iface.activePHYMode()
        w.phyMode = phyName(phy)
        w.connected = phy != .modeNone && iface.powerOn()
        if let ch = iface.wlanChannel() {
            let band: String
            switch ch.channelBand {
            case .band2GHz: band = "2GHz"
            case .band5GHz: band = "5GHz"
            case .band6GHz: band = "6GHz"
            default: band = ""
            }
            w.channel = band.isEmpty ? "\(ch.channelNumber)" : "\(ch.channelNumber) (\(band))"
        }
        let rate = iface.transmitRate()
        if rate > 0 { w.rateMbps = rate }
        let rssi = iface.rssiValue()
        if rssi != 0 { w.rssi = rssi; w.noise = iface.noiseMeasurement() }
        w.ssid = iface.ssid()
        w.countryCode = iface.countryCode()
        return w
    }

    static func phyName(_ m: CWPHYMode) -> String? {
        switch m {
        case .mode11a: return "802.11a"
        case .mode11b: return "802.11b"
        case .mode11g: return "802.11g"
        case .mode11n: return "802.11n"
        case .mode11ac: return "802.11ac"
        case .mode11ax: return "802.11ax"
        default:
            // 802.11be (Wi-Fi 7) is raw value 7 on recent SDKs.
            return m.rawValue == 7 ? "802.11be" : nil
        }
    }

    // MARK: audio (Core Audio)

    static func coreAudioDevices() -> [AudioDevice] {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids) == noErr else { return [] }
        let defIn = defaultDevice(kAudioHardwarePropertyDefaultInputDevice)
        let defOut = defaultDevice(kAudioHardwarePropertyDefaultOutputDevice)
        return ids.compactMap { id -> AudioDevice? in
            guard let name = cfString(id, kAudioObjectPropertyName) else { return nil }
            var d = AudioDevice(name: name)
            d.manufacturer = cfString(id, kAudioObjectPropertyManufacturer)
            d.inputs = channelCount(id, scope: kAudioObjectPropertyScopeInput)
            d.outputs = channelCount(id, scope: kAudioObjectPropertyScopeOutput)
            d.transport = transportName(id)
            d.defaultInput = id == defIn
            d.defaultOutput = id == defOut
            var rate: Float64 = 0; var rs = UInt32(MemoryLayout<Float64>.size)
            var ra = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyNominalSampleRate, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            if AudioObjectGetPropertyData(id, &ra, 0, nil, &rs, &rate) == noErr, rate > 0 { d.sampleRate = rate }
            if (d.inputs ?? 0) == 0 && (d.outputs ?? 0) == 0 { return nil }
            return d
        }
    }

    static func defaultDevice(_ selector: AudioObjectPropertySelector) -> AudioDeviceID {
        var addr = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var id: AudioDeviceID = 0; var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        _ = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id)
        return id
    }

    static func cfString(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var addr = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &value) == noErr, let v = value else { return nil }
        return v.takeRetainedValue() as String
    }

    static func channelCount(_ id: AudioObjectID, scope: AudioObjectPropertyScope) -> Int {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamConfiguration, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    static func transportName(_ id: AudioObjectID) -> String? {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyTransportType, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var t: UInt32 = 0; var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &t) == noErr else { return nil }
        switch t {
        case kAudioDeviceTransportTypeBuiltIn: return "Built-in"
        case kAudioDeviceTransportTypeUSB: return "USB"
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: return "Bluetooth"
        case kAudioDeviceTransportTypeHDMI: return "HDMI"
        case kAudioDeviceTransportTypeDisplayPort: return "DisplayPort"
        case kAudioDeviceTransportTypeThunderbolt: return "Thunderbolt"
        case kAudioDeviceTransportTypeAirPlay: return "AirPlay"
        case kAudioDeviceTransportTypeVirtual, kAudioDeviceTransportTypeAggregate: return "Virtual"
        default: return nil
        }
    }

    // MARK: cameras (listing only, no capture)

    static func cameraDevices() -> [CameraInfo] {
        let session = AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera], mediaType: .video, position: .unspecified)
        return session.devices.map { d in
            var c = CameraInfo(name: d.localizedName)
            c.model = d.modelID
            c.uniqueID = d.uniqueID
            return c
        }
    }

    // MARK: protection

    static func protection() async -> ProtectionInfo {
        async let sip = CommandRunner.run("/usr/bin/csrutil", ["status"], timeout: 5)
        async let fv = CommandRunner.run("/usr/bin/fdesetup", ["status"], timeout: 5)
        async let fw = CommandRunner.run("/usr/libexec/ApplicationFirewall/socketfilterfw", ["--getglobalstate"], timeout: 5)
        async let gk = CommandRunner.run("/usr/sbin/spctl", ["--status"], timeout: 5)
        var p = ProtectionInfo()
        let (a, b, c, d) = await (sip, fv, fw, gk)
        p.sip = ProtectionParser.sip(a.stdout + a.stderr)
        p.fileVault = ProtectionParser.fileVault(b.stdout + b.stderr)
        p.firewall = ProtectionParser.firewall(c.stdout + c.stderr)
        p.gatekeeper = ProtectionParser.gatekeeper(d.stdout + d.stderr)
        return p
    }

    // MARK: slow facts (system_profiler)

    /// Runs one data type. Returns the JSON data, or the failure status.
    public static func profile(_ type: String, timeout: TimeInterval = slowTimeout) async -> (Data?, SlowStatus) {
        let r = await CommandRunner.run("/usr/sbin/system_profiler", ["-json", "-timeout", String(Int(timeout)), type], timeout: timeout + 5)
        if r.timedOut { return (nil, .timedOut) }
        guard r.exitCode == 0, !r.stdout.isEmpty else { return (nil, .failed) }
        return (Data(r.stdout.utf8), .ok)
    }

    /// Reads the given data types in parallel and returns each result as soon as possible through `merge`.
    public static func slow(types: [String] = slowTypes, merge: @escaping (String, Data?, SlowStatus) async -> Void) async {
        await withTaskGroup(of: (String, Data?, SlowStatus).self) { group in
            for t in types { group.addTask { let (d, s) = await profile(t); return (t, d, s) } }
            for await (t, d, s) in group { await merge(t, d, s) }
        }
    }

    /// Pure merge of one data type's JSON into an inventory.
    public static func apply(_ type: String, json: Data, to inv: inout HardwareInventory) {
        let P = SystemProfilerParser.self
        switch type {
        case "SPHardwareDataType":
            guard let m = P.hardware(json) else { return }
            let keepProduct = inv.machine.marketingName
            inv.machine.machineName = m.machineName
            inv.machine.modelIdentifier = m.modelIdentifier ?? inv.machine.modelIdentifier
            inv.machine.modelNumber = m.modelNumber
            inv.machine.serial = m.serial ?? inv.machine.serial
            inv.machine.platformUUID = m.platformUUID ?? inv.machine.platformUUID
            inv.machine.provisioningUDID = m.provisioningUDID
            inv.machine.bootROM = m.bootROM
            inv.machine.chipType = m.chipType ?? inv.machine.chipType
            inv.machine.memoryText = m.memoryText
            inv.machine.activationLock = m.activationLock
            let tableName = ModelTable.marketingName(identifier: inv.machine.modelIdentifier, productName: nil, machineName: m.machineName)
            if keepProduct == nil || keepProduct == inv.machine.modelIdentifier { inv.machine.marketingName = tableName }
            if let pc = P.processorCounts(json) {
                inv.chip.totalCores = pc.total
                if inv.chip.performanceCores == nil { inv.chip.performanceCores = pc.performance }
                if inv.chip.efficiencyCores == nil { inv.chip.efficiencyCores = pc.efficiency }
            }
        case "SPMemoryDataType":
            if let m = P.memory(json) {
                inv.memory.type = m.type
                inv.memory.manufacturer = m.manufacturer
                if inv.memory.totalBytes == nil { inv.memory.totalBytes = m.totalBytes }
            }
        case "SPNVMeDataType":
            let list = P.nvme(json)
            if !list.isEmpty { inv.drives = list }
        case "SPStorageDataType":
            inv.storage = P.storage(json)
        case "SPDisplaysDataType":
            let gpus = P.gpus(json)
            if !gpus.isEmpty {
                let fastGPU = inv.graphics.first
                inv.graphics = gpus.map { g in
                    var g = g
                    g.unifiedMemory = fastGPU?.unifiedMemory ?? true
                    g.workingSetBytes = fastGPU?.workingSetBytes
                    if g.metalFamily == nil { g.metalFamily = fastGPU?.metalFamily }
                    return g
                }
                if inv.chip.gpuCores == nil { inv.chip.gpuCores = gpus.first?.cores }
            }
            let profiled = P.displays(json)
            if !profiled.isEmpty { inv.displays = mergeDisplays(fast: inv.displays, profiled: profiled) }
        case "SPPowerDataType":
            if let b = P.battery(json) {
                var cur = inv.battery ?? BatteryInfo()
                cur.condition = b.condition ?? cur.condition
                cur.serial = b.serial
                cur.cycleCount = cur.cycleCount ?? b.cycleCount
                cur.percent = cur.percent ?? b.percent
                if cur.healthPercent == nil { cur.healthPercent = b.healthPercent }
                inv.battery = cur
            }
            if let p = P.power(json) {
                var cur = inv.power ?? PowerInfo()
                cur.adapterWatts = cur.adapterWatts ?? p.adapterWatts
                cur.adapterName = cur.adapterName ?? p.adapterName
                cur.adapterConnected = cur.adapterConnected ?? p.adapterConnected
                cur.highPowerMode = p.highPowerMode
                if cur.lowPowerMode == nil { cur.lowPowerMode = p.lowPowerMode }
                inv.power = cur
            }
        case "SPAirPortDataType":
            if let w = P.wifi(json) {
                var cur = inv.wifi ?? WiFiInfo()
                cur.interface = cur.interface ?? w.interface
                cur.connected = cur.connected || w.connected
                cur.phyMode = w.phyMode ?? cur.phyMode
                cur.channel = w.channel ?? cur.channel
                cur.rateMbps = cur.rateMbps ?? w.rateMbps
                cur.rssi = cur.rssi ?? w.rssi
                cur.noise = cur.noise ?? w.noise
                cur.security = w.security
                cur.supportedPHY = w.supportedPHY
                cur.cardType = w.cardType
                cur.countryCode = cur.countryCode ?? w.countryCode
                cur.macAddress = cur.macAddress ?? w.macAddress
                cur.ssid = cur.ssid ?? w.ssid
                inv.wifi = cur
            }
        case "SPNetworkDataType":
            let services = P.networkServices(json)
            inv.network = mergeInterfaces(fast: inv.network, services: services)
        case "SPBluetoothDataType":
            inv.bluetooth = P.bluetoothController(json)
        case "SPUSBDataType", "SPUSBHostDataType":
            // Both trees describe the same devices; the newer USB host tree wins when it lists any.
            let found = P.usb(json)
            if type == "SPUSBHostDataType" { if !found.isEmpty { inv.usb = found } }
            else if inv.usb.isEmpty { inv.usb = found }
        case "SPThunderboltDataType":
            inv.thunderbolt = P.thunderbolt(json)
            inv.thunderboltPorts = P.thunderboltPorts(json)
        case "SPAudioDataType":
            let list = P.audio(json)
            if !list.isEmpty { inv.audio = list }
        case "SPCameraDataType":
            let list = P.cameras(json)
            if !list.isEmpty { inv.cameras = list }
        case "SPiBridgeDataType":
            inv.protection.secureBoot = P.secureBoot(json)
        case "SPSoftwareDataType":
            if let s = P.software(json) {
                inv.os.bootVolume = s.os.bootVolume
                inv.os.bootMode = s.os.bootMode
                inv.os.secureVM = s.os.secureVM
                inv.os.kernel = s.os.kernel ?? inv.os.kernel
                if inv.protection.sip == nil { inv.protection.sip = s.sip }
                if inv.machine.localHostName == nil { inv.machine.localHostName = s.localHostName }
            }
        default: break
        }
    }

    /// system_profiler gives types and connection; NSScreen gives refresh, HDR and scale. Matched by name, else by order.
    static func mergeDisplays(fast: [DisplayInfo], profiled: [DisplayInfo]) -> [DisplayInfo] {
        profiled.enumerated().map { idx, p in
            var d = p
            let match = fast.first(where: { $0.builtIn == p.builtIn && ($0.name == p.name || p.builtIn) }) ?? (idx < fast.count ? fast[idx] : nil)
            if let f = match {
                d.refreshHz = d.refreshHz ?? f.refreshHz
                d.hdr = f.hdr ?? d.hdr
                d.maxEDR = f.maxEDR
                d.scale = f.scale
                d.colorSpace = f.colorSpace
                if d.builtIn, f.name != "Color LCD" { d.name = f.name }
            }
            return d
        }
    }

    /// Service names from SPNetworkDataType on top of getifaddrs addresses.
    static func mergeInterfaces(fast: [NetworkInterfaceInfo], services: [NetworkInterfaceInfo]) -> [NetworkInterfaceInfo] {
        var out: [NetworkInterfaceInfo] = []
        for s in services {
            var n = fast.first(where: { $0.bsdName == s.bsdName }) ?? s
            n.name = s.name
            n.kind = s.kind
            if n.macAddress == nil { n.macAddress = s.macAddress }
            if n.ipv4.isEmpty { n.ipv4 = s.ipv4 }
            out.append(n)
        }
        // Interfaces with an address but no network service (rare) stay visible.
        for f in fast where !out.contains(where: { $0.bsdName == f.bsdName }) && f.active { out.append(f) }
        return out
    }
}
