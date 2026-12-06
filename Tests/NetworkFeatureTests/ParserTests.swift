import XCTest
import CheckupCore
@testable import NetworkFeature

/// Parsers of command-line tool output, with fixtures captured on macOS (user names replaced).
final class ParserTests: XCTestCase {
    override class func setUp() { TestSupport.useTemporaryDataFolder() }

    // MARK: nettop

    func testNettopProcesses() {
        let csv = ",bytes_in,bytes_out,\nsyslogd.574,0,74883,\napsd.581,5743,14195,\nGoogle Chrome He.1309,100,200,\n"
        let p = NettopParser.parseProcesses(csv)
        XCTAssertEqual(p.count, 3)
        XCTAssertEqual(p[0], AppTraffic(pid: 574, name: "syslogd", bytesIn: 0, bytesOut: 74883))
        XCTAssertEqual(p[2].name, "Google Chrome He")
        XCTAssertEqual(p[2].pid, 1309)
    }

    func testNettopConnections() {
        let csv = """
        ,state,bytes_in,bytes_out,
        syslogd.574,,0,74883,
        udp4 *:53592<->*:*,,0,74883,
        apsd.581,,5743,14195,
        tcp4 10.7.169.29:49195<->17.57.146.29:5223,Established,5743,14195,
        """
        let c = NettopParser.parseConnections(csv)
        XCTAssertEqual(c.count, 2)
        XCTAssertEqual(c[0].processName, "syslogd")
        XCTAssertTrue(c[0].isUDP)
        XCTAssertFalse(c[0].hasRemote)
        XCTAssertEqual(c[1].pid, 581)
        XCTAssertEqual(c[1].proto, "tcp4")
        XCTAssertEqual(c[1].localHost, "10.7.169.29")
        XCTAssertEqual(c[1].localPort, 49195)
        XCTAssertEqual(c[1].remoteHost, "17.57.146.29")
        XCTAssertEqual(c[1].remotePort, 5223)
        XCTAssertEqual(c[1].state, "Established")
        XCTAssertEqual(c[1].bytesIn, 5743)
        XCTAssertTrue(c[1].hasRemote)
    }

    func testNettopRatesAndCounterRollback() {
        let a = [AppTraffic(pid: 1, name: "a", bytesIn: 1000, bytesOut: 500), AppTraffic(pid: 2, name: "b", bytesIn: 9000, bytesOut: 9000)]
        let b = [AppTraffic(pid: 1, name: "a", bytesIn: 3000, bytesOut: 1500), AppTraffic(pid: 2, name: "b", bytesIn: 10, bytesOut: 10),
                 AppTraffic(pid: 3, name: "c", bytesIn: 50, bytesOut: 50)]
        let r = NettopParser.rates(previous: a, current: b, dt: 2)
        XCTAssertEqual(r[0].downBps, 1000)
        XCTAssertEqual(r[0].upBps, 500)
        XCTAssertEqual(r[1].downBps, 0)      // restarted process: counter went back
        XCTAssertEqual(r[2].downBps, 0)      // new process: no previous sample
        XCTAssertTrue(NettopParser.rates(previous: a, current: b, dt: 0).allSatisfy { $0.downBps == 0 })
    }

    func testSplitNamePID() {
        XCTAssertEqual(NettopParser.splitNamePID("com.apple.WebKit.Networking.812")?.0, "com.apple.WebKit.Networking")
        XCTAssertEqual(NettopParser.splitNamePID("com.apple.WebKit.Networking.812")?.1, 812)
        XCTAssertNil(NettopParser.splitNamePID("noPid"))
    }

    // MARK: netstat / lsof

