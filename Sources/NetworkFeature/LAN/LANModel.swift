import Foundation
import CheckupCore

struct ARPEntry: Equatable, Sendable {
    var ip: String
    var mac: String
    var interface: String?
}

/// Parser for `arp -an` (unit-tested). Drops incomplete, broadcast and multicast entries. Pure.
enum ARPParser {
    /// "? (10.7.168.15) at 6a:f0:3b:3e:18:6b on en0 ifscope [ethernet]"
    static func parse(_ text: String) -> [ARPEntry] {
        text.split(separator: "\n").compactMap { line in
            let l = String(line)
            guard let o = l.firstIndex(of: "("), let c = l.firstIndex(of: ")"), o < c,
                  let atR = l.range(of: " at ") else { return nil }
            let ip = String(l[l.index(after: o)..<c])
            let rest = l[atR.upperBound...]
            let mac = String(rest.split(separator: " ").first ?? "")
            guard mac != "(incomplete)", mac.contains(":") else { return nil }
            let norm = OUI.normalize(mac)
            if norm == "ff:ff:ff:ff:ff:ff" { return nil }
            if let first = UInt8(norm.prefix(2), radix: 16), first & 1 == 1 { return nil }   // multicast
            if let last = ip.split(separator: ".").last, last == "255" { return nil }
            if let f = ip.split(separator: ".").first.flatMap({ Int($0) }), (224...239).contains(f) { return nil }
            var iface: String?
            if let onR = l.range(of: " on ") { iface = l[onR.upperBound...].split(separator: " ").first.map(String.init) }
            return ARPEntry(ip: ip, mac: norm, interface: iface)
        }
    }
}

enum DeviceKind: String, Codable, CaseIterable {
    case router, thisMac, computer, phone, printer, camera, tv, console, networkDevice, smart, apple, pos, unknown

    var title: String {
        switch self {
        case .router: L.s("net.lan.kind.router", "Router")
        case .thisMac: L.s("net.lan.kind.thisMac", "This Mac")
        case .computer: L.s("net.lan.kind.computer", "Computer")
        case .phone: L.s("net.lan.kind.phone", "Phone")
        case .printer: L.s("net.lan.kind.printer", "Printer")
        case .camera: L.s("net.lan.kind.camera", "Camera")
        case .tv: L.s("net.lan.kind.tv", "TV / media")
        case .console: L.s("net.lan.kind.console", "Game console")
        case .networkDevice: L.s("net.lan.kind.network", "Network device")
        case .smart: L.s("net.lan.kind.smart", "Smart device")
        case .apple: L.s("net.lan.kind.apple", "Apple device")
        case .pos: L.s("net.lan.kind.pos", "Cash register / POS")
        case .unknown: L.s("net.lan.kind.unknown", "Unknown")
        }
    }
    var symbol: String {
        switch self {
        case .router: "wifi.router"
        case .thisMac: "laptopcomputer"
        case .computer: "desktopcomputer"
        case .phone: "iphone"
        case .printer: "printer"
        case .camera: "video"
        case .tv: "tv"
        case .console: "gamecontroller"
        case .networkDevice: "network"
        case .smart: "homekit"
        case .apple: "applelogo"
        case .pos: "creditcard"
        case .unknown: "questionmark.circle"
        }
    }
}

