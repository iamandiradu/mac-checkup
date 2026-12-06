import Foundation
import CheckupCore

enum WiFiBand: String, Codable, CaseIterable, Sendable, Identifiable {
    case ghz24 = "2.4", ghz5 = "5", ghz6 = "6"
    var id: String { rawValue }
    var title: String { "\(rawValue) GHz" }
}

/// One access point (one radio of a router) as the Mac hears it (port of SMD Win WifiAp).
struct SeenNetwork: Identifiable, Equatable, Codable, Sendable {
    var ssid: String = ""            // "" = hidden or name not allowed (Location)
    var bssid: String = ""
    var vendor: String = ""
    var frequencyMHz: Int = 0
    var band: WiFiBand = .ghz24
    var channel: Int = 0
    var widthMHz: Int = 20
    var lowMHz: Int = 0
    var highMHz: Int = 0
    var rssi: Int = -100
    var noise: Int?
    var standard: String = ""
    var streams: Int = 1
    var maxRateMbps: Int = 0
    var security: String = ""
    var weakSecurity = false
    var openNetwork = false
    var pmf: String = ""             // "required" / "optional" / ""
    var wps = false
    var clients: Int?
    var utilizationPct: Int?
    var country: String = ""
    var firstSeen = Date()
    var lastSeen = Date()
    var connected = false
    var id: String { bssid.isEmpty ? "\(band.rawValue)|\(channel)|\(ssid)|\(rssi)" : bssid }
    var isDFS: Bool { band == .ghz5 && channel >= 52 && channel <= 144 }
    var displayName: String { ssid.isEmpty ? (bssid.isEmpty ? L.s("net.wifi.hidden", "(name hidden)") : "(\(bssid))") : ssid }
    var snr: Int? { noise.map { rssi - $0 } }

    /// Sets the block from the primary channel and width (used by the scan reader and tests).
    mutating func setBlock(centerChannel: Int? = nil) {
        let c = centerChannel ?? channel
        var center = ChannelAnalysis.frequency(band: band, channel: c)
        if center <= 0 { center = frequencyMHz }
        lowMHz = center - widthMHz / 2; highMHz = center + widthMHz / 2
        if frequencyMHz < lowMHz || frequencyMHz > highMHz { widthMHz = 20; lowMHz = frequencyMHz - 10; highMHz = frequencyMHz + 10 }
    }
}

struct ChannelAdvice: Equatable, Identifiable {
    var band: WiFiBand
    var channel: Int
    var widthMHz: Int
    var crowding: Double
    var isCurrent: Bool
    var id: String { "\(band.rawValue)|\(channel)" }
}

struct WiFiFinding: Equatable, Identifiable {
    var severity: Severity
    var text: String
    var id: String { text }
}

/// The calculations behind Wi-Fi > Channel analysis (pure; ported from SMD Win WifiAnalysis).
enum ChannelAnalysis {
    static let ch24 = Array(1...13)
    static let ch5 = [36, 40, 44, 48, 52, 56, 60, 64, 100, 104, 108, 112, 116, 120, 124, 128, 132, 136, 140, 144, 149, 153, 157, 161, 165]
    static let ch6 = (0..<59).map { 1 + 4 * $0 }
    static let psc6 = [5, 21, 37, 53, 69, 85, 101, 117, 133, 149, 165, 181, 197, 213, 229]

    static func channels(_ band: WiFiBand) -> [Int] { band == .ghz24 ? ch24 : band == .ghz5 ? ch5 : ch6 }
    static func isDFS(_ band: WiFiBand, _ ch: Int) -> Bool { band == .ghz5 && ch >= 52 && ch <= 144 }

    static func channelOf(mhz: Int) -> (WiFiBand, Int)? {
        if mhz == 2484 { return (.ghz24, 14) }
        if (2401...2495).contains(mhz) { return (.ghz24, (mhz - 2407) / 5) }
        if (5150...5895).contains(mhz) { return (.ghz5, (mhz - 5000) / 5) }
        if (5925...7125).contains(mhz) { return (.ghz6, (mhz - 5950) / 5) }
        return nil
    }