    func testNetstatNameWithSpaces() {
        let text = """
        Active Internet connections (including servers)
        Proto Recv-Q Send-Q  Local Address          Foreign Address        (state)         rxbytes      txbytes  rhiwat  shiwat    process:pid    state  options           gencnt    flags   flags1 usscnt rtncnt fltrs
        tcp4       0      0  10.7.169.29.64094      3.174.18.56.443        ESTABLISHED        13358         3375  131072  131328 Google Chrome He:1309   00102 00000008 0000000000df2482 20000080 04000900      3      0 000004
        tcp4       0      0  *.22                   *.*                    LISTEN                 0            0  131072  131072        launchd:1      00100 00000006 0000000000000a1c 00000000 00000800      1      0 000004
        tcp6       0      0  ::1.631                *.*                    LISTEN                 0            0  131072  131072        cupsd:512      00100 00000006 0000000000000a1d 00000000 00000800      1      0 000004
        """
        let e = ConnectionsParser.netstat(text)
        XCTAssertEqual(e.count, 3)
        XCTAssertEqual(e[0].processName, "Google Chrome He")
        XCTAssertEqual(e[0].pid, 1309)
        XCTAssertEqual(e[0].localHost, "10.7.169.29")
        XCTAssertEqual(e[0].localPort, 64094)
        XCTAssertEqual(e[0].remoteHost, "3.174.18.56")
        XCTAssertEqual(e[0].remotePort, 443)
        XCTAssertEqual(e[0].state, "ESTABLISHED")
        XCTAssertEqual(e[0].rxBytes, 13358)
        XCTAssertEqual(e[0].txBytes, 3375)
        let l = ConnectionsParser.listening(fromNetstat: e)
        XCTAssertEqual(l.count, 2)
        XCTAssertEqual(l[0].port, 22)
        XCTAssertEqual(l[0].command, "launchd")
        XCTAssertFalse(l[0].isLoopback)
        XCTAssertEqual(l[1].port, 631)
        XCTAssertTrue(l[1].ipv6)
        XCTAssertTrue(l[1].isLoopback)
    }

    func testLsofListening() {
        let text = """
        COMMAND     PID USER   FD   TYPE             DEVICE SIZE/OFF NODE NAME
        stable     1364 user   30u  IPv4 0x5113fe94ecdd979e      0t0  TCP 127.0.0.1:9277 (LISTEN)
        rapportd    600 user    9u  IPv6 0x5113fe94ecdd9000      0t0  TCP *:49152 (LISTEN)
        Some\\x20App 700 user   9u  IPv4 0x5113fe94ecdd9001      0t0  TCP 10.0.0.2:5000->10.0.0.3:6000 (ESTABLISHED)
        """
        let l = ConnectionsParser.lsofListening(text)
        XCTAssertEqual(l.count, 2)
        XCTAssertEqual(l[0].command, "stable")
        XCTAssertEqual(l[0].pid, 1364)
        XCTAssertEqual(l[0].address, "127.0.0.1")
        XCTAssertEqual(l[0].port, 9277)
        XCTAssertTrue(l[0].isLoopback)
        XCTAssertEqual(l[1].address, "*")
        XCTAssertTrue(l[1].ipv6)
    }

    func testSplitEndpoint() {
        XCTAssertEqual(NetAddress.splitEndpoint("10.0.0.1.443").host, "10.0.0.1")
        XCTAssertEqual(NetAddress.splitEndpoint("10.0.0.1.443").port, 443)
        XCTAssertEqual(NetAddress.splitEndpoint("10.0.0.1:80").port, 80)
        XCTAssertEqual(NetAddress.splitEndpoint("[::1]:631").host, "::1")
        XCTAssertNil(NetAddress.splitEndpoint("*.*").port)
        XCTAssertEqual(NetAddress.splitEndpoint("*.22").port, 22)
    }

    // MARK: ping / traceroute

    func testPingReplyLines() {
        XCTAssertEqual(PingParser.reply("64 bytes from 8.8.8.8: icmp_seq=3 ttl=117 time=12.345 ms"),
                       .reply(ms: 12.345, from: "8.8.8.8", seq: 3, ttl: 117))
        XCTAssertEqual(PingParser.reply("Request timeout for icmp_seq 7"), .timeout(seq: 7))
        XCTAssertEqual(PingParser.reply("92 bytes from 10.0.0.1: Destination Host Unreachable"), .unreachable(from: "10.0.0.1"))
        XCTAssertNil(PingParser.reply("PING 8.8.8.8 (8.8.8.8): 56 data bytes"))
    }

    func testPingSummary() {
        let text = """
        --- 8.8.8.8 ping statistics ---
        10 packets transmitted, 9 packets received, 10.0% packet loss
        round-trip min/avg/max/stddev = 10.1/12.2/15.3/1.4 ms
        """
        let s = PingParser.summary(text)
        XCTAssertEqual(s?.transmitted, 10)
        XCTAssertEqual(s?.received, 9)
        XCTAssertEqual(s?.lossPercent, 10)
        XCTAssertEqual(s?.min, 10.1)
        XCTAssertEqual(s?.avg, 12.2)
        XCTAssertEqual(s?.max, 15.3)
        XCTAssertEqual(s?.stddev, 1.4)
    }

