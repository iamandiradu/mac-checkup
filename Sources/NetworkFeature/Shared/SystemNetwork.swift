import Foundation
import SystemConfiguration
import Network
import CheckupCore

/// One network service's live IPv4 state as SystemConfiguration reports it.
struct ServiceState: Equatable, Sendable {
    var serviceID: String
    var interface: String
    var addresses: [String]
    var masks: [String]
    var router: String?
    var dns: [String]
    var configMethod: String?      // "DHCP", "Manual", "BOOTP"…
}

/// Reads SystemConfiguration dynamic store keys (gateway, DNS, primary interface). Unprivileged.
enum SystemNetwork {
    private static func store() -> SCDynamicStore? { SCDynamicStoreCreate(nil, "MacCheckup.network" as CFString, nil, nil) }

    static func value(_ key: String, in st: SCDynamicStore? = nil) -> [String: Any]? {
        guard let s = st ?? store() else { return nil }
        return SCDynamicStoreCopyValue(s, key as CFString) as? [String: Any]
    }

    /// (primary interface, router, primary service id) from State:/Network/Global/IPv4.
    static func globalIPv4() -> (interface: String?, router: String?, service: String?) {
        let v = value("State:/Network/Global/IPv4")
        return (v?["PrimaryInterface"] as? String, v?["Router"] as? String, v?["PrimaryService"] as? String)
    }

    /// System DNS servers (State:/Network/Global/DNS).
    static func dnsServers() -> [String] {
        (value("State:/Network/Global/DNS")?["ServerAddresses"] as? [String]) ?? []
    }

    /// Every service with IPv4 state.
    static func services() -> [ServiceState] {
        guard let st = store(),
              let keys = SCDynamicStoreCopyKeyList(st, "State:/Network/Service/[^/]+/IPv4" as CFString) as? [String] else { return [] }
        var out: [ServiceState] = []
        for k in keys {
            guard let v = value(k, in: st) else { continue }
            let parts = k.split(separator: "/")
            guard parts.count >= 4 else { continue }
            let sid = String(parts[3])
            let dns = (value("State:/Network/Service/\(sid)/DNS", in: st)?["ServerAddresses"] as? [String]) ?? []
            let method = value("Setup:/Network/Service/\(sid)/IPv4", in: st)?["ConfigMethod"] as? String
            out.append(ServiceState(serviceID: sid, interface: v["InterfaceName"] as? String ?? "",
                                    addresses: v["Addresses"] as? [String] ?? [], masks: v["SubnetMasks"] as? [String] ?? [],
                                    router: v["Router"] as? String, dns: dns, configMethod: method))
        }
        return out
    }

    /// Network service name ("Wi-Fi", "USB 10/100/1000 LAN") of a service id.
    static func serviceName(_ sid: String) -> String? {
        value("Setup:/Network/Service/\(sid)")?["UserDefinedName"] as? String
    }

    /// True when the primary interface is a tunnel (VPN): a local fact, not a provider guess.
    static func isVPNInterface(_ name: String?) -> Bool {
        guard let n = name else { return false }
        return n.hasPrefix("utun") || n.hasPrefix("ipsec") || n.hasPrefix("ppp")
    }

    /// Picks the gateway and DNS the path really uses, and whether several are active at once (VPN, two interfaces).
    /// Pure, unit-tested ("gateway/DNS collapse").
    static func collapse(services: [ServiceState], primaryInterface: String?, globalRouter: String?, globalDNS: [String])
        -> (gateway: String?, ambiguous: Bool, dns: [String]) {
        let withRouter = services.filter { ($0.router ?? "").isEmpty == false }
        let physical = withRouter.filter { !isVPNInterface($0.interface) }
        let tunnels = withRouter.filter { isVPNInterface($0.interface) }
        var gateway = globalRouter
        if gateway == nil || gateway?.isEmpty == true {
            gateway = (withRouter.first { $0.interface == primaryInterface } ?? physical.first ?? withRouter.first)?.router
        }
        let distinctPhysical = Set(physical.compactMap(\.router))
        let ambiguous = distinctPhysical.count > 1 || (!tunnels.isEmpty && !physical.isEmpty)
        var dns: [String] = []
        for s in globalDNS + services.flatMap(\.dns) where !s.isEmpty && !dns.contains(s) { dns.append(s) }
        return (gateway, ambiguous, dns)
    }

