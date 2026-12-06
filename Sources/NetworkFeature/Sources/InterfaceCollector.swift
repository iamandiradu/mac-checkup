import Foundation
import Darwin
import SystemConfiguration
import CheckupCore

enum InterfaceKind: String, Codable, Equatable, Sendable {
    case wifi, ethernet, thunderbolt, bridge, usbTethering, vpn, bluetooth, loopback, other

    var symbol: String {
        switch self {
        case .wifi: "wifi"
        case .ethernet: "cable.connector"
        case .thunderbolt, .bridge: "bolt.horizontal"
        case .usbTethering: "iphone"
        case .vpn: "lock.shield"
        case .bluetooth: "dot.radiowaves.left.and.right"
        case .loopback, .other: "network"
        }
    }

    var title: String {
        switch self {
        case .wifi: L.s("net.kind.wifi", "Wi-Fi")
        case .ethernet: L.s("net.kind.ethernet", "Ethernet")
        case .thunderbolt: L.s("net.kind.thunderbolt", "Thunderbolt")
        case .bridge: L.s("net.kind.bridge", "Thunderbolt Bridge")
        case .usbTethering: L.s("net.kind.usb", "iPhone / USB")
        case .vpn: L.s("net.kind.vpn", "VPN (virtual)")
        case .bluetooth: L.s("net.kind.bluetooth", "Bluetooth")
        case .loopback: L.s("net.kind.loopback", "Loopback")
        case .other: L.s("net.kind.other", "Other")
        }
    }
}

struct InterfaceInfo: Identifiable, Codable, Equatable {
    var id: String                // BSD name, e.g. en0
    var displayName: String
    var kind: InterfaceKind
    var isUp: Bool
    var isPrimary: Bool
    var ipv4: [String]
    var ipv6: [String]
    var mac: String?
    var router: String?
    var dns: [String]
    var linkSpeedMbps: Double?
    var mtu: Int?
    var mask: String? = nil
    var configMethod: String? = nil
    var mediaActive: Bool? = nil   // `status: active/inactive` from ifconfig
    var bytesIn: UInt64? = nil
    var bytesOut: UInt64? = nil
    var isVirtual: Bool { kind == .vpn || kind == .bridge || kind == .loopback }

    enum State { case inUse, up, cableUnplugged, disconnected }

    var state: State {
        if isUp && router != nil && !ipv4.isEmpty { return .inUse }
        if isUp && (!ipv4.isEmpty || !ipv6.filter { !$0.hasPrefix("fe80") }.isEmpty) && mediaActive != false { return .up }
        if (kind == .ethernet || kind == .thunderbolt) && mediaActive == false { return .cableUnplugged }
        return .disconnected
    }

    var stateText: String {
        switch state {
        case .inUse: L.s("net.if.inUse", "In use")
        case .up: L.s("net.if.up", "Up")
        case .cableUnplugged: L.s("net.if.unplugged", "Cable unplugged")
        case .disconnected: L.s("net.if.disconnected", "Disconnected")
        }
    }
}

/// Pure parsers of `networksetup` and `ifconfig` output (unit-tested).
enum NetworksetupParser {
    struct HardwarePort: Equatable { var port: String; var device: String; var mac: String? }

    /// `networksetup -listallhardwareports`.
    static func hardwarePorts(_ text: String) -> [HardwarePort] {
        var out: [HardwarePort] = []
        var port: String?, device: String?, mac: String?
        func flush() { if let p = port, let d = device { out.append(HardwarePort(port: p, device: d, mac: mac)) }; port = nil; device = nil; mac = nil }
        for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("Hardware Port:") { flush(); port = line.dropFirst("Hardware Port:".count).trimmingCharacters(in: .whitespaces) }
            else if line.hasPrefix("Device:") { device = line.dropFirst("Device:".count).trimmingCharacters(in: .whitespaces) }
            else if line.hasPrefix("Ethernet Address:") {
                let v = line.dropFirst("Ethernet Address:".count).trimmingCharacters(in: .whitespaces)
                mac = v == "N/A" || v.isEmpty ? nil : v
            }
        }
        flush()
        return out
    }

    /// `networksetup -listpreferredwirelessnetworks en0` -> SSIDs in preference order.
    static func preferredNetworks(_ text: String) -> [String] {
        text.split(separator: "\n").dropFirst().compactMap { line in
            guard line.hasPrefix("\t") || line.hasPrefix(" ") else { return nil }
            let s = line.trimmingCharacters(in: .whitespaces)
            return s.isEmpty ? nil : s
        }
    }

    /// `networksetup -getMTU en0` -> active MTU.
    static func mtu(_ text: String) -> Int? {
        guard let r = text.range(of: "Active MTU:") else { return nil }
        return Int(text[r.upperBound...].trimmingCharacters(in: .whitespaces).prefix { $0.isNumber })
    }

    /// `ifconfig <if>`: media line -> link speed in Mbps, and status active/inactive.
    static func ifconfigMedia(_ text: String) -> (speedMbps: Double?, active: Bool?) {
        var speed: Double?, active: Bool?
        for raw in text.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("status:") { active = line.contains("active") && !line.contains("inactive") }
            if line.hasPrefix("media:") {
                // "media: autoselect (1000baseT <full-duplex>)" or "media: 10Gbase-T <full-duplex>"
                let scan = line.lowercased()
                if let m = scan.range(of: #"(\d+)(g?)base"#, options: .regularExpression) {
                    let token = String(scan[m])
                    let digits = Double(token.prefix { $0.isNumber }) ?? 0
                    speed = token.contains("gbase") ? digits * 1000 : digits
                }
            }
        }
        return (speed, active)
    }

    /// Interface kind from the hardware-port name and BSD name.
    static func kind(port: String?, bsd: String) -> InterfaceKind {
        let p = (port ?? "").lowercased()
        if bsd == "lo0" { return .loopback }
        if SystemNetwork.isVPNInterface(bsd) { return .vpn }
        if p.contains("wi-fi") || p.contains("airport") { return .wifi }
        if p.contains("bridge") || bsd.hasPrefix("bridge") { return .bridge }
        if p.contains("iphone") || p.contains("ipad") { return .usbTethering }
        if p.contains("bluetooth") { return .bluetooth }
        if p.contains("thunderbolt") && !p.contains("ethernet") { return .thunderbolt }
        if p.contains("ethernet") || p.contains("lan") || p.contains("usb") { return .ethernet }
        return .other
    }
}

