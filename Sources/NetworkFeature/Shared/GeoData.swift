import Foundation
import CheckupCore

/// Files bundled with the module (Resources/Data).
enum NetResources {
    static func url(_ name: String, _ ext: String) -> URL? {
        NetworkModule.resourceBundle.url(forResource: name, withExtension: ext, subdirectory: "Resources/Data")
    }
    static func data(_ name: String, _ ext: String) -> Data? { url(name, ext).flatMap { try? Data(contentsOf: $0) } }
}

/// Inflates a gzip file (RFC 1952) with the system zlib (raw DEFLATE through NSData).
enum Gzip {
    static func decompress(_ d: Data) -> Data? {
        let b = [UInt8](d)
        guard b.count > 18, b[0] == 0x1F, b[1] == 0x8B, b[2] == 8 else { return nil }
        let flags = b[3]
        var p = 10
        if flags & 0x04 != 0 { guard p + 2 <= b.count else { return nil }; p += 2 + Int(b[p]) | Int(b[p + 1]) << 8 }
        if flags & 0x08 != 0 { while p < b.count && b[p] != 0 { p += 1 }; p += 1 }
        if flags & 0x10 != 0 { while p < b.count && b[p] != 0 { p += 1 }; p += 1 }
        if flags & 0x02 != 0 { p += 2 }
        guard p < b.count - 8 else { return nil }
        let raw = Data(b[p..<(b.count - 8)]) as NSData
        return try? raw.decompressed(using: .zlib) as Data
    }
}

/// Offline country of a public IPv4 address. Data: DB-IP Lite "IP to Country" (CC BY 4.0, db-ip.com),
/// the same packed table as SMD Win (geo-country-v4.bin: gzip, "SMDGEO1\0", uint32 LE count, country codes, entries).
final class GeoIP: @unchecked Sendable {
    static let shared = GeoIP()
    static let attribution = "IP to country data by DB-IP (db-ip.com), CC BY 4.0"
    private var starts: [UInt32] = []
    private var country: [UInt8] = []
    private var codes: [String] = []
    private var loaded = false
    private let lock = NSLock()

    /// Pure loader of the unpacked table (unit-tested with a tiny table).
    static func parse(_ d: [UInt8]) -> (starts: [UInt32], country: [UInt8], codes: [String])? {
        guard d.count >= 13, String(bytes: d[0..<7], encoding: .ascii) == "SMDGEO1" else { return nil }
        let count = Int(d[8]) | Int(d[9]) << 8 | Int(d[10]) << 16 | Int(d[11]) << 24
        let n = Int(d[12])
        var p = 13
        var codes: [String] = []
        for _ in 0..<n { guard p + 2 <= d.count else { return nil }; codes.append(String(bytes: d[p..<p + 2], encoding: .ascii) ?? "??"); p += 2 }
        guard p + count * 5 <= d.count else { return nil }
        var starts = [UInt32](repeating: 0, count: count), ctry = [UInt8](repeating: 0, count: count)
        for i in 0..<count {
            starts[i] = UInt32(d[p]) << 24 | UInt32(d[p + 1]) << 16 | UInt32(d[p + 2]) << 8 | UInt32(d[p + 3])
            ctry[i] = d[p + 4]; p += 5
        }
        return (starts, ctry, codes)
    }

    private func ensureLoaded() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if loaded { return !starts.isEmpty }
        loaded = true
        guard let gz = NetResources.data("geo-country-v4", "bin"), let raw = Gzip.decompress(gz),
              let t = Self.parse([UInt8](raw)) else { AppLog.warning("GeoIP: country table not available"); return false }
        starts = t.starts; country = t.country; codes = t.codes
        return true
    }

    /// Two-letter country code, nil for private/unknown/IPv6 addresses.
    func countryCode(_ ip: String) -> String? {
        guard let v = NetAddress.ipv4Value(ip), NetAddress.isPublic(ip), ensureLoaded() else { return nil }
        return Self.lookup(v, starts: starts, country: country, codes: codes)
    }

    static func lookup(_ v: UInt32, starts: [UInt32], country: [UInt8], codes: [String]) -> String? {
        var lo = 0, hi = starts.count - 1, found = -1
        while lo <= hi {
            let mid = (lo + hi) / 2
            if starts[mid] <= v { found = mid; lo = mid + 1 } else { hi = mid - 1 }
        }
        guard found >= 0 else { return nil }
        let c = Int(country[found])
        return c == 255 || c >= codes.count ? nil : codes[c]
    }

    /// "Germany (DE)" in the current language, "" when unknown.
    func countryDisplay(_ ip: String) -> String {
        guard let cc = countryCode(ip) else { return "" }
        let name = LanguageStore.shared.locale.localizedString(forRegionCode: cc) ?? cc
        return "\(name) (\(cc))"
    }
}