    /// What the connection path and diagnosis need, in one read.
    struct Snapshot: Sendable {
        var primaryInterface: String?
        var gateway: String?
        var gatewayAmbiguous: Bool
        var dns: [String]
        var services: [ServiceState]
        var primaryAddress: String? { services.first { $0.interface == primaryInterface }?.addresses.first }
        var primaryMask: String? { services.first { $0.interface == primaryInterface }?.masks.first }
        var isVPN: Bool { SystemNetwork.isVPNInterface(primaryInterface) }
    }

    static func snapshot() -> Snapshot {
        let g = globalIPv4()
        let svcs = services()
        let c = collapse(services: svcs, primaryInterface: g.interface, globalRouter: g.router, globalDNS: dnsServers())
        return Snapshot(primaryInterface: g.interface, gateway: c.gateway, gatewayAmbiguous: c.ambiguous, dns: c.dns, services: svcs)
    }

    /// Resolver list from `scutil --dns` (scoped / per-interface resolvers included). Pure parser.
    struct Resolver: Equatable { var index: Int; var nameservers: [String]; var interface: String?; var domain: String?; var scoped: Bool }

    static func parseScutilDNS(_ text: String) -> [Resolver] {
        var out: [Resolver] = []
        var scoped = false
        var cur: Resolver?
        for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("DNS configuration (for scoped queries)") { if let c = cur { out.append(c); cur = nil }; scoped = true; continue }
            if line.hasPrefix("resolver #") {
                if let c = cur { out.append(c) }
                cur = Resolver(index: Int(line.dropFirst("resolver #".count)) ?? 0, nameservers: [], interface: nil, domain: nil, scoped: scoped)
                continue
            }
            guard cur != nil, let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces)
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if key.hasPrefix("nameserver[") { cur?.nameservers.append(value) }
            else if key == "if_index" { cur?.interface = value.split(separator: "(").last.map { $0.replacingOccurrences(of: ")", with: "") } }
            else if key == "domain" { cur?.domain = value }
        }
        if let c = cur { out.append(c) }
        return out
    }
}

/// NWPathMonitor wrapper: up/down, interface type, constrained/expensive. Starts on demand.
final class PathWatcher: ObservableObject, @unchecked Sendable {
    static let shared = PathWatcher()
    @Published private(set) var satisfied: Bool = true
    @Published private(set) var interfaceType: String = ""
    @Published private(set) var constrained = false
    @Published private(set) var changeCount = 0
    private var monitor: NWPathMonitor?
    var onChange: ((Bool) -> Void)?

    func start() {
        guard monitor == nil else { return }
        let m = NWPathMonitor()
        m.pathUpdateHandler = { [weak self] path in
            let ok = path.status == .satisfied
            let type: String
            if path.usesInterfaceType(.wifi) { type = "wifi" }
            else if path.usesInterfaceType(.wiredEthernet) { type = "ethernet" }
            else if path.usesInterfaceType(.cellular) { type = "cellular" }
            else if path.usesInterfaceType(.other) { type = "other" }
            else { type = "" }
            DispatchQueue.main.async {
                guard let self else { return }
                let changed = self.satisfied != ok
                self.satisfied = ok; self.interfaceType = type; self.constrained = path.isConstrained
                self.changeCount += 1
                if changed { self.onChange?(ok) }
            }
        }
        m.start(queue: DispatchQueue(label: "MacCheckup.path"))
        monitor = m
    }

    func stop() { monitor?.cancel(); monitor = nil }
}
