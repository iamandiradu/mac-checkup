import Foundation
import CheckupCore

/// What an open TCP port usually means, in plain words, and how much attention it deserves.
struct PortInfo: Equatable {
    var name: String
    var meaning: String
    var risk: Severity      // .ok normal, .warning worth checking, .critical risky when reachable from other computers
    /// macOS sharing service behind the port: the "Turn off…" action opens Sharing settings with this hint.
    var sharingService: String?
}

/// Port knowledge (ported from SMD Win PortKnowledge, extended for macOS sharing services).
enum PortKnowledge {
    private struct Entry { let name: String; let key: String; let text: String; let level: Int; let sharing: String? }

    private static let known: [Int: Entry] = [
        7: Entry(name: "Echo", key: "7", text: "Old echo service — nothing on a Mac needs it", level: 1, sharing: nil),
        9: Entry(name: "Discard", key: "9", text: "Old discard service — nothing on a Mac needs it", level: 1, sharing: nil),
        19: Entry(name: "Chargen", key: "19", text: "Old character generator — can be abused for attacks, better turned off", level: 2, sharing: nil),
        21: Entry(name: "FTP", key: "21", text: "FTP file transfer — sends passwords unencrypted", level: 2, sharing: nil),
        22: Entry(name: "SSH", key: "22", text: "Remote Login (SSH) — fine when it is yours and has a strong password", level: 1, sharing: "remoteLogin"),
        23: Entry(name: "Telnet", key: "23", text: "Telnet — remote console without encryption, should not be open", level: 2, sharing: nil),
        25: Entry(name: "SMTP", key: "25", text: "SMTP e-mail server", level: 1, sharing: nil),
        53: Entry(name: "DNS", key: "53", text: "DNS — name lookups (normal on a router)", level: 0, sharing: nil),
        80: Entry(name: "HTTP", key: "80", text: "Web page (HTTP) — on a router or printer: its settings page", level: 0, sharing: nil),
        88: Entry(name: "Kerberos", key: "88", text: "Kerberos — macOS sign-in service for sharing, normal on a Mac", level: 0, sharing: nil),
        110: Entry(name: "POP3", key: "110", text: "POP3 e-mail", level: 1, sharing: nil),
        135: Entry(name: "RPC", key: "135", text: "Windows RPC — normal on Windows PCs, must not be reachable from the internet", level: 0, sharing: nil),
        139: Entry(name: "NetBIOS", key: "139", text: "Windows file sharing (NetBIOS) — normal in a home network", level: 1, sharing: nil),
        143: Entry(name: "IMAP", key: "143", text: "IMAP e-mail", level: 1, sharing: nil),
        443: Entry(name: "HTTPS", key: "443", text: "Secure web page (HTTPS)", level: 0, sharing: nil),
        445: Entry(name: "SMB", key: "445", text: "File Sharing (SMB) — normal at home, dangerous if open to the internet", level: 1, sharing: "fileSharing"),
        515: Entry(name: "LPD", key: "515", text: "Printer (LPD)", level: 0, sharing: nil),
        548: Entry(name: "AFP", key: "548", text: "Old Apple file sharing (AFP) — replaced by SMB, better turned off", level: 1, sharing: "fileSharing"),
        554: Entry(name: "RTSP", key: "554", text: "Video stream (RTSP) — cameras and recorders", level: 1, sharing: nil),
        631: Entry(name: "IPP", key: "631", text: "Printing (IPP / CUPS) — normal on printers; on a Mac it means Printer Sharing", level: 0, sharing: "printerSharing"),
        1433: Entry(name: "SQL Server", key: "1433", text: "Microsoft SQL Server database", level: 1, sharing: nil),
        1723: Entry(name: "PPTP", key: "1723", text: "Old VPN (PPTP) — weak encryption", level: 2, sharing: nil),
        1900: Entry(name: "UPnP", key: "1900", text: "UPnP — devices announcing themselves in the network", level: 1, sharing: nil),
        3031: Entry(name: "Remote Apple Events", key: "3031", text: "Remote Apple Events — other Macs can control apps on this one", level: 1, sharing: "remoteAppleEvents"),
        3283: Entry(name: "ARD", key: "3283", text: "Remote Management (Apple Remote Desktop)", level: 1, sharing: "remoteManagement"),
        3306: Entry(name: "MySQL", key: "3306", text: "MySQL database", level: 1, sharing: nil),
        3389: Entry(name: "RDP", key: "3389", text: "Remote Desktop — only with a strong password, never open to the internet", level: 2, sharing: nil),
        5000: Entry(name: "AirPlay", key: "5000", text: "AirPlay Receiver (or the control panel of a device) — normal on a Mac", level: 0, sharing: "airplay"),
        5353: Entry(name: "mDNS", key: "5353", text: "Bonjour (mDNS) — devices finding each other, normal", level: 0, sharing: nil),
        5432: Entry(name: "PostgreSQL", key: "5432", text: "PostgreSQL database", level: 1, sharing: nil),
        5900: Entry(name: "VNC", key: "5900", text: "Screen Sharing (VNC) — check that it has a strong password", level: 2, sharing: "screenSharing"),
        7000: Entry(name: "AirPlay", key: "7000", text: "AirPlay Receiver — normal on a Mac", level: 0, sharing: "airplay"),
        8000: Entry(name: "HTTP-alt", key: "8000", text: "Web control panel of a device or a test server", level: 1, sharing: nil),
        8080: Entry(name: "HTTP-proxy", key: "8080", text: "Web proxy or the control panel of a device", level: 1, sharing: nil),
        8443: Entry(name: "HTTPS-alt", key: "8443", text: "Secure web control panel of a device", level: 0, sharing: nil),
        9100: Entry(name: "JetDirect", key: "9100", text: "Printer (raw printing) — normal on a printer", level: 0, sharing: nil),
        27036: Entry(name: "Steam", key: "27036", text: "Steam (game streaming in the home network)", level: 0, sharing: nil),
        37777: Entry(name: "Dahua", key: "37777", text: "Dahua camera / recorder service", level: 1, sharing: nil),
    ]