    func testTraceParser() {
        XCTAssertEqual(TraceParser.destination("traceroute to example.com (93.184.216.34), 64 hops max, 40 byte packets"), "93.184.216.34")
        let h = TraceParser.hop(" 1  192.168.1.1  1.234 ms  1.100 ms  0.998 ms")
        XCTAssertEqual(h?.index, 1)
        XCTAssertEqual(h?.address, "192.168.1.1")
        XCTAssertEqual(h?.answered.count, 3)
        let star = TraceParser.hop(" 4  * * *")
        XCTAssertNil(star?.address)
        XCTAssertEqual(star?.lossPercent, 100)
        let mixed = TraceParser.hop(" 5  80.1.1.1  10.0 ms  80.1.1.2  12.0 ms *")
        XCTAssertEqual(mixed?.otherAddresses, ["80.1.1.2"])
        XCTAssertEqual(mixed?.times.count, 3)
        XCTAssertNil(TraceParser.hop("traceroute to x"))
    }

    func testAnycastPlacesAreMovedToNearbyHop() {
        let buc = GeoPlaces.Place(lat: 44.43, lon: 26.10, label: "București", precise: true)
        let sfo = GeoPlaces.Place(lat: 37.77, lon: -122.42, label: "San Francisco", precise: true)
        let fra = GeoPlaces.Place(lat: 50.11, lon: 8.68, label: "Frankfurt", precise: true)
        // 16 ms total: San Francisco cannot be true; Frankfurt at +35 ms is plausible
        let out = GeoPlaces.plausible([(5, buc, 10, false), (6, sfo, 16, true), (7, fra, 45, false)])
        XCTAssertEqual(out.map(\.moved), [false, true, false])
        XCTAssertEqual(out[1].place, buc)
        XCTAssertEqual(out[2].place, fra)
        // a hop without a time is never moved
        XCTAssertFalse(GeoPlaces.plausible([(1, buc, 10, false), (2, sfo, nil, false)])[1].moved)
    }

    func testHopRoles() {
        let hops = [
            TraceHop(index: 1, address: "192.168.1.1", times: [1]),
            TraceHop(index: 2, address: "100.64.0.1", times: [5]),
            TraceHop(index: 3, address: nil, times: [nil]),
            TraceHop(index: 4, address: "80.1.1.1", times: [8]),
            TraceHop(index: 5, address: "4.4.4.4", times: [40]),
            TraceHop(index: 6, address: "93.184.216.34", times: [41]),
        ]
        let roles = HopRole.classifyAll(hops, gateway: "192.168.1.1", destination: "93.184.216.34")
        XCTAssertEqual(roles, [.yourRouter, .provider, .noAnswer, .providerExit, .backbone, .destination])
        let jump = HopRole.biggestJump(hops)
        XCTAssertEqual(jump?.from, 4)
        XCTAssertEqual(jump?.to, 5)
        XCTAssertEqual(jump?.delta, 32)
        XCTAssertEqual(HopRole.conclusion(hops, roles: roles, reached: true).0, .ok)
        XCTAssertEqual(HopRole.conclusion(hops, roles: roles, reached: false).0, .info)
        XCTAssertEqual(HopRole.classify(index: 1, address: "10.0.0.1", gateway: nil), .yourRouter)
        XCTAssertEqual(HopRole.classify(index: 3, address: "8.8.8.8", gateway: nil), .backbone)
    }

    // MARK: LAN / DNS

    func testARPParser() {
        let text = """
        ? (10.7.168.15) at 6a:f0:3b:3e:18:6b on en0 ifscope [ethernet]
        ? (10.7.168.1) at 0:11:22:33:44:55 on en0 ifscope [ethernet]
        ? (10.7.168.20) at (incomplete) on en0 ifscope [ethernet]
        ? (10.7.175.255) at ff:ff:ff:ff:ff:ff on en0 ifscope [ethernet]
        ? (224.0.0.251) at 1:0:5e:0:0:fb on en0 ifscope permanent [ethernet]
        """
        let e = ARPParser.parse(text)
        XCTAssertEqual(e.count, 2)
        XCTAssertEqual(e[0].ip, "10.7.168.15")
        XCTAssertEqual(e[0].interface, "en0")
        XCTAssertEqual(e[1].mac, "00:11:22:33:44:55")
    }