/// MAC vendor lookup from the bundled IEEE OUI table (same file as SMD Win).
final class OUI: @unchecked Sendable {
    static let shared = OUI()
    private var table: [String: String]?
    private let lock = NSLock()

    static func parse(_ text: String) -> [String: String] {
        var t: [String: String] = [:]
        t.reserveCapacity(32000)
        text.enumerateLines { line, _ in
            guard line.count > 7 else { return }
            let idx = line.index(line.startIndex, offsetBy: 6)
            guard line[idx] == "," else { return }
            t[String(line[..<idx])] = String(line[line.index(after: idx)...])
        }
        return t
    }

    /// Normalised 6 hex characters of a MAC ("8:0:20:1:2:3" -> "080020").
    static func prefix(_ mac: String) -> String? {
        let parts = mac.split(whereSeparator: { $0 == ":" || $0 == "-" })
        if parts.count >= 3 {
            let p = parts.prefix(3).map { $0.count == 1 ? "0" + $0 : String($0) }
            let s = p.joined().uppercased()
            return s.count == 6 ? s : nil
        }
        let clean = mac.replacingOccurrences(of: ".", with: "").uppercased()
        return clean.count >= 6 ? String(clean.prefix(6)) : nil
    }

    /// Locally administered (randomised / private) MAC: the vendor is hidden on purpose.
    static func isLocallyAdministered(_ mac: String) -> Bool {
        guard let p = prefix(mac), let first = UInt8(p.prefix(2), radix: 16) else { return false }
        return first & 0x02 != 0
    }

    /// Normalised display form "08:00:20:01:02:03".
    static func normalize(_ mac: String) -> String {
        let parts = mac.split(whereSeparator: { $0 == ":" || $0 == "-" })
        guard parts.count == 6 else { return mac.lowercased() }
        return parts.map { $0.count == 1 ? "0" + $0 : String($0) }.joined(separator: ":").lowercased()
    }

    func vendor(_ mac: String?) -> String? {
        guard let mac, let p = Self.prefix(mac), !Self.isLocallyAdministered(mac) else { return nil }
        lock.lock()
        if table == nil {
            table = NetResources.data("oui_database", "csv").flatMap { String(data: $0, encoding: .utf8) }.map(Self.parse) ?? [:]
        }
        let v = table?[p]
        lock.unlock()
        return v
    }
}

/// Approximate places for the route / DNS maps (offline: airport codes in router names and country centres).
enum GeoPlaces {
    struct Place: Equatable { var lat: Double; var lon: Double; var label: String; var precise: Bool }

