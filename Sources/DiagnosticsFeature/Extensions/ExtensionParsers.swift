import Foundation

/// One row of `systemextensionsctl list`.
public struct SystemExtensionRow: Equatable, Sendable {
    public var category: String          // e.g. com.apple.system_extension.network_extension
    public var enabled: Bool
    public var active: Bool
    public var teamID: String
    public var bundleID: String
    public var version: String
    public var name: String
    public var state: String             // e.g. "activated enabled", "activated waiting for user"

    public var needsApproval: Bool { state.contains("waiting for user") }
    public var isTerminated: Bool { state.contains("terminated") || state.contains("uninstall") }
    public var isFailed: Bool { state.contains("fail") || state.contains("invalid") }
}

/// One row of `kmutil showloaded --list-only`.
public struct LoadedKext: Equatable, Sendable {
    public var index: Int
    public var bundleID: String
    public var version: String
    public var uuid: String?
    public var isThirdParty: Bool { !bundleID.hasPrefix("com.apple.") }
}

public enum ExtensionParsers {
    /// Parses `systemextensionsctl list` (tab-separated rows under "--- <category>" headers). Pure.
    public static func systemExtensions(_ text: String) -> [SystemExtensionRow] {
        var out: [SystemExtensionRow] = []
        var category = ""
        for raw in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = String(raw)
            if line.hasPrefix("---") {
                let rest = line.dropFirst(3).trimmingCharacters(in: .whitespaces)
                category = rest.split(separator: " ").first.map(String.init) ?? rest
                continue
            }
            let cols = line.split(separator: "\t", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            guard cols.count >= 6, cols[0] != "enabled" else { continue }
            let bv = cols[3]
            var bundle = bv, version = ""
            if let open = bv.lastIndex(of: "("), bv.hasSuffix(")") {
                bundle = bv[..<open].trimmingCharacters(in: .whitespaces)
                version = String(bv[bv.index(after: open)..<bv.index(before: bv.endIndex)])
            }
            var state = cols[5]
            if state.hasPrefix("[") { state.removeFirst() }
            if state.hasSuffix("]") { state.removeLast() }
            out.append(SystemExtensionRow(category: category, enabled: cols[0] == "*", active: cols[1] == "*", teamID: cols[2],
                                          bundleID: bundle, version: version, name: cols[4], state: state))
        }
        return out
    }

    /// Parses `kmutil showloaded --list-only`. Pure.
    /// Line: "    3  239 0                  0          0          com.apple.kpi.bsd (27.2.0) BA25FDD8-… <>"
    public static func loadedKexts(_ text: String) -> [LoadedKext] {
        var out: [LoadedKext] = []
        for raw in text.split(separator: "\n") {
            let tokens = raw.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard tokens.count >= 7, let idx = Int(tokens[0]) else { continue }
            // Name is the token before the "(version)" token.
            guard let vi = tokens.firstIndex(where: { $0.hasPrefix("(") && $0.hasSuffix(")") }), vi >= 1 else { continue }
            let name = tokens[vi - 1]
            let version = String(tokens[vi].dropFirst().dropLast())
            let uuid = vi + 1 < tokens.count && tokens[vi + 1].count == 36 ? tokens[vi + 1] : nil
            out.append(LoadedKext(index: idx, bundleID: name, version: version, uuid: uuid))
        }
        return out
    }

    /// Mach-O architectures of a binary (fat or thin). Pure.
    public static func architectures(_ data: Data) -> [String] {
        guard data.count >= 8 else { return [] }
        func u32be(_ o: Int) -> UInt32 { data[o..<o + 4].reduce(0) { ($0 << 8) | UInt32($1) } }
        func u32le(_ o: Int) -> UInt32 { data[o..<o + 4].reversed().reduce(0) { ($0 << 8) | UInt32($1) } }
        func name(_ cpu: UInt32, _ sub: UInt32) -> String {
            switch cpu {
            case 0x0100000C: return (sub & 0xFF) == 2 ? "arm64e" : "arm64"
            case 0x01000007: return "x86_64"
            case 0x0000000C: return "arm"
            case 0x00000007: return "i386"
            default: return String(format: "cpu%X", cpu)
            }
        }
        let magicBE = u32be(0)
        if magicBE == 0xCAFEBABE || magicBE == 0xCAFEBABF {
            let n = Int(u32be(4))
            let stride = magicBE == 0xCAFEBABF ? 32 : 20
            var out: [String] = []
            for i in 0..<min(n, 16) {
                let o = 8 + i * stride
                guard o + 8 <= data.count else { break }
                out.append(name(u32be(o), u32be(o + 4)))
            }
            return out
        }
        let magicLE = u32le(0)
        if magicLE == 0xFEEDFACF || magicLE == 0xFEEDFACE { return [name(u32le(4), u32le(8))] }
        return []
    }