/// Probable device kind from vendor, name, Bonjour services and gateway (port of SMD Win LanDeviceInfo). Pure.
enum DeviceGuess {
    static func kind(vendor: String?, name: String?, services: Set<String>, isGateway: Bool, isSelf: Bool, openPorts: Set<Int> = []) -> DeviceKind {
        if isSelf { return .thisMac }
        if isGateway { return .router }
        let v = (vendor ?? "").lowercased(), n = (name ?? "").lowercased()
        func any(_ s: String, _ words: [String]) -> Bool { words.contains { s.contains($0) } }
        if services.contains("_ipp._tcp") || services.contains("_printer._tcp") || services.contains("_pdl-datastream._tcp") { return .printer }
        if services.contains("_googlecast._tcp") || any(n, ["tv", "chromecast", "roku", "firetv", "bravia", "appletv", "apple-tv", "sonos", "shield"]) { return .tv }
        if services.contains("_hap._tcp") || services.contains("_homekit._tcp") { return .smart }
        if any(n, ["iphone", "android", "galaxy", "pixel", "redmi", "oneplus"]) { return .phone }
        if any(n, ["ipad"]) { return .phone }
        if any(n, ["macbook", "imac", "mac-mini", "macmini", "mac-studio", "macpro", "desktop-", "laptop-", "pc-"]) { return .computer }
        if services.contains("_airplay._tcp") || services.contains("_raop._tcp") {
            return any(n, ["tv"]) ? .tv : (v.contains("apple") ? .apple : .tv)
        }
        if services.contains("_smb._tcp") || services.contains("_companion-link._tcp") { return v.contains("apple") ? .apple : .computer }
        if any(v, ["hp inc", "hewlett", "canon", "epson", "brother", "xerox", "lexmark", "kyocera", "ricoh"]) || any(n, ["printer", "laserjet", "officejet", "deskjet"]) { return .printer }
        if any(v, ["hikvision", "dahua", "axis comm", "reolink", "amcrest", "wyze", "arlo"]) || any(n, ["camera", "ipcam", "cam-"]) { return .camera }
        if any(v, ["sony interactive", "nintendo", "microsoft"]) && any(n, ["xbox", "playstation", "ps4", "ps5", "switch"]) { return .console }
        if any(n, ["xbox", "playstation", "ps4", "ps5", "nintendo"]) { return .console }
        if any(v, ["ubiquiti", "tp-link", "netgear", "mikrotik", "cisco", "aruba", "zyxel", "d-link", "asustek", "linksys", "juniper"]) { return .networkDevice }
        if any(v, ["espressif", "tuya", "shelly", "philips lighting", "signify", "nest", "ecobee", "amazon", "google", "xiaomi"]) { return .smart }
        if any(v, ["samsung", "huawei", "oppo", "vivo", "motorola", "oneplus"]) { return .phone }
        if any(v, ["lg electronics", "tcl", "hisense", "vizio", "roku"]) { return .tv }
        if any(v, ["verifone", "ingenico", "pax tech"]) { return .pos }
        if v.contains("apple") { return .apple }
        if any(v, ["intel", "dell", "lenovo", "giga-byte", "micro-star", "asrock", "realtek"]) { return .computer }
        if !openPorts.isEmpty {
            if openPorts.contains(554) { return .camera }
            if !openPorts.isDisjoint(with: [9100, 631, 515]) { return .printer }
        }
        return .unknown
    }

    /// One line like "7 devices · Computer 2 · Phone 3 · Router 1". Pure.
    static func summary(_ kinds: [DeviceKind], newCount: Int) -> String {
        var counts: [DeviceKind: Int] = [:]
        kinds.forEach { counts[$0, default: 0] += 1 }
        let parts = DeviceKind.allCases.compactMap { k in counts[k].map { "\(k.title) \($0)" } }
        var s = ([L.s("net.lan.nDevices", "{0} devices", kinds.count)] + parts).joined(separator: " · ")
        if newCount > 0 { s += " · " + L.s("net.lan.nNew", "{0} new since the last scan", newCount) }
        return s
    }
}

/// `smbutil status <ip>` output -> NetBIOS server name. Pure.
enum NetBIOSParser {
    static func name(_ text: String) -> String? {
        for line in text.split(separator: "\n") {
            let l = line.trimmingCharacters(in: .whitespaces)
            if l.lowercased().hasPrefix("server:") {
                let v = l.dropFirst(7).trimmingCharacters(in: .whitespaces)
                return v.isEmpty ? nil : v
            }
        }
        return nil
    }
}

/// Devices seen per network (keyed by router MAC), at most 30 networks. Codable file in AppPaths.folder("Network").
struct LANHistory: Codable, Equatable {
    struct Network: Codable, Equatable { var macs: [String]; var updated: Date }
    var networks: [String: Network] = [:]

    static var url: URL { AppPaths.folder("Network").appendingPathComponent("lan-history.json") }
    static func load() -> LANHistory { AppPaths.readJSON(LANHistory.self, from: url) ?? LANHistory() }
    func save() { try? AppPaths.writeJSON(self, to: Self.url) }

    /// Returns the MACs not in the previous scan (empty on the first scan of a network) and records the new list. Pure on value.
    mutating func record(router: String, macs: [String], now: Date = Date()) -> Set<String> {
        let prev = networks[router]
        networks[router] = Network(macs: Array(Set(macs)).sorted(), updated: now)
        if networks.count > 30 {
            let drop = networks.sorted { $0.value.updated < $1.value.updated }.prefix(networks.count - 30).map(\.key)
            drop.forEach { networks[$0] = nil }
        }
        guard let p = prev else { return [] }
        return Set(macs).subtracting(p.macs)
    }
}

/// SSDP answer -> LOCATION URL; device description XML -> fields. Pure.
enum SSDPParser {
    static func location(_ response: String) -> URL? {
        for line in response.components(separatedBy: "\r\n") + response.components(separatedBy: "\n") {
            let parts = line.split(separator: ":", maxSplits: 1)
            if parts.count == 2, parts[0].trimmingCharacters(in: .whitespaces).lowercased() == "location" {
                return URL(string: parts[1].trimmingCharacters(in: .whitespaces))
            }
        }
        return nil
    }
    static func field(_ xml: String, _ tag: String) -> String? {
        guard let a = xml.range(of: "<\(tag)>"), let b = xml.range(of: "</\(tag)>", range: a.upperBound..<xml.endIndex) else { return nil }
        let v = xml[a.upperBound..<b.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        return v.isEmpty ? nil : v
    }
}