    static func frequency(band: WiFiBand, channel ch: Int) -> Int {
        switch band {
        case .ghz24: ch == 14 ? 2484 : 2407 + 5 * ch
        case .ghz5: 5000 + 5 * ch
        case .ghz6: 5950 + 5 * ch
        }
    }

    /// Highest PHY rate the access point advertises (max MCS, short guard interval), Mb/s.
    static func maxRate(standard: String, width: Int, streams: Int) -> Int {
        let perStream: Double
        switch standard {
        case "Wi-Fi 7": perStream = width >= 320 ? 2882 : width == 160 ? 1441 : width == 80 ? 720.6 : width == 40 ? 344.1 : 172.1
        case "Wi-Fi 6", "Wi-Fi 6E": perStream = width >= 160 ? 1201 : width == 80 ? 600.5 : width == 40 ? 286.8 : 143.4
        case "Wi-Fi 5": perStream = width >= 160 ? 866.7 : width == 80 ? 433.3 : width == 40 ? 200 : 86.7
        case "Wi-Fi 4": perStream = width >= 40 ? 150 : 72.2
        case "802.11b": perStream = 11
        default: perStream = 54
        }
        let legacy = standard.hasPrefix("802.11")
        return Int((perStream * Double(legacy ? 1 : max(1, streams))).rounded())
    }

    static func overlapMHz(_ a: SeenNetwork, _ b: SeenNetwork) -> Int {
        a.band != b.band ? 0 : max(0, min(a.highMHz, b.highMHz) - max(a.lowMHz, b.lowMHz))
    }

    /// The same router / mesh as the connected network: the same name, or the same MAC apart from the last byte.
    static func isOwn(_ ap: SeenNetwork, _ connected: SeenNetwork?) -> Bool {
        guard let c = connected else { return false }
        if !ap.ssid.isEmpty && ap.ssid == c.ssid { return true }
        return ap.bssid.count >= 14 && c.bssid.count >= 14 && ap.bssid.prefix(14) == c.bssid.prefix(14)
    }

    /// How loud the other networks are on a 20 MHz slot at a channel. Own networks are left out.
    static func crowding(_ aps: [SeenNetwork], band: WiFiBand, channel: Int, connected: SeenNetwork?) -> Double {
        let f = frequency(band: band, channel: channel), lo = f - 10, hi = f + 10
        var s = 0.0
        for a in aps where a.band == band && !isOwn(a, connected) {
            let o = max(0, min(hi, a.highMHz) - max(lo, a.lowMHz))
            if o <= 0 { continue }
            let p = pow(10, Double(a.rssi + 100) / 20)
            s += p * (a.channel == channel ? 1.0 : 1.6) * (Double(o) / 20)
        }
        return s
    }

    /// Crowding of every channel of a band (for the bars).
    static func congestion(_ networks: [SeenNetwork], band: WiFiBand, connected: SeenNetwork? = nil) -> [Int: Double] {
        var out: [Int: Double] = [:]
        for ch in channels(band) { out[ch] = crowding(networks, band: band, channel: ch, connected: connected ?? networks.first { $0.connected }) }
        return out
    }

    /// Channels worth choosing on a band, least crowded first.
    static func best(_ aps: [SeenNetwork], band: WiFiBand, connected: SeenNetwork?, allowDFS: Bool = false) -> [(ch: Int, crowding: Double)] {
        let cand: [Int] = band == .ghz24 ? [1, 6, 11] : band == .ghz5 ? ch5.filter { allowDFS || !isDFS(band, $0) } : psc6
        return cand.map { ($0, crowding(aps, band: band, channel: $0, connected: connected)) }
            .sorted { $0.1 != $1.1 ? $0.1 < $1.1 : $0.0 < $1.0 }
    }