/// Collects interfaces: getifaddrs, SCNetworkInterface, SCDynamicStore, link media, 64-bit counters.
enum InterfaceCollector {
    /// 64-bit byte counters per BSD name (sysctl NET_RT_IFLIST2; getifaddrs if_data is 32-bit and wraps).
    static func counters() -> [String: (rx: UInt64, tx: UInt64)] {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var len = 0
        guard sysctl(&mib, 6, nil, &len, nil, 0) == 0, len > 0 else { return [:] }
        var buf = [UInt8](repeating: 0, count: len)
        guard sysctl(&mib, 6, &buf, &len, nil, 0) == 0 else { return [:] }
        var out: [String: (UInt64, UInt64)] = [:]
        buf.withUnsafeBytes { raw in
            var off = 0
            while off + MemoryLayout<if_msghdr>.size <= len {
                let base = raw.baseAddress!.advanced(by: off)
                let hdr = base.loadUnaligned(as: if_msghdr.self)
                if hdr.ifm_msglen == 0 { break }
                if Int32(hdr.ifm_type) == RTM_IFINFO2, off + MemoryLayout<if_msghdr2>.size <= len {
                    let h2 = base.loadUnaligned(as: if_msghdr2.self)
                    var name = [CChar](repeating: 0, count: Int(IF_NAMESIZE) + 1)
                    if if_indextoname(UInt32(h2.ifm_index), &name) != nil {
                        out[String(cString: name)] = (h2.ifm_data.ifi_ibytes, h2.ifm_data.ifi_obytes)
                    }
                }
                off += Int(hdr.ifm_msglen)
            }
        }
        return out
    }

    private struct AddrInfo { var up = false; var running = false; var v4: [String] = []; var v6: [String] = []; var mask: String?; var mac: String?; var mtu: Int? }