    static let airports: [String: (String, Double, Double)] = [
        "otp": ("București", 44.43, 26.10), "buh": ("București", 44.43, 26.10), "clj": ("Cluj-Napoca", 46.77, 23.59), "ias": ("Iași", 47.16, 27.59),
        "tsr": ("Timișoara", 45.75, 21.23), "bud": ("Budapest", 47.50, 19.04), "sof": ("Sofia", 42.70, 23.32), "beg": ("Belgrade", 44.79, 20.45),
        "vie": ("Vienna", 48.21, 16.37), "prg": ("Prague", 50.08, 14.44), "waw": ("Warsaw", 52.23, 21.01), "ber": ("Berlin", 52.52, 13.40),
        "txl": ("Berlin", 52.52, 13.40), "fra": ("Frankfurt", 50.11, 8.68), "muc": ("Munich", 48.14, 11.58), "ham": ("Hamburg", 53.55, 9.99),
        "dus": ("Düsseldorf", 51.23, 6.78), "ams": ("Amsterdam", 52.37, 4.90), "bru": ("Brussels", 50.85, 4.35), "lhr": ("London", 51.51, -0.13),
        "lon": ("London", 51.51, -0.13), "man": ("Manchester", 53.48, -2.24), "dub": ("Dublin", 53.35, -6.26), "cdg": ("Paris", 48.86, 2.35),
        "par": ("Paris", 48.86, 2.35), "mrs": ("Marseille", 43.30, 5.37), "mad": ("Madrid", 40.42, -3.70), "bcn": ("Barcelona", 41.39, 2.17),
        "lis": ("Lisbon", 38.72, -9.14), "mil": ("Milan", 45.46, 9.19), "mxp": ("Milan", 45.46, 9.19), "lin": ("Milan", 45.46, 9.19),
        "fco": ("Rome", 41.90, 12.50), "zrh": ("Zurich", 47.38, 8.54), "gva": ("Geneva", 46.20, 6.14), "cph": ("Copenhagen", 55.68, 12.57),
        "arn": ("Stockholm", 59.33, 18.07), "sto": ("Stockholm", 59.33, 18.07), "osl": ("Oslo", 59.91, 10.75), "hel": ("Helsinki", 60.17, 24.94),
        "ath": ("Athens", 37.98, 23.73), "ist": ("Istanbul", 41.01, 28.98), "kbp": ("Kyiv", 50.45, 30.52), "iev": ("Kyiv", 50.45, 30.52),
        "kiv": ("Chișinău", 47.01, 28.86), "rix": ("Riga", 56.95, 24.11), "tll": ("Tallinn", 59.44, 24.75), "vno": ("Vilnius", 54.69, 25.28),
        "zag": ("Zagreb", 45.81, 15.98), "lju": ("Ljubljana", 46.06, 14.51), "mow": ("Moscow", 55.76, 37.62), "svo": ("Moscow", 55.76, 37.62),
        "dme": ("Moscow", 55.76, 37.62), "led": ("St Petersburg", 59.93, 30.34), "tlv": ("Tel Aviv", 32.09, 34.78), "dxb": ("Dubai", 25.20, 55.27),
        "jfk": ("New York", 40.71, -74.01), "nyc": ("New York", 40.71, -74.01), "lga": ("New York", 40.71, -74.01), "ewr": ("Newark", 40.74, -74.17),
        "iad": ("Washington", 38.95, -77.45), "was": ("Washington", 38.90, -77.04), "atl": ("Atlanta", 33.75, -84.39), "mia": ("Miami", 25.76, -80.19),
        "ord": ("Chicago", 41.88, -87.63), "chi": ("Chicago", 41.88, -87.63), "dfw": ("Dallas", 32.78, -96.80), "den": ("Denver", 39.74, -104.99),
        "lax": ("Los Angeles", 34.05, -118.24), "sjc": ("San Jose", 37.34, -121.89), "sfo": ("San Francisco", 37.77, -122.42),
        "sea": ("Seattle", 47.61, -122.33), "yyz": ("Toronto", 43.65, -79.38), "gru": ("São Paulo", -23.55, -46.63), "sin": ("Singapore", 1.35, 103.82),
        "hkg": ("Hong Kong", 22.32, 114.17), "nrt": ("Tokyo", 35.68, 139.69), "tyo": ("Tokyo", 35.68, 139.69), "icn": ("Seoul", 37.57, 126.98),
        "bom": ("Mumbai", 19.08, 72.88), "syd": ("Sydney", -33.87, 151.21), "jnb": ("Johannesburg", -26.20, 28.05),
    ]