    /// Ports the "common ports" presets check.
    static let common = [21, 22, 23, 25, 53, 80, 88, 110, 135, 139, 143, 443, 445, 515, 548, 554, 631, 1433, 1723, 1900, 3031, 3283, 3306,
                         3389, 5000, 5432, 5900, 7000, 8000, 8080, 8443, 9100, 27036, 37777]
    /// Ports for printers and cameras.
    static let printerCamera = [80, 443, 515, 554, 631, 8000, 8080, 8443, 9100, 37777, 34567, 8899]
    /// Upper limit of a scan.
    static let maxPorts = 5000

    static func describe(port: Int) -> PortInfo? {
        if let k = known[port] {
            let risk: Severity = k.level == 0 ? .ok : k.level == 1 ? .warning : .critical
            return PortInfo(name: k.name, meaning: L.s("net.port.\(k.key)", k.text), risk: risk, sharingService: k.sharing)
        }
        if port >= 49152 {
            return PortInfo(name: L.s("net.port.dynamicName", "Dynamic"), meaning: L.s("net.port.dynamic", "macOS or an app, dynamic port — usually normal"), risk: .ok, sharingService: nil)
        }
        return nil
    }

    static func riskTitle(_ s: Severity) -> String {
        switch s {
        case .critical: L.s("net.port.risky", "Risky")
        case .warning: L.s("net.port.check", "Check")
        default: L.s("net.port.normal", "Normal")
        }
    }

    static func unknownMeaning() -> String { L.s("net.port.unknown", "Not a well-known port — a program or device of its own") }

