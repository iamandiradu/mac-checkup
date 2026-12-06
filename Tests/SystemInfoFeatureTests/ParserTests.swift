import XCTest
import CheckupCore
@testable import SystemInfoFeature

final class ParserTests: XCTestCase {
    override class func setUp() { TestSupport.useTemporaryDataFolder() }
    typealias P = SystemProfilerParser
    let d = Fixtures.data

    func testHardware() throws {
        let m = try XCTUnwrap(P.hardware(d(Fixtures.hardware)))
        XCTAssertEqual(m.machineName, "MacBook Pro")
        XCTAssertEqual(m.modelIdentifier, "Mac16,8")
        XCTAssertEqual(m.serial, "FAKESER123")
        XCTAssertEqual(m.chipType, "Apple M4 Pro")
        XCTAssertEqual(m.activationLock, false)
        let pc = try XCTUnwrap(P.processorCounts(d(Fixtures.hardware)))
        XCTAssertEqual(pc.total, 12); XCTAssertEqual(pc.performance, 8); XCTAssertEqual(pc.efficiency, 4)
    }

    func testMissingAndEmpty() {
        XCTAssertNil(P.hardware(d("{}")))
        XCTAssertNil(P.hardware(d("not json")))
        XCTAssertNil(P.hardware(d(#"{"SPHardwareDataType":[]}"#)))
        XCTAssertEqual(P.hardware(d(#"{"SPHardwareDataType":[{}]}"#))?.serial, nil)
        XCTAssertTrue(P.displays(d("{}")).isEmpty)
        XCTAssertTrue(P.storage(d(#"{"SPStorageDataType":[]}"#)).isEmpty)
        XCTAssertTrue(P.usb(d(Fixtures.usbEmpty)).isEmpty)
        XCTAssertTrue(P.thunderbolt(d("{}")).isEmpty)
        XCTAssertTrue(P.bluetooth(d(#"{"SPBluetoothDataType":[{}]}"#)).isEmpty)
        XCTAssertTrue(P.audio(d(#"{"SPAudioDataType":[{"_name":"coreaudio_device"}]}"#)).isEmpty)
        XCTAssertNil(P.memory(d(#"{"SPMemoryDataType":[{}]}"#)))
        XCTAssertNil(P.battery(d(#"{"SPPowerDataType":[]}"#)))
        XCTAssertNil(P.wifi(d(#"{"SPAirPortDataType":[{}]}"#)))
        XCTAssertNil(P.software(d("{}")))
        XCTAssertNil(P.secureBoot(d("{}")))
    }

    func testMemory() throws {
        let m = try XCTUnwrap(P.memory(d(Fixtures.memory)))
        XCTAssertEqual(m.type, "LPDDR5")
        XCTAssertEqual(m.manufacturer, "Micron")
        XCTAssertEqual(m.totalBytes, 24_000_000_000)
    }

    func testDisplaysAndGPU() {
        let list = P.displays(d(Fixtures.displays))
        XCTAssertEqual(list.count, 2)
        XCTAssertTrue(list[0].builtIn)
        XCTAssertTrue(list[0].main)
        XCTAssertEqual(list[0].resolution, "1800 x 1169")
        XCTAssertEqual(list[0].refreshHz, 120)
        XCTAssertEqual(list[0].type, "Built-in Liquid Retina XDR")
        XCTAssertNil(list[0].connection)
        XCTAssertFalse(list[1].builtIn)
        XCTAssertEqual(list[1].connection, "DisplayPort")
        let gpus = P.gpus(d(Fixtures.displays))
        XCTAssertEqual(gpus.first?.cores, 16)
        XCTAssertEqual(gpus.first?.metalFamily, "Metal 4")
    }

    func testStorage() {
        let v = P.storage(d(Fixtures.storage))
        XCTAssertEqual(v.count, 5)
        XCTAssertEqual(v[0].protocolName, "Apple Fabric")
        XCTAssertEqual(v[0].isInternal, true)
        XCTAssertTrue(v[1].isDiskImage)
        XCTAssertTrue(v[0].isHiddenSystemVolume)
        XCTAssertFalse(v[2].isHiddenSystemVolume)
        var inv = HardwareInventory()
        inv.storage = v
        // "/" and the external USB volume; disk images and system helper volumes are hidden.
        XCTAssertEqual(InfoCards.visibleVolumes(inv).map(\.name), ["Macintosh HD", "Backup"])
        XCTAssertEqual(InfoCards.volumeSeverity(v[2]), .ok)
        XCTAssertEqual(InfoCards.volumeSeverity(v[3]), .critical) // 99 % used
    }

    func testNVMe() throws {
        let n = try XCTUnwrap(P.nvme(d(Fixtures.nvme)).first)
        XCTAssertEqual(n.name, "APPLE SSD AP0512Z")
        XCTAssertEqual(n.sizeBytes, 500_277_792_768)
        XCTAssertEqual(n.trim, true)
        XCTAssertTrue(n.isInternal)
        XCTAssertFalse(n.smartFailing)
        XCTAssertEqual(P.bytes(fromSize: "500,28 GB"), 500_280_000_000)
        XCTAssertEqual(P.bytes(fromSize: "1.5 TB"), 1_500_000_000_000)
        XCTAssertNil(P.bytes(fromSize: "lots"))
    }

    func testUSB() {
        let legacy = P.usb(d(Fixtures.usbLegacy))
        XCTAssertEqual(legacy.map(\.name), ["USB Receiver", "Hub Child"])
        XCTAssertEqual(legacy[0].vendor, "Logitech")
        XCTAssertEqual(legacy[0].speed, "Full Speed")
        XCTAssertEqual(legacy[1].depth, 1)
        let host = P.usb(d(Fixtures.usbHost))
        XCTAssertEqual(host.count, 1)
        XCTAssertEqual(host[0].vendor, "SanDisk")
        XCTAssertEqual(host[0].speed, "10 Gb/s")
        XCTAssertEqual(host[0].serial, "SANDISK0001")
    }

    func testThunderbolt() {
        let devs = P.thunderbolt(d(Fixtures.thunderbolt))
        XCTAssertEqual(devs.count, 1)
        XCTAssertEqual(devs[0].name, "TS4 Dock")
        XCTAssertEqual(devs[0].vendor, "CalDigit")
        XCTAssertEqual(devs[0].bus, "Thunderbolt")
        let ports = P.thunderboltPorts(d(Fixtures.thunderbolt))
        XCTAssertEqual(ports.map(\.id), ["1", "2"])
        XCTAssertEqual(ports.map(\.connected), [false, true])
        XCTAssertEqual(ports[0].speed, "Up to 120 Gb/s")
    }

    func testBluetooth() throws {
        let devs = P.bluetooth(d(Fixtures.bluetooth))
        XCTAssertEqual(devs.count, 3)
        XCTAssertEqual(devs[0].name, "Magic Keyboard")
        XCTAssertTrue(devs[0].connected)
        XCTAssertEqual(devs[0].battery, 81)
        XCTAssertEqual(devs.filter(\.connected).count, 1)
        let c = try XCTUnwrap(P.bluetoothController(d(Fixtures.bluetooth)))
        XCTAssertEqual(c.chipset, "BCM_4388C2")
        XCTAssertEqual(c.poweredOn, true)
        XCTAssertEqual(c.devices.count, 3)
    }

    func testAudioAndCamera() {
        let a = P.audio(d(Fixtures.audio))
        XCTAssertEqual(a.count, 2)
        XCTAssertTrue(a[0].defaultInput)
        XCTAssertEqual(a[1].outputs, 2)
        XCTAssertEqual(a[1].transport, "Built-in")
        XCTAssertEqual(a[1].sampleRate, 48000)
        XCTAssertEqual(P.cameras(d(Fixtures.camera)).first?.name, "MacBook Pro Camera")
    }

    func testPower() throws {
        let b = try XCTUnwrap(P.battery(d(Fixtures.power)))
        XCTAssertEqual(b.cycleCount, 300)
        XCTAssertEqual(b.healthPercent, 76)
        XCTAssertEqual(b.percent, 98)
        XCTAssertTrue(b.needsService)
        let p = try XCTUnwrap(P.power(d(Fixtures.power)))
        XCTAssertEqual(p.adapterWatts, 96)
        XCTAssertEqual(p.lowPowerMode, true)   // AC profile is the current source
        XCTAssertEqual(p.highPowerMode, false)
    }

    func testWiFiAndNetwork() throws {
        let w = try XCTUnwrap(P.wifi(d(Fixtures.airport)))
        XCTAssertTrue(w.connected)
        XCTAssertEqual(w.phyMode, "802.11ax")
        XCTAssertEqual(w.generation, "Wi-Fi 6E")
        XCTAssertNil(w.ssid) // "<redacted>" is not a name
        XCTAssertEqual(w.rssi, -54); XCTAssertEqual(w.noise, -95)
        XCTAssertEqual(w.security, "WPA3 Personal")
        let n = P.networkServices(d(Fixtures.network))
        XCTAssertEqual(n.map(\.bsdName), ["bridge0", "en0"])
        XCTAssertEqual(n[1].ipv4, ["192.168.1.20"])
    }

    func testWiFiGeneration() {
        XCTAssertEqual(WiFiInfo.generation(phyMode: "802.11be", channel: nil), "Wi-Fi 7")
        XCTAssertEqual(WiFiInfo.generation(phyMode: "802.11ax", channel: "140 (5GHz, 20MHz)"), "Wi-Fi 6")
        XCTAssertEqual(WiFiInfo.generation(phyMode: "802.11ac", channel: nil), "Wi-Fi 5")
        XCTAssertEqual(WiFiInfo.generation(phyMode: "802.11n", channel: nil), "Wi-Fi 4")
        XCTAssertNil(WiFiInfo.generation(phyMode: nil, channel: nil))
    }

    func testSoftwareAndSecureBoot() throws {
        let s = try XCTUnwrap(P.software(d(Fixtures.software)))
        XCTAssertEqual(s.os.productVersion, "27.2.1")
        XCTAssertEqual(s.os.build, "26B131")
        XCTAssertEqual(s.os.major, 27)
        XCTAssertEqual(s.os.bootMode, "normal")
        XCTAssertEqual(s.sip, true)
        XCTAssertEqual(s.localHostName, "Janes-MacBook-Pro")
        XCTAssertEqual(P.secureBoot(d(Fixtures.ibridge)), "Reduced Security")
    }

    func testApplyMergesEveryType() {
        var inv = HardwareInventory()
        let pairs: [(String, String)] = [("SPHardwareDataType", Fixtures.hardware), ("SPMemoryDataType", Fixtures.memory), ("SPDisplaysDataType", Fixtures.displays),
                                         ("SPStorageDataType", Fixtures.storage), ("SPNVMeDataType", Fixtures.nvme), ("SPUSBHostDataType", Fixtures.usbHost),
                                         ("SPUSBDataType", Fixtures.usbLegacy), ("SPThunderboltDataType", Fixtures.thunderbolt), ("SPBluetoothDataType", Fixtures.bluetooth),
                                         ("SPAudioDataType", Fixtures.audio), ("SPCameraDataType", Fixtures.camera), ("SPPowerDataType", Fixtures.power),
                                         ("SPAirPortDataType", Fixtures.airport), ("SPNetworkDataType", Fixtures.network), ("SPSoftwareDataType", Fixtures.software),
                                         ("SPiBridgeDataType", Fixtures.ibridge)]
        for (t, j) in pairs { InventoryCollector.apply(t, json: d(j), to: &inv) }
        XCTAssertEqual(inv.machine.marketingName, "MacBook Pro (14-inch, 2024)")
        XCTAssertEqual(inv.chip.performanceCores, 8)
        XCTAssertEqual(inv.chip.gpuCores, 16)
        XCTAssertEqual(inv.memory.type, "LPDDR5")
        XCTAssertEqual(inv.drives.count, 1)
        XCTAssertEqual(inv.usb.map(\.name), ["Extreme SSD"], "the USB host tree wins over the legacy tree")
        XCTAssertEqual(inv.thunderbolt.count, 1)
        XCTAssertEqual(inv.battery?.condition, "Service Recommended")
        XCTAssertEqual(inv.power?.adapterWatts, 96)
        XCTAssertEqual(inv.wifi?.generation, "Wi-Fi 6E")
        XCTAssertEqual(inv.protection.secureBoot, "Reduced Security")
        XCTAssertEqual(inv.os.bootVolume, "Macintosh HD")
        XCTAssertEqual(inv.network.first(where: { $0.bsdName == "en0" })?.name, "Wi-Fi")
        // Every serial-like value is known to the redactor.
        for s in ["FAKESER123", "fakeserial0001", "BATTFAKE00001", "PODSFAKE0001", "SANDISK0001"] { XCTAssertTrue(inv.serials.contains(s), s) }
    }
}