    private static let centroidData = "AD:42.5,1.5;AE:24.3,54.5;AF:34.9,67.8;AL:41.3,20.1;AM:40.0,45.2;AO:-11.1,17.5;AR:-36.8,-65.0;AT:47.6,13.5;AU:-23.8,133.2;AZ:40.3,47.4;BA:44.2,18.0;BD:23.3,90.6;BE:50.6,4.5;BG:42.8,24.8;BH:26.0,50.5;BO:-16.6,-64.1;BR:-9.6,-57.1;BY:53.4,28.1;CA:56.0,-100.0;CD:-3.8,23.0;CH:46.8,8.3;CL:-37.7,-71.3;CM:6.7,13.1;CN:37.1,104.9;CO:4.5,-72.8;CR:9.8,-84.2;CU:21.7,-79.7;CY:35.0,33.3;CZ:49.7,15.9;DE:51.0,10.4;DK:56.0,10.0;DO:18.8,-70.5;DZ:29.5,3.0;EC:-1.6,-78.8;EE:58.5,25.9;EG:28.1,31.5;ES:40.3,-4.4;ET:9.0,39.2;FI:65.5,25.7;FR:46.6,2.4;GB:53.0,-1.5;GE:42.1,43.5;GH:8.1,-1.0;GR:39.9,23.2;GT:15.5,-90.1;HK:22.3,114.2;HN:14.7,-86.4;HR:44.8,16.5;HU:47.4,19.1;ID:0.1,113.9;IE:53.6,-7.7;IL:32.0,35.2;IN:24.1,83.6;IQ:33.3,44.5;IR:33.6,53.2;IS:65.3,-19.3;IT:43.2,12.5;JM:18.2,-77.3;JO:31.2,36.6;JP:35.7,136.0;KE:1.2,37.8;KG:41.3,74.1;KH:12.7,105.0;KR:36.8,127.5;KW:29.2,47.7;KZ:47.1,65.1;LB:33.8,35.8;LK:7.6,80.9;LT:55.1,23.7;LU:49.7,6.0;LV:56.8,25.0;LY:28.3,16.6;MA:28.6,-9.5;MD:47.0,28.5;ME:42.7,19.4;MK:41.7,21.7;MN:47.2,104.7;MT:35.9,14.4;MX:23.8,-102.9;MY:3.7,114.6;NG:9.7,8.4;NL:52.2,5.3;NO:61.0,9.0;NP:28.3,84.4;NZ:-43.5,171.0;OM:20.8,56.4;PA:8.5,-80.4;PE:-7.9,-74.0;PH:15.4,121.8;PK:30.7,69.3;PL:51.8,19.5;PR:18.3,-66.4;PT:39.7,-8.0;PY:-23.3,-57.6;QA:25.2,51.2;RO:45.9,25.2;RS:43.8,20.9;RU:61.5,96.0;SA:24.1,44.1;SE:63.0,16.8;SG:1.35,103.8;SI:46.1,15.0;SK:48.8,19.3;SN:13.8,-14.6;SY:35.1,37.9;TH:13.0,100.7;TN:34.1,9.8;TR:38.5,37.2;TW:23.9,121.1;TZ:-6.5,34.2;UA:48.6,30.2;UG:1.3,31.9;US:39.5,-98.4;UY:-32.8,-56.1;UZ:41.0,65.6;VE:7.2,-66.8;VN:16.9,105.9;ZA:-28.3,25.0;ZM:-13.0,27.9;ZW:-18.8,29.6"

    static let centroids: [String: (Double, Double)] = {
        var d: [String: (Double, Double)] = [:]
        for e in centroidData.split(separator: ";") {
            let p = e.split(separator: ":"); guard p.count == 2 else { continue }
            let ll = p[1].split(separator: ","); guard ll.count == 2, let la = Double(ll[0]), let lo = Double(ll[1]) else { continue }
            d[String(p[0])] = (la, lo)
        }
        return d
    }()

    /// City from an airport code in a router name ("fra16s52-in-f14.1e100.net" -> Frankfurt).
    static func airport(fromHost host: String?) -> (String, Double, Double)? {
        guard let host, !host.isEmpty else { return nil }
        let chars = Array(host.lowercased())
        var i = 0
        while i + 3 < chars.count {
            let startOK = i == 0 || chars[i - 1] == "." || chars[i - 1] == "-"
            if startOK, chars[i].isLetter, chars[i + 1].isLetter, chars[i + 2].isLetter, chars[i + 3].isNumber {
                if let a = airports[String(chars[i...i + 2])] { return a }
            }
            i += 1
        }
        return nil
    }

    /// Best place known for an address (online lookup when present, then airport code, then country centre).
    static func locate(_ ip: String, host: String?, online: IPInfoLookup.Info?) -> Place? {
        guard NetAddress.isIPAddress(ip), !NetAddress.isPrivate(ip), !NetAddress.isCarrierNat(ip) else { return nil }
        if let a = airport(fromHost: host) { return Place(lat: a.1, lon: a.2, label: a.0, precise: true) }
        if let o = online, o.lat != 0 || o.lon != 0 { return Place(lat: o.lat, lon: o.lon, label: o.city.isEmpty ? o.country : o.city, precise: true) }
        if let cc = GeoIP.shared.countryCode(ip), let c = centroids[cc] { return Place(lat: c.0, lon: c.1, label: cc, precise: false) }
        return nil
    }