    /// USB devices from `system_profiler -json SPUSBDataType` or `SPUSBHostDataType` (tolerant). Pure.
    public static func usbDevices(_ json: [String: Any]) -> [DeviceInfo] {
        var out: [DeviceInfo] = []
        func intValue(_ v: Any?) -> Int? {
            if let i = v as? Int { return i }
            if let s = v as? String {
                let digits = s.split(separator: " ").first.map(String.init) ?? s
                if digits.hasPrefix("0x") { return Int(digits.dropFirst(2), radix: 16) }
                return Int(digits.filter(\.isNumber))
            }
            return nil
        }
        func find(_ d: [String: Any], _ fragments: [String]) -> Any? {
            for (k, v) in d where fragments.contains(where: { k.lowercased().contains($0) }) { return v }
            return nil
        }
        func walk(_ items: [[String: Any]], depth: Int) {
            for item in items {
                let children = item["_items"] as? [[String: Any]] ?? []
                let name = item["_name"] as? String ?? "USB"
                let isBus = depth == 0 && (name.lowercased().contains("bus") || item["host_controller"] != nil || item["USBKeyLocationID"] != nil && find(item, ["vendorid", "vendor_id"]) == nil)
                if !isBus {
                    var d = DeviceInfo(id: "usb:\(item["location_id"] as? String ?? item["USBKeyLocationID"] as? String ?? name)", bus: .usb, name: name)
                    d.vendor = find(item, ["manufacturer", "vendor_name", "vendorname"]) as? String
                    d.vendorID = (find(item, ["vendor_id", "vendorid"]) as? String).map(cleanID) ?? intValue(find(item, ["vendor_id", "vendorid"])).map { String(format: "0x%04x", $0) }
                    d.productID = (find(item, ["product_id", "productid"]) as? String).map(cleanID) ?? intValue(find(item, ["product_id", "productid"])).map { String(format: "0x%04x", $0) }
                    d.driver = item["Driver"] as? String ?? item["driver"] as? String
                    d.currentRequiredMA = intValue(find(item, ["current_required", "currentrequired"]))
                    d.currentAvailableMA = intValue(find(item, ["current_available", "currentavailable"]))
                    d.builtIn = (find(item, ["built-in", "builtin", "hardwaretype"]) as? String).map { $0.lowercased().contains("built") || $0.lowercased() == "yes" } ?? false
                    if let req = d.currentRequiredMA, let avail = d.currentAvailableMA, avail > 0, req > avail { d.problem = .overCurrent }
                    out.append(d)
                }
                walk(children, depth: depth + 1)
            }
        }
        for key in ["SPUSBDataType", "SPUSBHostDataType"] {
            if let items = json[key] as? [[String: Any]] { walk(items, depth: 0) }
        }
        return out
    }

    static func cleanID(_ s: String) -> String {
        let t = s.split(separator: " ").first.map(String.init) ?? s
        return t.lowercased()
    }

    /// Thunderbolt devices and port problems. Pure.
    public static func thunderbolt(_ json: [String: Any]) -> [DeviceInfo] {
        var out: [DeviceInfo] = []
        func walk(_ items: [[String: Any]], depth: Int) {
            for item in items {
                let name = item["device_name_key"] as? String ?? item["_name"] as? String ?? "Thunderbolt"
                if depth > 0 {
                    var d = DeviceInfo(id: "tb:\(item["switch_uid_key"] as? String ?? name)", bus: .thunderbolt, name: name)
                    d.vendor = item["vendor_name_key"] as? String
                    out.append(d)
                }
                for (k, v) in item where k.hasPrefix("receptacle") {
                    if let r = v as? [String: Any], let status = r["receptacle_status_key"] as? String,
                       status.lowercased().contains("error") || status.lowercased().contains("fail") {
                        var d = DeviceInfo(id: "tbport:\(r["receptacle_id_key"] as? String ?? k)", bus: .thunderbolt, name: name)
                        d.problem = .linkError(status)
                        out.append(d)
                    }
                }
                walk(item["_items"] as? [[String: Any]] ?? [], depth: depth + 1)
            }
        }
        walk(json["SPThunderboltDataType"] as? [[String: Any]] ?? [], depth: 0)
        return out
    }

    /// Bluetooth devices (connected and paired). Pure.
    public static func bluetooth(_ json: [String: Any]) -> [DeviceInfo] {
        var out: [DeviceInfo] = []
        for top in json["SPBluetoothDataType"] as? [[String: Any]] ?? [] {
            for (key, connected) in [("device_connected", true), ("device_not_connected", false)] {
                for entry in top[key] as? [[String: Any]] ?? [] {
                    for (name, props) in entry {
                        let p = props as? [String: Any] ?? [:]
                        var d = DeviceInfo(id: "bt:\(p["device_address"] as? String ?? name)", bus: .bluetooth, name: name)
                        d.vendor = p["device_vendorID"] as? String
                        d.productID = p["device_productID"] as? String
                        d.connected = connected
                        d.detail = p["device_minorType"] as? String
                        out.append(d)
                    }
                }
            }
        }
        return out
    }
}

/// A connected device on a bus.
public struct DeviceInfo: Identifiable, Equatable, Sendable {
    public enum Bus: String, Sendable { case usb, thunderbolt, bluetooth }
    public enum Problem: Equatable, Sendable { case overCurrent, linkError(String), noDriver }
    public var id: String
    public var bus: Bus
    public var name: String
    public var vendor: String?
    public var vendorID: String?
    public var productID: String?
    public var driver: String?
    public var currentRequiredMA: Int?
    public var currentAvailableMA: Int?
    public var builtIn = false
    public var connected = true
    public var detail: String?
    public var problem: Problem?
}
