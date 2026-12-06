import XCTest
import CheckupCore
@testable import NetworkFeature

/// Channel analysis on synthetic scans.
final class WiFiTests: XCTestCase {
    override class func setUp() { TestSupport.useTemporaryDataFolder() }

    private func ap(_ ssid: String, _ bssid: String, band: WiFiBand = .ghz24, channel: Int, width: Int = 20, rssi: Int) -> SeenNetwork {
        var n = SeenNetwork()
        n.ssid = ssid; n.bssid = bssid; n.band = band; n.channel = channel; n.widthMHz = width; n.rssi = rssi
        n.frequencyMHz = ChannelAnalysis.frequency(band: band, channel: channel)
        n.setBlock()
        return n
    }

    func testFrequencies() {
        XCTAssertEqual(ChannelAnalysis.frequency(band: .ghz24, channel: 1), 2412)
        XCTAssertEqual(ChannelAnalysis.frequency(band: .ghz24, channel: 14), 2484)
        XCTAssertEqual(ChannelAnalysis.frequency(band: .ghz5, channel: 36), 5180)
        XCTAssertEqual(ChannelAnalysis.channelOf(mhz: 2437)?.1, 6)
        XCTAssertEqual(ChannelAnalysis.channelOf(mhz: 5180)?.0, .ghz5)
        XCTAssertEqual(ChannelAnalysis.channelOf(mhz: 5975)?.1, 5)
        XCTAssertNil(ChannelAnalysis.channelOf(mhz: 900))
        XCTAssertTrue(ChannelAnalysis.isDFS(.ghz5, 100))
        XCTAssertFalse(ChannelAnalysis.isDFS(.ghz5, 36))
    }

    func testOverlapOn24GHz() {
        let a = ap("A", "aa:00:00:00:00:01", channel: 1, rssi: -50)
        let b = ap("B", "bb:00:00:00:00:01", channel: 3, rssi: -60)
        let c = ap("C", "cc:00:00:00:00:01", channel: 6, rssi: -60)
        XCTAssertEqual(ChannelAnalysis.overlapMHz(a, b), 10)
        XCTAssertEqual(ChannelAnalysis.overlapMHz(a, c), 0)
        let i = ChannelAnalysis.interference([a, b, c], me: a)
        XCTAssertTrue(i.co.isEmpty)
        XCTAssertEqual(i.adjacent.map(\.ssid), ["B"])
    }

    func testOwnNetworkIsIgnored() {
        let me = ap("Home", "aa:bb:cc:dd:ee:01", channel: 6, rssi: -40)
        let mesh = ap("Home", "aa:bb:cc:dd:ee:02", channel: 6, rssi: -45)
        let other = ap("Neighbour", "11:22:33:44:55:66", channel: 6, rssi: -70)
        XCTAssertTrue(ChannelAnalysis.isOwn(mesh, me))
        XCTAssertFalse(ChannelAnalysis.isOwn(other, me))
        let i = ChannelAnalysis.interference([me, mesh, other], me: me)
        XCTAssertEqual(i.co.map(\.ssid), ["Neighbour"])
        XCTAssertEqual(ChannelAnalysis.crowding([me, mesh], band: .ghz24, channel: 6, connected: me), 0)
    }

    func testRecommendAvoidsBusyChannel() {
        var me = ap("Home", "aa:bb:cc:dd:ee:01", channel: 1, rssi: -40); me.connected = true
        let busy = (0..<4).map { ap("N\($0)", "1\($0):00:00:00:00:00", channel: 1, rssi: -55) }
        let some = ap("X", "22:00:00:00:00:00", channel: 6, rssi: -80)
        let nets = [me] + busy + [some]
        let adv = ChannelAnalysis.recommend(nets, current: me)
        XCTAssertEqual(adv.first?.band, .ghz24)
        XCTAssertEqual(adv.first?.channel, 11)
        XCTAssertEqual(adv.first?.widthMHz, 20)
        XCTAssertFalse(ChannelAnalysis.isOnGoodChannel(nets, current: me))
        let cong = ChannelAnalysis.congestion(nets, band: .ghz24)
        XCTAssertGreaterThan(cong[1] ?? 0, cong[11] ?? 0)
    }

    func testBestOn5GHzSkipsDFSByDefault() {
        let a = ap("A", "aa:00:00:00:00:01", band: .ghz5, channel: 36, width: 80, rssi: -50)
        let ranked = ChannelAnalysis.best([a], band: .ghz5, connected: nil)
        XCTAssertFalse(ranked.contains { ChannelAnalysis.isDFS(.ghz5, $0.ch) })
        XCTAssertNotEqual(ranked.first?.ch, 36)
    }

    func testSignal() {
        XCTAssertEqual(ChannelAnalysis.signalBars(rssi: -50), 4)
        XCTAssertEqual(ChannelAnalysis.signalBars(rssi: -70), 2)
        XCTAssertEqual(ChannelAnalysis.signalBars(rssi: -90), 0)
        XCTAssertEqual(ChannelAnalysis.qualityPercent(rssi: -50), 100)
        XCTAssertEqual(ChannelAnalysis.qualityPercent(rssi: -75), 50)
        XCTAssertEqual(ChannelAnalysis.quality(rssi: -50, noise: -95), .ok)
        XCTAssertEqual(ChannelAnalysis.quality(rssi: -78, noise: -95), .warning)
        XCTAssertEqual(ChannelAnalysis.quality(rssi: -85, noise: nil), .critical)
    }

    func testMaxRate() {
        XCTAssertGreaterThan(ChannelAnalysis.maxRate(standard: "Wi-Fi 6", width: 80, streams: 2),
                             ChannelAnalysis.maxRate(standard: "Wi-Fi 4", width: 20, streams: 1))
        XCTAssertEqual(ChannelAnalysis.maxRate(standard: "802.11b", width: 20, streams: 4), 11)
    }
}