    func testDigParser() {
        let text = """
        ; <<>> DiG 9.10.6 <<>> example.com
        example.com.\t\t300\tIN\tA\t93.184.216.34
        example.com.\t\t300\tIN\tMX\t10 mail.example.com.
        example.com.\t\t300\tIN\tTXT\t"v=spf1 -all"
        """
        let r = DigParser.parse(text)
        XCTAssertEqual(r.count, 3)
        XCTAssertEqual(r[0].name, "example.com")
        XCTAssertEqual(r[0].value, "93.184.216.34")
        XCTAssertEqual(r[1].priority, 10)
        XCTAssertEqual(r[1].value, "mail.example.com")
        XCTAssertEqual(r[2].value, "v=spf1 -all")
        XCTAssertTrue(MailProtection.hasSPF(r.filter { $0.type == DNSType.txt.rawValue }.map(\.value)))
        XCTAssertFalse(MailProtection.hasDMARC(["v=spf1 -all"]))
        XCTAssertEqual(DigParser.quotedStrings("\"v=spf1 include:a \" \"-all\""), "v=spf1 include:a -all")
    }

    func testMiniDNSRoundTrip() {
        let q = MiniDNS.query(id: 0x1234, name: "example.com", type: .a, edns: false)
        XCTAssertEqual(q[0], 0x12)
        XCTAssertEqual(q[1], 0x34)
        XCTAssertEqual(MiniDNS.reverseName("1.2.3.4"), "4.3.2.1.in-addr.arpa")
        // Answer: the query with QR set, one A record pointing to the question name.
        var resp = Data(q)
        resp[2] = 0x81; resp[3] = 0x80
        resp[7] = 1   // ANCOUNT = 1
        resp.append(contentsOf: [0xC0, 0x0C, 0, 1, 0, 1, 0, 0, 0, 60, 0, 4, 93, 184, 216, 34])
        let parsed = MiniDNS.parse(resp)
        XCTAssertNotNil(parsed)
        XCTAssertEqual(parsed?.answers.first?.value, "93.184.216.34")
    }

    // MARK: firewall / networksetup

    func testSocketFilterStatus() {
        let text = """
        Firewall is enabled. (State = 1)
        Firewall has block all state set to disabled.
        Automatically allow built-in signed software ENABLED.
        Automatically allow downloaded signed software DISABLED.
        Firewall stealth mode is on
        """
        let s = SocketFilter.parseStatus(text)
        XCTAssertEqual(s.enabled, true)
        XCTAssertEqual(s.blockAll, false)
        XCTAssertEqual(s.allowBuiltIn, true)
        XCTAssertEqual(s.allowDownloaded, false)
        XCTAssertEqual(s.stealth, true)
        XCTAssertFalse(s.managed)
        XCTAssertEqual(SocketFilter.parseStatus("Firewall is disabled. (State = 0)").enabled, false)
        XCTAssertEqual(SocketFilter.parseStatus("Firewall stealth mode is off").stealth, false)
    }

    func testSocketFilterOptionCommands() {
        XCTAssertTrue(SocketFilter.command(.global, on: true).hasSuffix("'--setglobalstate' 'on'"))
        XCTAssertTrue(SocketFilter.command(.stealth, on: false).hasSuffix("'--setstealthmode' 'off'"))
        XCTAssertTrue(SocketFilter.command(.blockAll, on: true).hasSuffix("'--setblockall' 'on'"))
        let s = FirewallStatus(enabled: true, blockAll: false, allowBuiltIn: nil, allowDownloaded: nil, stealth: true)
        XCTAssertEqual(SocketFilter.Option.global.current(s), true)
        XCTAssertEqual(SocketFilter.Option.blockAll.current(s), false)
        XCTAssertEqual(SocketFilter.Option.stealth.current(s), true)
        XCTAssertEqual(SocketFilter.commands(path: "/Applications/A.app", to: "absent").count, 1)
    }

