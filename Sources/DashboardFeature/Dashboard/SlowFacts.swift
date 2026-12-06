import Foundation
import AppKit
import Metal
import SystemConfiguration
import CoreWLAN
import CheckupCore

/// Readers for the Dashboard's slow facts (volumes, network link, GPU/display). They run off the main
/// thread except `gpuFacts`, which touches NSScreen. Parsing is split into pure functions for tests.
enum SlowFacts {

    // MARK: Volumes

    static func volumes() -> [VolumeUsage] {
        let keys: [URLResourceKey] = [.volumeNameKey, .volumeLocalizedNameKey, .volumeTotalCapacityKey,
                                      .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey,
                                      .volumeIsInternalKey, .volumeIsRootFileSystemKey, .volumeIsBrowsableKey]
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        var out: [VolumeUsage] = []
        for url in urls {
            guard let v = try? url.resourceValues(forKeys: Set(keys)) else { continue }
            if url.path.hasPrefix("/System/Volumes/") { continue }
            if v.volumeIsBrowsable == false { continue }
            guard let total = v.volumeTotalCapacity, total > 0 else { continue }
            let important = v.volumeAvailableCapacityForImportantUsage.map { Int64($0) }
            let plain = v.volumeAvailableCapacity.map { Int64($0) }
            let available = max(0, important ?? plain ?? 0)
            out.append(VolumeUsage(name: v.volumeLocalizedName ?? v.volumeName ?? url.lastPathComponent,
                                   path: url.path,
                                   totalBytes: UInt64(total), availableBytes: UInt64(min(Int64(total), available)),
                                   isInternal: v.volumeIsInternal ?? false,
                                   isBoot: v.volumeIsRootFileSystem ?? (url.path == "/")))
        }
        return sortVolumes(out)
    }

    /// Boot volume first, then internal, then by name.
    static func sortVolumes(_ list: [VolumeUsage]) -> [VolumeUsage] {
        list.sorted {
            if $0.isBoot != $1.isBoot { return $0.isBoot }
            if $0.isInternal != $1.isInternal { return $0.isInternal }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    // MARK: Network link

    static func linkFacts() -> LinkFacts? {
        guard let store = SCDynamicStoreCreate(nil, "MacCheckup.Dashboard" as CFString, nil, nil) else { return nil }
        let global = SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv4" as CFString) as? [String: Any]
        let dns = SCDynamicStoreCopyValue(store, "State:/Network/Global/DNS" as CFString) as? [String: Any]
        guard let primary = global?["PrimaryInterface"] as? String else {
            return LinkFacts(interface: "—", kind: .other, displayName: nil, ipv4: nil, router: nil, dns: [], mac: nil, rssi: nil, ssid: nil, connected: false)
        }
        let ifIPv4 = SCDynamicStoreCopyValue(store, "State:/Network/Interface/\(primary)/IPv4" as CFString) as? [String: Any]
        var facts = parseLink(primary: primary, global: global, dns: dns, interfaceIPv4: ifIPv4)

        // Type, display name and MAC from SystemConfiguration's interface list.
        if let all = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface],
           let iface = all.first(where: { (SCNetworkInterfaceGetBSDName($0) as String?) == primary }) {
            let type = SCNetworkInterfaceGetInterfaceType(iface) as String?
            let name = SCNetworkInterfaceGetLocalizedDisplayName(iface) as String?
            facts.kind = linkKind(type: type, displayName: name, bsdName: primary)
            facts.displayName = name
            facts.mac = SCNetworkInterfaceGetHardwareAddressString(iface) as String?
        } else if primary.hasPrefix("utun") || primary.hasPrefix("ipsec") {
            facts.kind = .other
            facts.displayName = "VPN"
        }
        if facts.kind == .wifi, let wifi = CWWiFiClient.shared().interface(withName: primary) {
            let rssi = wifi.rssiValue()
            facts.rssi = rssi < 0 ? rssi : nil
            facts.ssid = wifi.ssid()     // nil without Location permission: shown as "Wi-Fi" only
        }
        return facts
    }

    /// Pure: builds the link facts from SCDynamicStore dictionaries.
    static func parseLink(primary: String, global: [String: Any]?, dns: [String: Any]?, interfaceIPv4: [String: Any]?) -> LinkFacts {
        let router = global?["Router"] as? String
        let servers = (dns?["ServerAddresses"] as? [String]) ?? []
        let ip = (interfaceIPv4?["Addresses"] as? [String])?.first
        return LinkFacts(interface: primary, kind: primary.hasPrefix("utun") ? .other : .ethernet, displayName: nil,
                         ipv4: ip, router: router, dns: servers, mac: nil, rssi: nil, ssid: nil, connected: ip != nil || router != nil)
    }

    /// Pure: SystemConfiguration interface type → kind.
    static func linkKind(type: String?, displayName: String?, bsdName: String) -> LinkFacts.Kind {
        if type == (kSCNetworkInterfaceTypeIEEE80211 as String) { return .wifi }
        if let n = displayName?.lowercased(), n.contains("thunderbolt") { return .thunderbolt }
        if type == (kSCNetworkInterfaceTypeWWAN as String) { return .cellular }
        if type == (kSCNetworkInterfaceTypeEthernet as String) { return .ethernet }
        if bsdName.hasPrefix("bridge") { return .thunderbolt }
        return .other
    }

    // MARK: GPU / display

    /// Metal device and GPU core count (Metal and IORegistry: safe and better off the main thread).
    static func gpuDeviceFacts() -> GPUFacts {
        var f = GPUFacts()
        if let device = MTLCreateSystemDefaultDevice() {
            f.deviceName = device.name
            f.allocatedBytes = UInt64(device.currentAllocatedSize)
        }
        if let accel = IORegistry.allProperties(className: "AGXAccelerator").first,
           let cores = (accel["gpu-core-count"] as? NSNumber)?.intValue, cores > 0 {
            f.coreCount = cores
        }
        f.osBuild = Sysctl.string("kern.osversion")
        return f
    }

    @MainActor
    static func gpuFacts() -> GPUFacts { addDisplayFacts(to: gpuDeviceFacts()) }

    /// Built-in (or main) display resolution and refresh rate. NSScreen: main thread only.
    @MainActor
    static func addDisplayFacts(to facts: GPUFacts) -> GPUFacts {
        var f = facts
        f.resolution = nil; f.displayName = nil; f.refreshHz = nil
        let screens = NSScreen.screens
        let builtIn = screens.first { screen in
            (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber).map { CGDisplayIsBuiltin($0.uint32Value) != 0 } ?? false
        }
        if let screen = builtIn ?? NSScreen.main ?? screens.first {
            let scale = screen.backingScaleFactor
            f.resolution = resolutionText(width: screen.frame.width * scale, height: screen.frame.height * scale)
            f.displayName = screen.localizedName
            let hz = screen.maximumFramesPerSecond
            if hz > 0 { f.refreshHz = hz; f.resolution = (f.resolution ?? "") + " · \(hz) Hz" }
        }
        return f
    }

    static func resolutionText(width: CGFloat, height: CGFloat) -> String {
        "\(Int(width.rounded())) × \(Int(height.rounded()))"
    }
}
