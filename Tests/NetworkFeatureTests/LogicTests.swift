import XCTest
import CheckupCore
@testable import NetworkFeature

/// Pure decision logic: stats, rules, verdicts, plans and redaction.
final class LogicTests: XCTestCase {
    override class func setUp() { TestSupport.useTemporaryDataFolder() }

    private let t0 = Date(timeIntervalSince1970: 1_000_000)
    private func samples(_ ms: [Double?]) -> [PingSample] {
        ms.enumerated().map { PingSample(time: t0.addingTimeInterval(Double($0.offset)), ms: $0.element) }
    }

    // MARK: ping

    func testPingStats() {
        let s = PingMonitor.stats(samples([10, 20, nil, 30]))
        XCTAssertEqual(s.sent, 4)
        XCTAssertEqual(s.lost, 1)
        XCTAssertEqual(s.lossPercent, 25)
        XCTAssertEqual(s.avg, 20)
        XCTAssertEqual(s.min, 10)
        XCTAssertEqual(s.max, 30)
        XCTAssertEqual(s.jitter, 10)
        XCTAssertEqual(s.last, 30)
        XCTAssertEqual(s.uptimePercent, 75)
        XCTAssertEqual(PingMonitor.stats([]).uptimePercent, 100)
    }

    func testSustainedUptimeIgnoresSingleLosses() {
        let s = PingMonitor.stats(samples([10, nil, 10, nil, nil, nil, 10, 10]), sustainedOnly: true)
        XCTAssertEqual(s.lost, 4)
        XCTAssertEqual(s.uptimePercent, 62.5)   // only the run of 3 counts as down
    }

    func testOutages() {
        let o = PingMonitor.outages(samples([10, nil, nil, nil, 10, nil, nil, nil, nil]), minLost: 3)
        XCTAssertEqual(o.count, 2)
        XCTAssertEqual(o[0].lost, 3)
        XCTAssertEqual(o[0].start, t0.addingTimeInterval(1))
        XCTAssertEqual(o[0].end, t0.addingTimeInterval(4))
        XCTAssertEqual(o[1].lost, 4)
        XCTAssertNil(o[1].end)                  // still in progress
        XCTAssertTrue(PingMonitor.outages(samples([nil, nil, 10]), minLost: 3).isEmpty)
    }

    func testPingBands() {
        XCTAssertEqual(PingMonitor.band(10), 0)
        XCTAssertEqual(PingMonitor.band(300), 4)
        XCTAssertEqual(PingMonitor.severity(ms: 50), .warning)
        XCTAssertEqual(PingMonitor.severity(uptime: 99.9), .ok)
        XCTAssertEqual(PingMonitor.severity(uptime: 90), .critical)
    }

    // MARK: speed