    func testSocketFilterApps() {
        let text = """
        ALF: total number of apps = 2

        1 :  /Applications/Zoom.app
                 ( Allow incoming connections )

        2 :  /usr/local/bin/server
                 ( Block incoming connections )
        """
        let a = SocketFilter.parseApps(text)
        XCTAssertEqual(a.count, 2)
        XCTAssertEqual(a[0].path, "/Applications/Zoom.app")
        XCTAssertTrue(a[0].allowed)
        XCTAssertEqual(a[0].bundlePath, "/Applications/Zoom.app")
        XCTAssertFalse(a[1].allowed)
        XCTAssertEqual(a[1].name, "server")
    }

    func testNetworksetupParsers() {
        let ports = """

        Hardware Port: Ethernet Adapter (en4)
        Device: en4
        Ethernet Address: a6:29:00:00:00:01

        Hardware Port: Wi-Fi
        Device: en0
        Ethernet Address: N/A

        VLAN Configurations
        ===================
        """
        let p = NetworksetupParser.hardwarePorts(ports)
        XCTAssertEqual(p.count, 2)
        XCTAssertEqual(p[0], .init(port: "Ethernet Adapter (en4)", device: "en4", mac: "a6:29:00:00:00:01"))
        XCTAssertNil(p[1].mac)
        XCTAssertEqual(NetworksetupParser.mtu("Active MTU: 1500 (Current Setting: 1500)"), 1500)
        XCTAssertNil(NetworksetupParser.mtu("en9 is not a hardware port"))
        let media = NetworksetupParser.ifconfigMedia("en4: flags=8863<UP>\n\tmedia: autoselect (1000baseT <full-duplex>)\n\tstatus: active\n")
        XCTAssertEqual(media.speedMbps, 1000)
        XCTAssertEqual(media.active, true)
        let ten = NetworksetupParser.ifconfigMedia("\tmedia: 10Gbase-T <full-duplex>\n\tstatus: inactive")
        XCTAssertEqual(ten.speedMbps, 10000)
        XCTAssertEqual(ten.active, false)
        XCTAssertEqual(NetworksetupParser.kind(port: nil, bsd: "lo0"), .loopback)
        XCTAssertEqual(NetworksetupParser.kind(port: nil, bsd: "utun3"), .vpn)
    }

    func testPreferredNetworks() {
        let text = "Preferred networks on en0:\n\tHome\n\tOffice 5G\n"
        XCTAssertEqual(PreferredNetworksParser.parse(text), ["Home", "Office 5G"])
        XCTAssertEqual(NetworksetupParser.preferredNetworks(text), ["Home", "Office 5G"])
    }

    func testPublicIPParsers() {
        let who = #"{"ip":"1.2.3.4","success":true,"city":"Bucharest","country":"Romania","connection":{"asn":1234,"isp":"ISP"},"timezone":{"id":"Europe/Bucharest"}}"#
        let a = PublicIPParser.ipwho(Data(who.utf8))
        XCTAssertEqual(a?.ip, "1.2.3.4")
        XCTAssertEqual(a?.asn, "AS1234")
        XCTAssertEqual(a?.isp, "ISP")
        XCTAssertEqual(a?.timezone, "Europe/Bucharest")
        XCTAssertEqual(a?.location, "Bucharest, Romania")
        XCTAssertNil(PublicIPParser.ipwho(Data(#"{"ip":"1.2.3.4","success":false}"#.utf8)))
        XCTAssertNil(PublicIPParser.ipwho(Data("not json".utf8)))
        let api = PublicIPParser.ipapi(Data(#"{"ip":"5.6.7.8","org":"Org","country_name":"Germany","asn":"AS1"}"#.utf8))
        XCTAssertEqual(api?.ip, "5.6.7.8")
        XCTAssertEqual(api?.fallback, true)
        XCTAssertNil(PublicIPParser.ipapi(Data(#"{"ip":"5.6.7.8","error":true}"#.utf8)))
    }

    func testScutilDNS() {
        let text = """
        DNS configuration

        resolver #1
          nameserver[0] : 192.168.1.1
          if_index : 14 (en0)

        DNS configuration (for scoped queries)

        resolver #1
          nameserver[0] : 10.0.0.53
          if_index : 20 (utun3)
        """
        let r = SystemNetwork.parseScutilDNS(text)
        XCTAssertEqual(r.count, 2)
        XCTAssertEqual(r[0].nameservers, ["192.168.1.1"])
        XCTAssertEqual(r[0].interface, "en0")
        XCTAssertFalse(r[0].scoped)
        XCTAssertTrue(r[1].scoped)
        XCTAssertEqual(r[1].interface, "utun3")
    }
}
