import Foundation
import CoreWLAN
import CoreLocation
import CheckupCore

/// Current Wi-Fi link as CoreWLAN reports it. SSID/BSSID are nil without Location permission.
struct WiFiLink: Equatable, Codable, Sendable {
    var interface: String
    var powerOn: Bool
    var ssid: String?
    var bssid: String?
    var rssi: Int
    var noise: Int?
    var txRate: Double?
    var channel: Int?
    var band: WiFiBand?
    var widthMHz: Int?
    var phy: String?
    var security: String?
    var country: String?
    var associated: Bool { channel != nil && rssi != 0 }
}

/// CoreWLAN reads. Unprivileged; names need Location Services consent on macOS 14+.
enum WiFiReader {
    static var hasHardware: Bool { CWWiFiClient.shared().interface() != nil }

    static func phyName(_ m: CWPHYMode) -> String? {
        switch m.rawValue {
        case 1: "802.11a"
        case 2: "802.11b"
        case 3: "802.11g"
        case 4: "Wi-Fi 4 (802.11n)"
        case 5: "Wi-Fi 5 (802.11ac)"
        case 6: "Wi-Fi 6 (802.11ax)"
        case 7: "Wi-Fi 7 (802.11be)"
        default: nil
        }
    }

    static func securityName(_ s: CWSecurity) -> String {
        switch s {
        case .none: "Open"
        case .WEP, .dynamicWEP: "WEP"
        case .wpaPersonal, .wpaPersonalMixed: "WPA (TKIP)"
        case .wpa2Personal, .personal: "WPA2"
        case .wpaEnterprise, .wpaEnterpriseMixed, .wpa2Enterprise, .enterprise: "WPA2-Enterprise"
        case .wpa3Personal: "WPA3"
        case .wpa3Enterprise: "WPA3-Enterprise"
        case .wpa3Transition: "WPA2/WPA3"
        case .OWE: "OWE"
        case .oweTransition: "OWE"
        default: ""
        }
    }

    static func band(_ c: CWChannel?) -> WiFiBand? {
        guard let c else { return nil }
        switch c.channelBand {
        case .band2GHz: return .ghz24
        case .band5GHz: return .ghz5
        case .band6GHz: return .ghz6
        default: return nil
        }
    }

    static func width(_ c: CWChannel?) -> Int? {
        guard let c else { return nil }
        switch c.channelWidth {
        case .width20MHz: return 20
        case .width40MHz: return 40
        case .width80MHz: return 80
        case .width160MHz: return 160
        default: return c.channelWidth.rawValue == 5 ? 320 : nil
        }
    }

    /// Cheap read of the current link (no scan).
    static func quickLink() -> WiFiLink? {
        guard let i = CWWiFiClient.shared().interface(), let name = i.interfaceName else { return nil }
        let ch = i.wlanChannel()
        let rate = i.transmitRate()
        let noise = i.noiseMeasurement()
        return WiFiLink(interface: name, powerOn: i.powerOn(), ssid: i.ssid(), bssid: i.bssid(), rssi: i.rssiValue(),
                        noise: noise == 0 ? nil : noise, txRate: rate > 0 ? rate : nil, channel: ch.map { $0.channelNumber },
                        band: band(ch), widthMHz: width(ch), phy: phyName(i.activePHYMode()), security: ch == nil ? nil : securityName(i.security()),
                        country: i.countryCode())
    }