    /// Parses "80, 443, 8000-8010" (also used by the scanner form). Pure.
    static func parsePortList(_ text: String) -> [Int] {
        var out: [Int] = []
        for part in text.split(whereSeparator: { $0 == "," || $0 == " " || $0 == ";" }) {
            let p = part.trimmingCharacters(in: .whitespaces)
            if let dash = p.firstIndex(of: "-"), let a = Int(p[..<dash]), let b = Int(p[p.index(after: dash)...]) {
                let lo = max(1, min(a, b)), hi = min(65535, max(a, b))
                if lo <= hi { out.append(contentsOf: lo...hi) }
            } else if let v = Int(p), (1...65535).contains(v) { out.append(v) }
        }
        var seen = Set<Int>()
        return out.filter { seen.insert($0).inserted }
    }
}

/// What a connection is most likely for, from its port (ported from SMD Win NetPortServices, macOS additions).
/// Service names are short technical labels, not translated.
enum PortServices {
    private static let tcp: [Int: String] = [
        20: "FTP data", 21: "FTP", 22: "SSH", 23: "Telnet", 25: "Mail (SMTP)", 53: "DNS", 80: "Web (HTTP)", 88: "Kerberos",
        110: "Mail (POP3)", 119: "News (NNTP)", 135: "Windows RPC", 139: "Windows sharing (NetBIOS)", 143: "Mail (IMAP)",
        389: "Directory (LDAP)", 443: "Web (HTTPS)", 445: "File sharing (SMB)", 465: "Mail (SMTPS)", 548: "File sharing (AFP)",
        587: "Mail (submission)", 631: "Printing (IPP)", 636: "Directory (LDAPS)", 853: "Encrypted DNS (DoT)", 993: "Mail (IMAPS)",
        995: "Mail (POP3S)", 1194: "VPN (OpenVPN)", 1433: "SQL Server", 1723: "VPN (PPTP)", 1883: "IoT (MQTT)", 1935: "Live streaming (RTMP)",
        3031: "Remote Apple Events", 3283: "Apple Remote Desktop", 3306: "MySQL", 3389: "Remote Desktop", 5000: "AirPlay",
        5222: "Chat (XMPP)", 5223: "Apple push (APNs)", 5228: "Google push / Play", 5353: "Local discovery (mDNS)", 5432: "PostgreSQL",
        5900: "Screen sharing (VNC)", 5938: "TeamViewer", 6568: "AnyDesk", 7000: "AirPlay", 8080: "Web (alternate)",
        8443: "Web (HTTPS alternate)", 8883: "IoT (MQTT TLS)", 9100: "Printer (raw)",
    ]
    private static let udp: [Int: String] = [
        53: "DNS", 67: "DHCP", 68: "DHCP", 123: "Time (NTP)", 137: "Windows names (NetBIOS)", 138: "Windows sharing (NetBIOS)",
        443: "Web (QUIC / HTTP/3)", 500: "VPN (IPsec)", 1194: "VPN (OpenVPN)", 1900: "Device discovery (SSDP)", 3283: "Apple Remote Desktop",
        3478: "Calls (STUN/TURN)", 3479: "Calls (STUN/TURN)", 3480: "Calls (STUN/TURN)", 3702: "Device discovery (WS-Discovery)",
        4500: "VPN (IPsec NAT-T)", 5353: "Local discovery (mDNS)", 5355: "Local names (LLMNR)", 7000: "AirPlay", 51820: "VPN (WireGuard)",
    ]

    /// The remote port decides first; the local one names incoming connections ("… (incoming)").
    static func name(remotePort: Int?, localPort: Int?, udp isUDP: Bool) -> String {
        let table = isUDP ? udp : tcp
        guard let r = remotePort else { return localPort.flatMap { table[$0] } ?? "" }
        if let s = table[r] { return s }
        if isUDP && (19302...19309).contains(r) { return "Calls (Google STUN)" }
        if isUDP && (16384...16403).contains(r) { return "Calls (FaceTime)" }
        if isUDP && (50000...59999).contains(r) && (localPort ?? 0) >= 50000 { return "" }
        if (27015...27050).contains(r) { return "Games (Steam)" }
        if (6881...6889).contains(r) { return "File sharing (BitTorrent)" }
        if r >= 49152, let l = localPort, let s = table[l] { return s + " (incoming)" }
        return ""
    }
}