    private static func addresses() -> [String: AddrInfo] {
        var out: [String: AddrInfo] = [:]
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [:] }
        defer { freeifaddrs(list) }
        var p: UnsafeMutablePointer<ifaddrs>? = first
        while let cur = p {
            defer { p = cur.pointee.ifa_next }
            let name = String(cString: cur.pointee.ifa_name)
            var info = out[name] ?? AddrInfo()
            let flags = Int32(cur.pointee.ifa_flags)
            info.up = info.up || flags & IFF_UP != 0
            info.running = info.running || flags & IFF_RUNNING != 0
            if let sa = cur.pointee.ifa_addr {
                switch Int32(sa.pointee.sa_family) {
                case AF_INET:
                    let s = ICMPPinger.numericHost(sa, socklen_t(sa.pointee.sa_len))
                    if !s.isEmpty { info.v4.append(s) }
                    if let m = cur.pointee.ifa_netmask { info.mask = ICMPPinger.numericHost(m, socklen_t(MemoryLayout<sockaddr_in>.size)) }
                case AF_INET6:
                    let s = ICMPPinger.numericHost(sa, socklen_t(sa.pointee.sa_len))
                    if !s.isEmpty { info.v6.append(s) }
                case AF_LINK:
                    sa.withMemoryRebound(to: sockaddr_dl.self, capacity: 1) { dl in
                        let alen = Int(dl.pointee.sdl_alen), nlen = Int(dl.pointee.sdl_nlen)
                        if alen == 6 {
                            withUnsafeBytes(of: dl.pointee.sdl_data) { data in
                                let bytes = (0..<6).map { data[nlen + $0] }
                                if bytes.contains(where: { $0 != 0 }) { info.mac = bytes.map { String(format: "%02x", $0) }.joined(separator: ":") }
                            }
                        }
                    }
                    if let d = cur.pointee.ifa_data {
                        info.mtu = Int(d.assumingMemoryBound(to: if_data.self).pointee.ifi_mtu)
                    }
                default: break
                }
            }
            out[name] = info
        }
        return out
    }

    /// SystemConfiguration names and types: BSD name -> (display name, hardware type).
    private static func scInterfaces() -> [String: (name: String, type: String)] {
        var out: [String: (String, String)] = [:]
        guard let all = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] else { return [:] }
        for i in all {
            guard let bsd = SCNetworkInterfaceGetBSDName(i) as String? else { continue }
            let name = SCNetworkInterfaceGetLocalizedDisplayName(i) as String? ?? bsd
            let type = SCNetworkInterfaceGetInterfaceType(i) as String? ?? ""
            out[bsd] = (name, type)
        }
        return out
    }

    /// Reads every interface worth listing (physical ports, active tunnels). Blocking: call off the main thread.
    /// `collect` off the calling thread (it reads CoreWLAN and may run ifconfig), for main-actor callers.
    static func collectAsync(includeMedia: Bool = true) async -> [InterfaceInfo] {
        await Task.detached(priority: .userInitiated) { collect(includeMedia: includeMedia) }.value
    }

    static func collect(includeMedia: Bool = true) -> [InterfaceInfo] {
        let addrs = addresses()
        let sc = scInterfaces()
        let snap = SystemNetwork.snapshot()
        let ctr = counters()
        var result: [InterfaceInfo] = []
        let names = Set(sc.keys).union(addrs.keys.filter { name in
            // tunnels and bridges only when they carry an address that is not link-local
            guard let a = addrs[name] else { return false }
            return (name.hasPrefix("utun") || name.hasPrefix("ipsec") || name.hasPrefix("ppp")) && (!a.v4.isEmpty || a.v6.contains { !$0.hasPrefix("fe80") })
        })
        for bsd in names.sorted() {
            if bsd == "lo0" || bsd.hasPrefix("awdl") || bsd.hasPrefix("llw") || bsd.hasPrefix("anpi") || bsd.hasPrefix("ap") || bsd.hasPrefix("gif") || bsd.hasPrefix("stf") { continue }
            let a = addrs[bsd] ?? AddrInfo()
            let scInfo = sc[bsd]
            var kind = NetworksetupParser.kind(port: scInfo?.name, bsd: bsd)
            if scInfo?.type == (kSCNetworkInterfaceTypeIEEE80211 as String) { kind = .wifi }
            let svc = snap.services.first { $0.interface == bsd }
            var info = InterfaceInfo(id: bsd, displayName: scInfo?.name ?? (kind == .vpn ? "VPN (\(bsd))" : bsd), kind: kind,
                                     isUp: a.up && a.running, isPrimary: bsd == snap.primaryInterface,
                                     ipv4: a.v4, ipv6: a.v6, mac: a.mac, router: svc?.router.flatMap { $0.isEmpty ? nil : $0 },
                                     dns: svc?.dns ?? [], linkSpeedMbps: nil, mtu: a.mtu)
            info.mask = svc?.masks.first ?? a.mask
            info.configMethod = svc?.configMethod
            if info.isPrimary && info.router == nil { info.router = snap.gateway }
            if info.isPrimary && info.dns.isEmpty { info.dns = snap.dns }
            if let c = ctr[bsd] { info.bytesIn = c.rx; info.bytesOut = c.tx }
            if includeMedia && (kind == .ethernet || kind == .thunderbolt || kind == .usbTethering) {
                let r = CommandRunner.runSync("/sbin/ifconfig", [bsd], timeout: 3)
                let m = NetworksetupParser.ifconfigMedia(r.stdout)
                info.linkSpeedMbps = m.speedMbps; info.mediaActive = m.active
            }
            if kind == .wifi, let w = WiFiReader.quickLink(), w.interface == bsd {
                info.linkSpeedMbps = w.txRate
            }
            result.append(info)
        }
        // primary first, then in-use, then the rest
        return result.sorted { l, r in
            if l.isPrimary != r.isPrimary { return l.isPrimary }
            let order: (InterfaceInfo.State) -> Int = { switch $0 { case .inUse: 0; case .up: 1; case .cableUnplugged: 2; case .disconnected: 3 } }
            if order(l.state) != order(r.state) { return order(l.state) < order(r.state) }
            return l.id.localizedStandardCompare(r.id) == .orderedAscending
        }
    }
}