    static func recommendedWidth(_ aps: [SeenNetwork], band: WiFiBand, bestChannel: Int, connected: SeenNetwork?) -> Int {
        if band == .ghz24 { return 20 }
        if band == .ghz6 { return 160 }
        guard let i = ch5.firstIndex(of: bestChannel) else { return 40 }
        let g = i / 4 * 4
        var block = 0.0
        for k in g..<min(g + 4, ch5.count) { block += crowding(aps, band: band, channel: ch5[k], connected: connected) }
        return block < 400 ? 80 : 40
    }

    /// Best channel and width per band (bands with at least one network or the current one), ranked candidates.
    static func recommend(_ networks: [SeenNetwork], current: SeenNetwork?) -> [ChannelAdvice] {
        var out: [ChannelAdvice] = []
        for band in WiFiBand.allCases where networks.contains(where: { $0.band == band }) || current?.band == band {
            for (i, b) in best(networks, band: band, connected: current).prefix(3).enumerated() {
                let w = i == 0 ? recommendedWidth(networks, band: band, bestChannel: b.ch, connected: current) : (band == .ghz24 ? 20 : band == .ghz6 ? 160 : 40)
                out.append(ChannelAdvice(band: band, channel: b.ch, widthMHz: w, crowding: b.crowding, isCurrent: current?.band == band && current?.channel == b.ch))
            }
        }
        return out
    }

    /// True when the connected network is already on (or within 10 % crowding of) the best channel of its band.
    static func isOnGoodChannel(_ networks: [SeenNetwork], current: SeenNetwork) -> Bool {
        let ranked = best(networks, band: current.band, connected: current, allowDFS: true)
        guard let top = ranked.first else { return true }
        let mine = crowding(networks, band: current.band, channel: current.channel, connected: current)
        return current.channel == top.ch || mine <= top.crowding * 1.1 + 1
    }

    static func interference(_ aps: [SeenNetwork], me: SeenNetwork) -> (co: [SeenNetwork], adjacent: [SeenNetwork]) {
        var co: [SeenNetwork] = [], adj: [SeenNetwork] = []
        for a in aps where a.id != me.id && !isOwn(a, me) && overlapMHz(a, me) > 0 {
            if a.channel == me.channel { co.append(a) } else { adj.append(a) }
        }
        return (co.sorted { $0.rssi > $1.rssi }, adj.sorted { $0.rssi > $1.rssi })
    }

    /// 0…4 bars.
    static func signalBars(rssi: Int) -> Int {
        rssi >= -55 ? 4 : rssi >= -67 ? 3 : rssi >= -75 ? 2 : rssi >= -85 ? 1 : 0
    }

    /// Signal quality in percent as Windows shows it (-100 dBm = 0 %, -50 dBm = 100 %).
    static func qualityPercent(rssi: Int) -> Int { max(0, min(100, 2 * (rssi + 100))) }

    /// Plain verdict of the link: SNR when noise is known, else RSSI.
    static func quality(rssi: Int, noise: Int?) -> Severity {
        if let n = noise, n < 0, n > -120 {
            let snr = rssi - n
            if snr >= 25 && rssi >= -70 { return .ok }
            if snr >= 15 && rssi >= -80 { return .warning }
            return .critical
        }
        return rssi >= -67 ? .ok : rssi > -70 ? .info : rssi >= -80 ? .warning : .critical
    }