    /// Converts a CoreWLAN scan result. Pure apart from the CWNetwork accessors.
    static func seen(_ n: CWNetwork, connectedBSSID: String?, connectedSSID: String?) -> SeenNetwork {
        var ap = SeenNetwork()
        ap.ssid = n.ssid ?? ""
        ap.bssid = n.bssid.map(OUI.normalize) ?? ""
        ap.rssi = n.rssiValue
        ap.noise = n.noiseMeasurement == 0 ? nil : n.noiseMeasurement
        if let ch = n.wlanChannel {
            ap.channel = ch.channelNumber
            ap.band = band(ch) ?? .ghz24
            ap.frequencyMHz = ChannelAnalysis.frequency(band: ap.band, channel: ap.channel)
            ap.widthMHz = width(ch) ?? 20
        }
        ap.country = n.countryCode ?? ""
        ap.vendor = ap.bssid.isEmpty ? "" : (OUI.shared.vendor(ap.bssid) ?? "")
        // security from CoreWLAN first; the IE parser refines width / standard / PMF / WPS
        let order: [CWSecurity] = [.wpa3Enterprise, .wpa3Transition, .wpa3Personal, .OWE, .wpa2Enterprise, .enterprise, .wpa2Personal, .personal,
                                   .wpaPersonal, .wpaPersonalMixed, .dynamicWEP, .WEP, .none]
        for s in order where n.supportsSecurity(s) { ap.security = securityName(s); break }
        ap.openNetwork = ap.security == "Open"
        ap.weakSecurity = ap.security == "Open" || ap.security == "WEP" || ap.security.contains("TKIP")
        ap.setBlock()
        if let ie = n.informationElementData, !ie.isEmpty {
            let keep = ap.security
            WiFiIEParser.parse(&ap, ie: [UInt8](ie), privacyHint: ap.security != "Open")
            if ap.security.isEmpty { ap.security = keep }
        } else {
            ap.standard = ap.band == .ghz6 ? "Wi-Fi 6E" : ""
            ap.maxRateMbps = 0
        }
        if let b = connectedBSSID, !b.isEmpty { ap.connected = OUI.normalize(b) == ap.bssid }
        else if let s = connectedSSID, !s.isEmpty { ap.connected = s == ap.ssid }
        return ap
    }

    /// Full scan (2-5 s, throttled by macOS; falls back to the cached results). Blocking.
    static func scan() -> (networks: [SeenNetwork], fromCache: Bool, error: String?) {
        guard let i = CWWiFiClient.shared().interface() else { return ([], false, "no-hardware") }
        let link = quickLink()
        var set: Set<CWNetwork> = []
        var fromCache = false
        var err: String?
        do { set = try i.scanForNetworks(withName: nil, includeHidden: true) }
        catch { err = error.localizedDescription; set = i.cachedScanResults() ?? []; fromCache = true }
        var list = set.map { seen($0, connectedBSSID: link?.bssid, connectedSSID: link?.ssid) }
        // without names, mark the connected network by channel + strongest signal
        if !list.contains(where: \.connected), let l = link, let ch = l.channel {
            if let idx = list.indices.filter({ list[$0].channel == ch }).max(by: { abs(list[$0].rssi - l.rssi) > abs(list[$1].rssi - l.rssi) }) {
                list[idx].connected = true
            }
        }
        return (list.sorted { $0.rssi > $1.rssi }, fromCache, list.isEmpty ? err : nil)
    }

    /// Known (saved) network profiles from the interface configuration, in preference order.
    static func savedProfiles() -> [(ssid: String, security: String)] {
        guard let profiles = CWWiFiClient.shared().interface()?.configuration()?.networkProfiles.array as? [CWNetworkProfile] else { return [] }
        return profiles.compactMap { p in p.ssid.map { ($0, securityName(p.security)) } }
    }
}

/// Location permission gate for SSID/BSSID (requested only when the user opens the Wi-Fi tool).
final class LocationGate: NSObject, ObservableObject, CLLocationManagerDelegate {
    static let shared = LocationGate()
    @Published private(set) var status: CLAuthorizationStatus
    private let manager = CLLocationManager()

    override init() {
        status = manager.authorizationStatus
        super.init()
        manager.delegate = self
    }

    var allowed: Bool { status == .authorizedAlways || status == .authorized }
    var denied: Bool { status == .denied || status == .restricted }

    func requestIfNeeded() {
        guard AppVersion.isBundled, status == .notDetermined else { return }
        manager.requestWhenInUseAuthorization()
    }

    func locationManagerDidChangeAuthorization(_ m: CLLocationManager) {
        DispatchQueue.main.async { self.status = m.authorizationStatus }
    }
}