    func testSpeedMath() {
        XCTAssertEqual(SpeedMath.mbps(bytes: 12_500_000, seconds: 1), 100)
        XCTAssertEqual(SpeedMath.mbps(bytes: 1, seconds: 0), 0)
        XCTAssertEqual(SpeedMath.jitter([10, 20, 10]), 10)
        XCTAssertEqual(SpeedMath.jitter([5]), 0)
        XCTAssertEqual(SpeedMath.sustainedPeak([1, 100, 2, 3, 3, 3]), (100 + 2 + 3) / 3, accuracy: 0.001)
        XCTAssertEqual(SpeedMath.ticks(for: 500).last, 1000)
        XCTAssertEqual(SpeedMath.ticks(for: 2500).last, 4000)
        XCTAssertEqual(SpeedMath.ticks(for: .infinity).last, 1000)
        XCTAssertEqual(SpeedMath.ticks(for: .nan).last, 1000)
        let t = SpeedMath.ticks(for: 100)
        XCTAssertEqual(SpeedMath.gaugeFraction(0, ticks: t), 0)
        XCTAssertEqual(SpeedMath.gaugeFraction(1000, ticks: t), 1, accuracy: 0.0001)
        XCTAssertEqual(SpeedMath.gaugeFraction(75, ticks: t), 1.5 / 6, accuracy: 0.0001)
        XCTAssertEqual(SpeedMath.smooth([2, 4, 6], window: 2), [2, 3, 5])
        let nq = SpeedMath.parseNetworkQuality(#"{"dl_throughput":250000000,"ul_throughput":50000000,"responsiveness":1200}"#)
        XCTAssertEqual(nq?.down, 250)
        XCTAssertEqual(nq?.up, 50)
        XCTAssertEqual(nq?.rpm, 1200)
    }

    // MARK: gateway / DNS collapse

    func testCollapseSingleInterface() {
        let s = [ServiceState(serviceID: "A", interface: "en0", addresses: ["192.168.1.5"], masks: ["255.255.255.0"], router: "192.168.1.1", dns: ["192.168.1.1"], configMethod: "DHCP")]
        let c = SystemNetwork.collapse(services: s, primaryInterface: "en0", globalRouter: nil, globalDNS: ["1.1.1.1", "192.168.1.1"])
        XCTAssertEqual(c.gateway, "192.168.1.1")
        XCTAssertFalse(c.ambiguous)
        XCTAssertEqual(c.dns, ["1.1.1.1", "192.168.1.1"])
    }

    func testCollapseVPNIsAmbiguous() {
        let s = [ServiceState(serviceID: "A", interface: "en0", addresses: [], masks: [], router: "192.168.1.1", dns: [], configMethod: nil),
                 ServiceState(serviceID: "B", interface: "utun3", addresses: [], masks: [], router: "10.8.0.1", dns: ["10.8.0.53"], configMethod: nil)]
        let c = SystemNetwork.collapse(services: s, primaryInterface: "utun3", globalRouter: "10.8.0.1", globalDNS: [])
        XCTAssertEqual(c.gateway, "10.8.0.1")
        XCTAssertTrue(c.ambiguous)
        XCTAssertEqual(c.dns, ["10.8.0.53"])
        XCTAssertTrue(SystemNetwork.isVPNInterface("utun3"))
        XCTAssertFalse(SystemNetwork.isVPNInterface("en0"))
    }

    // MARK: alerts

    func testAlertRulesNewAppAfterLearning() {
        var r = AlertRules()
        r.learnUntil = t0.addingTimeInterval(60)
        let app = AlertAppInput(identity: "/Applications/A.app", name: "A", publicRemotes: ["8.8.8.8"], bytesLastMinute: 0)
        XCTAssertTrue(r.evaluate([app], now: t0, newApp: true, mbPerMin: 0, blocklist: []).isEmpty)   // learning
        XCTAssertTrue(r.knownDirty)
        let b = AlertAppInput(identity: "/Applications/B.app", name: "B", publicRemotes: ["1.1.1.1"], bytesLastMinute: 0)
        let ev = r.evaluate([app, b], now: t0.addingTimeInterval(120), newApp: true, mbPerMin: 0, blocklist: [])
        XCTAssertEqual(ev, [AlertEvent(kind: .newApp, appName: "B", identity: "/Applications/B.app")])
        let local = AlertAppInput(identity: "/usr/bin/c", name: "c", publicRemotes: [], bytesLastMinute: 0)
        XCTAssertTrue(r.evaluate([local], now: t0.addingTimeInterval(130), newApp: true, mbPerMin: 0, blocklist: []).isEmpty)
    }

    func testAlertRulesVolumeCooldown() {
        var r = AlertRules()
        let big = AlertAppInput(identity: "x", name: "X", publicRemotes: [], bytesLastMinute: 200 * 1_048_576)
        XCTAssertEqual(r.evaluate([big], now: t0, newApp: false, mbPerMin: 100, blocklist: []).count, 1)
        XCTAssertTrue(r.evaluate([big], now: t0.addingTimeInterval(300), newApp: false, mbPerMin: 100, blocklist: []).isEmpty)
        XCTAssertEqual(r.evaluate([big], now: t0.addingTimeInterval(601), newApp: false, mbPerMin: 100, blocklist: []).count, 1)
        let small = AlertAppInput(identity: "y", name: "Y", publicRemotes: [], bytesLastMinute: 50 * 1_048_576)
        XCTAssertTrue(r.evaluate([small], now: t0, newApp: false, mbPerMin: 100, blocklist: []).isEmpty)
    }

    func testBlocklist() {
        let text = "# Feodo Tracker\n#\n1.2.3.4\n5.6.7.8,443\n\nnot-an-ip\n9.9.9.9 8080\n"
        let set = Blocklist.parse(text)
        XCTAssertEqual(set, ["1.2.3.4", "5.6.7.8", "9.9.9.9"])
        XCTAssertEqual(Blocklist.matches(["5.6.7.8", "8.8.8.8", "1.2.3.4", "5.6.7.8"], in: set), ["1.2.3.4", "5.6.7.8"])
        var r = AlertRules()
        let app = AlertAppInput(identity: "z", name: "Z", publicRemotes: ["1.2.3.4"], bytesLastMinute: 0)
        XCTAssertEqual(r.evaluate([app], now: t0, newApp: false, mbPerMin: 0, blocklist: set).first?.kind, .blocklist(ip: "1.2.3.4"))
        XCTAssertTrue(r.evaluate([app], now: t0.addingTimeInterval(60), newApp: false, mbPerMin: 0, blocklist: set).isEmpty)
    }

    // MARK: quick fixes

    func testMTUSearch() {
        var calls = 0
        let mtu = MTUSearch.search { payload in calls += 1; return payload <= 1372 }
        XCTAssertEqual(mtu, 1400)
        XCTAssertLessThan(calls, 15)
        XCTAssertEqual(MTUSearch.search { _ in true }, 1500)
        XCTAssertNil(MTUSearch.search { _ in false })
        XCTAssertEqual(MTUSearch.quality(1500).0, .ok)
        XCTAssertEqual(MTUSearch.quality(1420).0, .info)
        XCTAssertEqual(MTUSearch.quality(1280).0, .warning)
    }

    func testQuickFixPlan() {
        XCTAssertTrue(QuickFixPlan.flushCommands.joined(separator: ";").contains("mDNSResponder"))
        XCTAssertTrue(QuickFixPlan.renewCommand(interface: "en0").contains("en0"))
        XCTAssertTrue(QuickFixPlan.renewCommand(interface: "en0").contains("DHCP"))
        let packet = "op = BOOTREPLY\nyiaddr = 192.168.1.5\nlease_time (uint32): 0x15180\nserver_identifier (ip): 192.168.1.1\n"
        XCTAssertTrue(QuickFixPlan.usesDHCP(getpacketOutput: packet))
        XCTAssertFalse(QuickFixPlan.usesDHCP(getpacketOutput: ""))
        XCTAssertEqual(QuickFixPlan.leaseSeconds(getpacketOutput: packet), 86400)
        XCTAssertEqual(QuickFixPlan.leaseSeconds(getpacketOutput: "lease_time (uint32): 3600"), 3600)
        let date = DateComponents(calendar: Calendar.current, year: 2026, month: 12, day: 6, hour: 14, minute: 30, second: 5).date!
        let folder = QuickFixPlan.backupFolder(date: date)
        XCTAssertEqual(folder, "/Library/Preferences/SystemConfiguration/MacCheckup-Backup-20261206-143005")
        let reset = QuickFixPlan.resetScript(backup: folder)
        let restore = QuickFixPlan.restoreScript(backup: folder)
        for f in QuickFixPlan.resetFiles {
            XCTAssertTrue(reset.contains(f))
            XCTAssertTrue(restore.contains(f))
        }
        XCTAssertTrue(reset.contains("/bin/mv"))
        XCTAssertFalse(reset.contains("rm "))   // the reset only moves files, never deletes
        XCTAssertTrue(restore.contains("/bin/cp"))
    }

    // MARK: diagnosis / path

    private func step(_ id: String, _ state: StepState, detail: String? = nil) -> DiagnosisStep {
        DiagnosisStep(id: id, title: id, state: state, explanation: nil, fix: nil, detail: detail)
    }

    func testDiagnosisConclusion() {
        let allOK = Diagnosis.order.map { step($0, .ok) }
        XCTAssertNil(Diagnosis.conclusion(allOK))
        var s = allOK; s[4] = step("internet", .failed); s[5] = step("dns", .failed)
        XCTAssertEqual(Diagnosis.conclusion(s)?.id, "net.diag.internet")   // the first failing step decides
        var w = allOK; w[3] = step("router", .warning, detail: "80 ms")
        XCTAssertEqual(Diagnosis.conclusion(w)?.id, "net.diag.slow")
        var g = allOK; g[2] = step("gateway", .warning)
        XCTAssertEqual(Diagnosis.conclusion(g)?.id, "net.diag.ambiguous")
        let later = allOK + [step("dns", .failed)]
        XCTAssertEqual(Diagnosis.conclusion(later)?.id, "net.diag.dns")    // the latest update per step wins
        XCTAssertEqual(Diagnosis.conclusion(allOK.map { $0.id == "web" ? step("web", .failed) : $0 })?.severity, .warning)
    }

    func testPathVerdict() {
        var i = PathLogic.Input(connected: false)
        XCTAssertEqual(PathLogic.verdict(i).severity, .critical)
        i = PathLogic.Input(connected: true, gateway: "192.168.1.1", routerMs: 2, dnsMs: 20, internetMs: 15)
        XCTAssertEqual(PathLogic.states(i).router, .ok)
        XCTAssertEqual(PathLogic.verdict(i).severity, .ok)
        var noDNS = i; noDNS.dnsMs = nil
        XCTAssertEqual(PathLogic.verdict(noDNS).severity, .critical)
        var blocked = i; blocked.internetMs = nil
        XCTAssertEqual(PathLogic.verdict(blocked).severity, .warning)
        var noRouter = i; noRouter.routerMs = nil
        XCTAssertEqual(PathLogic.verdict(noRouter).severity, .critical)
        var slowRouter = i; slowRouter.routerMs = 80
        XCTAssertEqual(PathLogic.states(slowRouter).router, .warning)
    }

    // MARK: health checks / exports / redaction

    func testInternetVerdict() {
        XCTAssertEqual(NetworkHealth.internetVerdict(gateway: nil, internetMs: nil).0, .critical)
        XCTAssertEqual(NetworkHealth.internetVerdict(gateway: "192.168.1.1", internetMs: nil).0, .critical)
        XCTAssertEqual(NetworkHealth.internetVerdict(gateway: "192.168.1.1", internetMs: 300).0, .warning)
        XCTAssertEqual(NetworkHealth.internetVerdict(gateway: "192.168.1.1", internetMs: 20).0, .ok)
    }

    func testSharingExposure() {
        let sockets = [
            ListeningSocket(command: "launchd", pid: 1, user: nil, proto: "TCP", ipv6: false, address: "*", port: 22),
            ListeningSocket(command: "launchd", pid: 1, user: nil, proto: "TCP", ipv6: true, address: "*", port: 22),
            ListeningSocket(command: "cupsd", pid: 2, user: nil, proto: "TCP", ipv6: false, address: "127.0.0.1", port: 631),
            ListeningSocket(command: "mDNSResponder", pid: 3, user: nil, proto: "UDP", ipv6: false, address: "*", port: 5353),
        ]
        let e = NetworkHealth.exposed(sockets)
        XCTAssertEqual(e.map(\.port), [22])
        XCTAssertEqual(e.first?.info?.sharingService, "remoteLogin")
        XCTAssertNotEqual(NetworkHealth.sharingVerdict(e).0, .ok)
        XCTAssertEqual(NetworkHealth.sharingVerdict([]).0, .ok)
    }

    func testPortKnowledge() {
        XCTAssertEqual(PortKnowledge.describe(port: 23)?.risk, .critical)
        XCTAssertEqual(PortKnowledge.describe(port: 53)?.risk, .ok)
        XCTAssertEqual(PortKnowledge.describe(port: 60000)?.risk, .ok)
        XCTAssertNil(PortKnowledge.describe(port: 12345))
        XCTAssertEqual(PortKnowledge.parsePortList("80, 443 8000-8002;80 0 70000"), [80, 443, 8000, 8001, 8002])
        XCTAssertEqual(PortServices.name(remotePort: 443, localPort: 50000, udp: false), "Web (HTTPS)")
        XCTAssertEqual(PortServices.name(remotePort: 443, localPort: 50000, udp: true), "Web (QUIC / HTTP/3)")
        XCTAssertEqual(PortServices.name(remotePort: 60000, localPort: 22, udp: false), "SSH (incoming)")
    }

    func testCSVText() {
        let csv = NetUtil.csvText(header: ["App", "Note"], rows: [["Chrome", "a,b"], ["X", "say \"hi\""]])
        let lines = csv.split(separator: "\n").map(String.init)
        XCTAssertEqual(lines.count, 3)
        XCTAssertTrue(lines[1].contains("\"a,b\""))
        XCTAssertTrue(lines[2].contains("\"say \"\"hi\"\"\""))
        XCTAssertTrue(csv.hasSuffix("\n"))
        let name = NetUtil.fileName("Network-Apps", date: DateComponents(calendar: Calendar.current, year: 2026, month: 12, day: 6, hour: 14, minute: 30).date!)
        XCTAssertEqual(name, "Network-Apps_2026-12-06_1430.csv")
    }

    func testRedaction() {
        let i = InterfaceInfo(id: "en0", displayName: "Wi-Fi", kind: .wifi, isUp: true, isPrimary: true, ipv4: ["192.168.1.5"], ipv6: [],
                              mac: "aa:bb:cc:dd:ee:ff", router: "192.168.1.1", dns: [], linkSpeedMbps: nil, mtu: 1500)
        XCTAssertEqual(NetworkDiagnostics.redactInterfaces([i], redact: true).first?.mac, "redacted")
        XCTAssertEqual(NetworkDiagnostics.redactInterfaces([i], redact: false).first?.mac, "aa:bb:cc:dd:ee:ff")
        var n = SeenNetwork(); n.ssid = "Home"; n.bssid = "aa:bb:cc:dd:ee:ff"; n.vendor = "Apple"
        var hidden = SeenNetwork(); hidden.bssid = "11:22:33:44:55:66"
        let r = NetworkDiagnostics.redactNetworks([n, hidden], redact: true)
        XCTAssertEqual(r[0].ssid, "network-1")
        XCTAssertEqual(r[0].bssid, "")
        XCTAssertEqual(r[0].vendor, "Apple")
        XCTAssertEqual(r[1].ssid, "")
        XCTAssertEqual(NetworkDiagnostics.redactNetworks([n], redact: false), [n])
    }

    func testToolDeepLinks() {
        XCTAssertEqual(NetworkTool.parse("ping:8.8.8.8")?.0, .ping)
        XCTAssertEqual(NetworkTool.parse("ping:8.8.8.8")?.1, "8.8.8.8")
        XCTAssertEqual(NetworkTool.parse("lanspeed")?.0, .lanSpeed)
        XCTAssertEqual(NetworkTool.parse("LAN")?.0, .lan)
        XCTAssertNil(NetworkTool.parse("nonsense"))
        XCTAssertNil(NetworkTool.parse("")?.0)
        XCTAssertEqual(NetworkTool.tabs.count, 11)
    }
}