    /// What is worth knowing on a band (sorted worst first).
    static func findings(_ aps: [SeenNetwork], band: WiFiBand, me: SeenNetwork?) -> [WiFiFinding] {
        var f: [WiFiFinding] = []
        let onBand = aps.filter { $0.band == band }
        if band == .ghz24 {
            for a in onBand.filter({ ![1, 6, 11].contains($0.channel) && $0.channel <= 13 && $0.rssi >= -80 }).prefix(4) {
                f.append(WiFiFinding(severity: .warning, text: L.s("net.wifi.f.offChannel", "{0} uses channel {1}, between the non-overlapping channels 1 / 6 / 11 — it disturbs the networks on both sides.", a.displayName, a.channel)))
            }
            for a in onBand.filter({ $0.widthMHz >= 40 }).prefix(3) {
                let lo = channelOf(mhz: a.lowMHz + 10)?.1 ?? a.channel, hi = channelOf(mhz: a.highMHz - 10)?.1 ?? a.channel
                f.append(WiFiFinding(severity: .warning, text: L.s("net.wifi.f.wide24", "{0} uses 40 MHz on 2.4 GHz — it takes almost half of the band (channels {1}–{2}).", a.displayName, lo, hi)))
            }
        }
        if let me {
            if me.security == "Open" || me.security == "WEP" || me.weakSecurity {
                f.append(WiFiFinding(severity: .critical, text: L.s("net.wifi.f.weakSec", "Your network uses {0} — weak protection. Set WPA2-AES or WPA3 in the router.", me.security)))
            } else if me.security.contains("WPA3") {
                f.append(WiFiFinding(severity: .ok, text: L.s("net.wifi.f.wpa3", "Your network: {0} — correct.", me.security)))
            } else if !me.security.isEmpty {
                f.append(WiFiFinding(severity: .info, text: L.s("net.wifi.f.wpa2", "Your network: {0}. If all devices are recent, WPA3 (or WPA2/WPA3) is stronger.", me.security)))
            }
            if me.wps { f.append(WiFiFinding(severity: .warning, text: L.s("net.wifi.f.wps", "WPS is on on your router — the WPS PIN can be broken; it is better switched off."))) }
            if me.rssi < -70 { f.append(WiFiFinding(severity: .warning, text: L.s("net.wifi.f.weakSignal", "Your signal is weak ({0} dBm) — move closer, or add an access point / mesh unit.", me.rssi))) }
            if let u = me.utilizationPct, u >= 50 { f.append(WiFiFinding(severity: .warning, text: L.s("net.wifi.f.busy", "Your router reports its channel busy {0}% of the time — expect slowdowns.", u))) }
            if me.band == .ghz24, let better = aps.filter({ $0.band != .ghz24 && isOwn($0, me) && $0.rssi >= -67 }).max(by: { $0.rssi < $1.rssi }) {
                f.append(WiFiFinding(severity: .warning, text: L.s("net.wifi.f.on24", "You are on 2.4 GHz although your network on {0} GHz has {1} dBm here — it would be several times faster. Band steering in the router does this by itself.", better.band.rawValue, better.rssi)))
            }
        }
        let open = onBand.filter { $0.openNetwork && !(me.map { isOwn($0, me) } ?? false) }
        if !open.isEmpty {
            f.append(WiFiFinding(severity: .info, text: L.s("net.wifi.f.open", "{0} open network(s) nearby ({1}) — anyone close by can see their traffic.", open.count, open.prefix(3).map(\.displayName).joined(separator: ", "))))
        }
        let tkip = onBand.filter { $0.security.contains("TKIP") || $0.security == "WEP" }
        if !tkip.isEmpty {
            f.append(WiFiFinding(severity: .info, text: L.s("net.wifi.f.tkip", "{0} network(s) with old encryption (TKIP / WEP): {1} — slower (max 54 Mb/s) and weak.", tkip.count, tkip.prefix(3).map(\.displayName).joined(separator: ", "))))
        }
        let wps = onBand.filter { $0.wps && !(me.map { isOwn($0, me) } ?? false) }.count
        if wps > 0 { f.append(WiFiFinding(severity: .info, text: L.s("net.wifi.f.wpsNearby", "{0} router(s) nearby have WPS on.", wps))) }
        if band == .ghz5 {
            let dfsFree = ch5.filter { isDFS(.ghz5, $0) }.allSatisfy { crowding(aps, band: .ghz5, channel: $0, connected: me) < 5 }
            if dfsFree { f.append(WiFiFinding(severity: .info, text: L.s("net.wifi.f.dfs", "The DFS channels (52–144) are almost empty — good for a second access point, if a start-up pause of up to a minute is acceptable."))) }
        }
        return f.sorted { $0.severity > $1.severity }
    }
}