    /// Anycast check (pure, unit-tested): a hop whose place cannot be true for its delay is moved to the first located hop.
    /// Companies that answer from many cities under one address are listed at their head office (Cloudflare in San Francisco
    /// while it answers from Bucharest in 16 ms). Light in fibre covers about 100 km per ms of round trip.
    static func plausible(_ items: [(hop: Int, place: Place, ms: Double?, target: Bool)]) -> [(hop: Int, place: Place, target: Bool, moved: Bool)] {
        var anchor: (place: Place, ms: Double)?
        var out: [(hop: Int, place: Place, target: Bool, moved: Bool)] = []
        for i in items {
            var place = i.place
            var moved = false
            if let an = anchor, let ms = i.ms {
                let reach = max(0, ms - an.ms) * 100 + 300
                if km(an.place.lat, an.place.lon, place.lat, place.lon) > max(1000, reach * 1.5) {
                    place = an.place
                    moved = true
                }
            }
            if anchor == nil, let m0 = i.ms { anchor = (place, m0) }
            out.append((i.hop, place, i.target, moved))
        }
        return out
    }

    /// Great-circle distance in km.
    static func km(_ lat1: Double, _ lon1: Double, _ lat2: Double, _ lon2: Double) -> Double {
        let r = Double.pi / 180, dLat = (lat2 - lat1) * r, dLon = (lon2 - lon1) * r
        let h = sin(dLat / 2) * sin(dLat / 2) + cos(lat1 * r) * cos(lat2 * r) * sin(dLon / 2) * sin(dLon / 2)
        return 6371 * 2 * asin(min(1, sqrt(h)))
    }
}

/// Opt-in owner / city lookup from ipinfo.io (only after the user agrees; cached for the session).
actor IPInfoLookup {
    static let shared = IPInfoLookup()
    struct Info: Equatable, Sendable { var org: String; var city: String; var country: String; var lat: Double; var lon: Double }
    private var cache: [String: Info?] = [:]
    nonisolated static let consentKey = "network.onlineIpInfo"

    func cached(_ ip: String) -> Info? { cache[ip] ?? nil }
    func all() -> [String: Info] { cache.compactMapValues { $0 } }

    /// "AS15169 Google LLC" -> "Google LLC".
    nonisolated static func ownerName(_ org: String) -> String {
        guard org.hasPrefix("AS"), let space = org.firstIndex(of: " ") else { return org }
        let num = org[org.index(org.startIndex, offsetBy: 2)..<space]
        return num.allSatisfy(\.isNumber) ? String(org[org.index(after: space)...]) : org
    }

    nonisolated static func parse(_ data: Data) -> Info? {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        func s(_ k: String) -> String { o[k] as? String ?? "" }
        let loc = s("loc").split(separator: ",")
        let lat = loc.count == 2 ? Double(loc[0]) ?? 0 : 0, lon = loc.count == 2 ? Double(loc[1]) ?? 0 : 0
        return Info(org: ownerName(s("org")), city: s("city"), country: s("country"), lat: lat, lon: lon)
    }

    /// Looks up the public addresses not looked up yet, at most 4 at a time.
    func lookup(_ ips: [String]) async {
        let todo = Array(Set(ips.filter { NetAddress.isPublic($0) && cache[$0] == nil }))
        guard !todo.isEmpty else { return }
        let session = URLSession(configuration: .ephemeral)
        var index = 0
        while index < todo.count {
            let batch = todo[index..<min(index + 4, todo.count)]
            index += 4
            let results: [(String, Info?)] = await withTaskGroup(of: (String, Info?).self) { g in
                for ip in batch {
                    g.addTask {
                        guard let url = URL(string: "https://ipinfo.io/\(ip)/json") else { return (ip, nil) }
                        var req = URLRequest(url: url, timeoutInterval: 6)
                        req.setValue("application/json", forHTTPHeaderField: "Accept")
                        guard let (d, _) = try? await session.data(for: req) else { return (ip, nil) }
                        return (ip, IPInfoLookup.parse(d))
                    }
                }
                var out: [(String, Info?)] = []
                for await r in g { out.append(r) }
                return out
            }
            for (ip, info) in results { cache[ip] = .some(info) }
        }
    }
}