/// Beacon information-element parser (port of SMD Win WifiScanner.ParseIes): width, standard, streams, security, PMF, WPS, BSS load.
enum WiFiIEParser {
    static func streams(fromMap map: UInt16) -> Int {
        var n = 0
        for s in 0..<8 where (map >> (2 * s)) & 3 != 3 { n = s + 1 }
        return max(1, n)
    }

    static func parse(_ ap: inout SeenNetwork, ie: [UInt8], capInfo: UInt16 = 0, privacyHint: Bool? = nil) {
        var ht = false, vht = false, he = false, eht = false, rsn = false, wpa1 = false
        var htSec = 0, htAnyWidth = false
        var vhtWidth = -1, vhtC0 = 0, vhtC1 = 0
        var he6Width = -1, he6C0 = 0, he6C1 = 0
        var ehtWidth = -1, ehtC0 = 0, ehtC1 = 0
        var streams = 1
        var tkipOnly = false, sae = false, psk = false, enterprise = false, owe = false
        var i = 0
        while i + 2 <= ie.count {
            let id = Int(ie[i]), len = Int(ie[i + 1])
            if i + 2 + len > ie.count { break }
            let d = Array(ie[(i + 2)..<(i + 2 + len)])
            switch id {
            case 7 where len >= 2:
                ap.country = String(bytes: d[0..<2], encoding: .ascii)?.trimmingCharacters(in: CharacterSet(charactersIn: "\0 ")) ?? ""
            case 11 where len >= 3:
                ap.clients = Int(d[0]) | Int(d[1]) << 8
                ap.utilizationPct = Int((Double(d[2]) * 100 / 255).rounded())
            case 45 where len >= 7:
                ht = true
                var sN = 0
                for k in 3..<min(7, len) where d[k] != 0 { sN += 1 }
                streams = max(streams, sN)
            case 61 where len >= 2:
                ht = true; htSec = Int(d[1] & 3); htAnyWidth = d[1] & 4 != 0
            case 191 where len >= 6:
                vht = true; streams = max(streams, Self.streams(fromMap: UInt16(d[4]) | UInt16(d[5]) << 8))
            case 192 where len >= 3:
                vht = true; vhtWidth = Int(d[0]); vhtC0 = Int(d[1]); vhtC1 = Int(d[2])
            case 48 where len >= 2:
                rsn = true
                parseRSN(d, &ap, &tkipOnly, &sae, &psk, &enterprise, &owe)
            case 221 where len >= 4 && d[0] == 0x00 && d[1] == 0x50 && d[2] == 0xF2:
                if d[3] == 1 { wpa1 = true } else if d[3] == 4 { ap.wps = true }
            case 255 where len >= 1:
                let ext = Int(d[0])
                let x = Array(d.dropFirst())
                if ext == 35 && x.count >= 19 { he = true; streams = max(streams, Self.streams(fromMap: UInt16(x[17]) | UInt16(x[18]) << 8)) }
                else if ext == 36 && x.count >= 6 {
                    he = true
                    let p = Int(x[0]) | Int(x[1]) << 8 | Int(x[2]) << 16
                    let o = 6 + (p & (1 << 14) != 0 ? 3 : 0) + (p & (1 << 15) != 0 ? 1 : 0)
                    if p & (1 << 17) != 0 && x.count >= o + 4 { he6Width = Int(x[o + 1] & 3); he6C0 = Int(x[o + 2]); he6C1 = Int(x[o + 3]) }
                } else if ext == 106 && x.count >= 1 {
                    eht = true
                    if x[0] & 1 != 0 && x.count >= 8 { ehtWidth = Int(x[5] & 7); ehtC0 = Int(x[6]); ehtC1 = Int(x[7]) }
                } else if ext == 108 { eht = true }
            default: break
            }
            i += 2 + len
        }

        var width = 20, centerCh = ap.channel
        if ap.band == .ghz24 {
            if (htSec == 1 || htSec == 3) && htAnyWidth { width = 40; centerCh = ap.channel + (htSec == 1 ? 2 : -2) }
        } else if ap.band == .ghz6 && (ehtWidth == 4 || he6Width >= 0) {
            if ehtWidth == 4 { width = 320; centerCh = ehtC1 != 0 ? ehtC1 : ehtC0 }
            else {
                switch he6Width {
                case 3: width = 160; centerCh = he6C1 != 0 ? he6C1 : he6C0
                case 2: width = 80; centerCh = he6C0
                case 1: width = 40; centerCh = he6C0
                default: width = 20
                }
            }
        } else {
            if ehtWidth == 4 { width = 320; centerCh = ehtC1 != 0 ? ehtC1 : ehtC0 }
            else if vhtWidth == 1 && vhtC0 > 0 {
                if vhtC1 != 0 && abs(vhtC1 - vhtC0) == 8 { width = 160; centerCh = vhtC1 }
                else if vhtC1 != 0 { width = 160; centerCh = vhtC0 }
                else { width = 80; centerCh = vhtC0 }
            } else if (vhtWidth == 2 || vhtWidth == 3) && vhtC0 > 0 { width = 160; centerCh = vhtC0 }
            else if (htSec == 1 || htSec == 3) && htAnyWidth { width = 40; centerCh = ap.channel + (htSec == 1 ? 2 : -2) }
        }
        ap.widthMHz = width
        ap.setBlock(centerChannel: centerCh)

        ap.streams = min(8, max(1, streams))
        ap.standard = eht ? "Wi-Fi 7" : he ? (ap.band == .ghz6 ? "Wi-Fi 6E" : "Wi-Fi 6") : vht ? "Wi-Fi 5" : ht ? "Wi-Fi 4"
            : ap.band == .ghz24 ? "802.11g" : "802.11a"
        ap.maxRateMbps = ChannelAnalysis.maxRate(standard: ap.standard, width: ap.widthMHz, streams: ap.streams)

        let privacy = privacyHint ?? (capInfo & 0x10 != 0)
        if rsn {
            var kind = owe ? "OWE" : sae && psk ? "WPA2/WPA3" : sae ? "WPA3" : enterprise ? "WPA2-Enterprise" : "WPA2"
            if enterprise && sae { kind = "WPA3-Enterprise" }
            if tkipOnly { kind += " (TKIP)" }
            ap.security = kind; ap.weakSecurity = tkipOnly; ap.openNetwork = false
        } else if wpa1 { ap.security = "WPA (TKIP)"; ap.weakSecurity = true }
        else if privacy { ap.security = "WEP"; ap.weakSecurity = true }
        else if ap.security.isEmpty { ap.security = "Open"; ap.openNetwork = true; ap.weakSecurity = true }
    }

    private static func parseRSN(_ d: [UInt8], _ ap: inout SeenNetwork, _ tkipOnly: inout Bool, _ sae: inout Bool, _ psk: inout Bool,
                                 _ enterprise: inout Bool, _ owe: inout Bool) {
        var o = 2 + 4
        guard d.count >= o + 2 else { return }
        let pc = Int(d[o]) | Int(d[o + 1]) << 8; o += 2
        var anyStrong = false, anyTkip = false
        var k = 0
        while k < pc && o + 4 <= d.count {
            let t = d[o + 3]
            if t == 2 { anyTkip = true } else if [4, 8, 9, 10].contains(t) { anyStrong = true }
            k += 1; o += 4
        }
        tkipOnly = anyTkip && !anyStrong
        guard d.count >= o + 2 else { return }
        let ac = Int(d[o]) | Int(d[o + 1]) << 8; o += 2
        k = 0
        while k < ac && o + 4 <= d.count {
            let t = d[o + 3]
            if [2, 4, 6].contains(t) { psk = true }
            else if [8, 9, 24, 25].contains(t) { sae = true }
            else if [1, 3, 5, 11, 12, 13].contains(t) { enterprise = true }
            else if t == 18 { owe = true }
            k += 1; o += 4
        }
        if d.count >= o + 2 {
            let caps = Int(d[o]) | Int(d[o + 1]) << 8
            ap.pmf = caps & 0x40 != 0 ? "required" : caps & 0x80 != 0 ? "optional" : ""
        }
    }
}
