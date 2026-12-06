import Foundation
import CheckupCore

/// One label/value pair on a component card. `sensitive` values (serial numbers) are masked on screen.
public struct InfoFact: Identifiable, Equatable {
    public var label: String
    public var value: String
    public var sensitive = false
    public var severity: Severity?
    public var id: String { label + "|" + value }
    public init(_ label: String, _ value: String?, sensitive: Bool = false, severity: Severity? = nil) {
        self.label = label; self.value = value ?? ""; self.sensitive = sensitive; self.severity = severity
    }
}

/// A sub-item inside a card (one display, one drive, one Bluetooth device).
public struct InfoItem: Identifiable, Equatable {
    public var title: String
    public var subtitle: String?
    public var facts: [InfoFact]
    public var severity: Severity?
    public var symbol: String?
    public var id: String { title + (subtitle ?? "") + String(facts.count) }
}

/// One component row of the System Information page (and one section of the hardware report).
public struct InfoCard: Identifiable, Equatable {
    public var id: String
    public var title: String
    public var symbol: String
    /// Text searched online when the name is clicked (never contains serials or user data).
    public var searchQuery: String?
    public var headline: String?
    public var facts: [InfoFact] = []
    public var items: [InfoItem] = []
    public var status: String?
    public var severity: Severity?
    public var notes: [String] = []
    /// Illustration catalog key drawn on the card.
    public var drawing: String?
    /// system_profiler data types this card depends on (spinner / Retry).
    public var slowTypes: [String] = []

    /// All texts of the card (for the search filter).
    public var searchableText: String {
        ([title, headline ?? "", status ?? ""] + facts.flatMap { [$0.label, $0.value] }
            + items.flatMap { [$0.title, $0.subtitle ?? ""] + $0.facts.flatMap { [$0.label, $0.value] } } + notes).joined(separator: " ")
    }
}

/// Builds the component cards from an inventory. Pure apart from translation (`L.s`) and `Format`.
public enum InfoCards {

    public static func all(_ inv: HardwareInventory, now: Date = Date()) -> [InfoCard] {
        [chip(inv), memory(inv), graphics(inv), displays(inv), storage(inv), power(inv), network(inv),
         bluetooth(inv), ports(inv), audio(inv), cameras(inv), protection(inv), macOS(inv, now: now)].compactMap { $0 }
    }

    /// Cards whose text contains every word of the query (case and diacritics insensitive).
    public static func filter(_ cards: [InfoCard], query: String) -> [InfoCard] {
        let words = query.lowercased().split(separator: " ").map(String.init).filter { !$0.isEmpty }
        guard !words.isEmpty else { return cards }
        return cards.filter { card in
            let text = card.searchableText.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            return words.allSatisfy { text.localizedCaseInsensitiveContains($0.folding(options: [.diacriticInsensitive], locale: nil)) }
        }
    }

    // MARK: machine header facts

    public static func machineFacts(_ inv: HardwareInventory, now: Date = Date()) -> [InfoFact] {
        let m = inv.machine
        var f: [InfoFact] = [
            InfoFact(L.s("sysinfo.machine.model", "Model"), m.marketingName),
            InfoFact(L.s("sysinfo.machine.identifier", "Model identifier"), m.modelIdentifier),
            InfoFact(L.s("sysinfo.machine.number", "Model number"), m.modelNumber),
            InfoFact(L.s("sysinfo.machine.serial", "Serial number"), m.serial, sensitive: true),
            InfoFact(L.s("sysinfo.machine.name", "Computer name"), m.computerName, sensitive: true),
            InfoFact(L.s("sysinfo.machine.chip", "Chip"), m.chipType ?? inv.chip.name),
            InfoFact(L.s("sysinfo.machine.memory", "Memory"), inv.memory.totalBytes.map { Format.bytes($0) }),
            InfoFact(L.s("sysinfo.machine.firmware", "System firmware"), m.bootROM),
        ]
        if let boot = inv.os.bootTime {
            f.append(InfoFact(L.s("sysinfo.machine.uptime", "Running for"), Format.duration(now.timeIntervalSince(boot))))
        }
        if let lock = m.activationLock {
            f.append(InfoFact(L.s("sysinfo.machine.activationLock", "Activation Lock"), lock ? L.s("sysinfo.on", "On") : L.s("sysinfo.off", "Off")))
        }
        return f.filter { !$0.value.isEmpty }
    }

    // MARK: chip

    static func chip(_ inv: HardwareInventory) -> InfoCard {
        let c = inv.chip
        var card = InfoCard(id: "chip", title: L.s("sysinfo.card.chip", "Chip"), symbol: "cpu")
        card.headline = c.name
        card.searchQuery = c.name
        card.drawing = Catalog.chipKey
        let p = c.performanceCores ?? 0, e = c.efficiencyCores ?? 0
        if p + e > 0 {
            card.facts.append(InfoFact(L.s("sysinfo.chip.cores", "CPU cores"),
                                       e > 0 ? L.s("sysinfo.chip.coresSplit", "{0} ({1} performance, {2} efficiency)", p + e, p, e) : "\(p)"))
        }
        if let mhz = c.maxPerformanceMHz { card.facts.append(InfoFact(L.s("sysinfo.chip.maxP", "Performance cores up to"), Format.frequency(mhz: mhz))) }
        if let mhz = c.maxEfficiencyMHz, e > 0 { card.facts.append(InfoFact(L.s("sysinfo.chip.maxE", "Efficiency cores up to"), Format.frequency(mhz: mhz))) }
        if let l2 = c.l2Performance { card.facts.append(InfoFact(L.s("sysinfo.chip.l2p", "L2 cache (performance)"), Format.bytes(UInt64(l2)))) }
        if let l2 = c.l2Efficiency, e > 0 { card.facts.append(InfoFact(L.s("sysinfo.chip.l2e", "L2 cache (efficiency)"), Format.bytes(UInt64(l2)))) }
        if let l1 = c.l1dPerformance { card.facts.append(InfoFact(L.s("sysinfo.chip.l1", "L1 data cache per core"), Format.bytes(UInt64(l1)))) }
        if let g = c.gpuCores { card.facts.append(InfoFact(L.s("sysinfo.chip.gpuCores", "GPU cores"), "\(g)")) }
        if let n = c.neuralEngineCores { card.facts.append(InfoFact(L.s("sysinfo.chip.ane", "Neural Engine"), L.s("sysinfo.chip.aneCores", "{0} cores", n))) }
        card.notes.append(L.s("sysinfo.chip.note", "Processor, graphics and memory are one chip (system on a chip). They cannot be replaced separately."))
        card.slowTypes = ["SPHardwareDataType"]
        return card
    }

    // MARK: memory

    static func memory(_ inv: HardwareInventory) -> InfoCard {
        let m = inv.memory
        var card = InfoCard(id: "memory", title: L.s("sysinfo.card.memory", "Memory"), symbol: "memorychip")
        card.headline = m.totalBytes.map { L.s("sysinfo.memory.headline", "{0} unified memory", Format.bytes($0)) }
        card.drawing = Catalog.memoryKey
        card.facts = [
            InfoFact(L.s("sysinfo.memory.size", "Size"), m.totalBytes.map { Format.bytes($0) }),
            InfoFact(L.s("sysinfo.memory.type", "Type"), m.type),
            InfoFact(L.s("sysinfo.memory.maker", "Manufacturer"), m.manufacturer),
            InfoFact(L.s("sysinfo.memory.gpu", "Usable by graphics"), m.gpuWorkingSetBytes.map { L.s("sysinfo.memory.gpuUpTo", "up to {0}", Format.bytes($0)) }),
        ].filter { !$0.value.isEmpty }
        card.status = L.s("sysinfo.memory.unified", "Unified memory, on the chip package, not upgradeable")
        card.notes.append(L.s("sysinfo.memory.note", "Apple silicon has no memory slots or channels to check. Processor and graphics share the same memory."))
        card.searchQuery = [m.type, m.totalBytes.map { Format.bytes($0) }].compactMap { $0 }.joined(separator: " ")
        card.slowTypes = ["SPMemoryDataType"]
        return card
    }

    // MARK: graphics

    static func graphics(_ inv: HardwareInventory) -> InfoCard? {
        guard !inv.graphics.isEmpty else { return nil }
        var card = InfoCard(id: "graphics", title: L.s("sysinfo.card.graphics", "Graphics"), symbol: "cube.transparent")
        let g = inv.graphics[0]
        card.headline = g.name
        card.searchQuery = g.name + " GPU"
        card.facts = [
            InfoFact(L.s("sysinfo.gpu.cores", "GPU cores"), (g.cores ?? inv.chip.gpuCores).map(String.init)),
            InfoFact(L.s("sysinfo.gpu.metal", "Metal support"), g.metalFamily),
            InfoFact(L.s("sysinfo.gpu.kind", "Type"), (g.bus?.lowercased().contains("built") ?? true) ? L.s("sysinfo.gpu.integrated", "Integrated in the chip") : g.bus),
            InfoFact(L.s("sysinfo.gpu.memory", "Graphics memory"), (g.unifiedMemory ?? true)
                     ? L.s("sysinfo.gpu.shared", "Shared with the system{0}", g.workingSetBytes.map { " · " + L.s("sysinfo.memory.gpuUpTo", "up to {0}", Format.bytes($0)) } ?? "")
                     : nil),
        ].filter { !$0.value.isEmpty }
        card.slowTypes = ["SPDisplaysDataType"]
        return card
    }

    // MARK: displays

    static func displays(_ inv: HardwareInventory) -> InfoCard? {
        guard !inv.displays.isEmpty else { return nil }
        var card = InfoCard(id: "displays", title: L.s("sysinfo.card.displays", "Displays"), symbol: "display")
        card.headline = inv.displays.count == 1 ? inv.displays[0].name : L.s("sysinfo.displays.count", "{0} displays", inv.displays.count)
        card.drawing = inv.displays.contains(where: { $0.builtIn }) ? Catalog.displayBuiltInKey : Catalog.displayExternalKey
        card.items = inv.displays.map { d in
            InfoItem(title: d.name, subtitle: d.builtIn ? L.s("sysinfo.displays.builtIn", "Built-in") : (d.connection ?? L.s("sysinfo.displays.external", "External")),
                     facts: [
                        InfoFact(L.s("sysinfo.displays.looksLike", "Looks like"), d.resolution),
                        InfoFact(L.s("sysinfo.displays.pixels", "Pixels"), d.pixels),
                        InfoFact(L.s("sysinfo.displays.refresh", "Refresh rate"), d.refreshHz.map { L.s("sysinfo.displays.hz", "up to {0} Hz", Format.number($0, decimals: 0)) }),
                        InfoFact(L.s("sysinfo.displays.type", "Panel"), d.type),
                        InfoFact(L.s("sysinfo.displays.hdr", "HDR"), d.hdr.map { $0 ? L.s("sysinfo.yes", "Yes") : L.s("sysinfo.no", "No") }),
                        InfoFact(L.s("sysinfo.displays.color", "Colour profile"), d.colorSpace),
                     ].filter { !$0.value.isEmpty },
                     severity: nil, symbol: d.builtIn ? "laptopcomputer" : "display")
        }
        card.slowTypes = ["SPDisplaysDataType"]
        return card
    }

    // MARK: storage

    public static let diskWarnPercent = 85.0
    public static let diskCritPercent = 95.0

    /// Volumes the user sees (start-up volume and /Volumes, no disk images, the Data twin of "/" folded in).
    public static func visibleVolumes(_ inv: HardwareInventory) -> [DiskInfo] {
        inv.storage.filter { !$0.isHiddenSystemVolume && !$0.isDiskImage }
    }

    public static func volumeSeverity(_ v: DiskInfo) -> Severity {
        guard let u = v.usedFraction else { return .ok }
        if u * 100 >= diskCritPercent { return .critical }
        if u * 100 >= diskWarnPercent { return .warning }
        return .ok
    }

    static func storage(_ inv: HardwareInventory) -> InfoCard {
        var card = InfoCard(id: "storage", title: L.s("sysinfo.card.storage", "Storage"), symbol: "internaldrive")
        card.drawing = Catalog.ssdKey
        var items: [InfoItem] = []
        for d in inv.drives {
            let sev: Severity = d.smartFailing ? .critical : .ok
            items.append(InfoItem(title: d.name, subtitle: d.isInternal ? L.s("sysinfo.storage.isInternal", "Internal SSD") : L.s("sysinfo.storage.externalDrive", "External drive"), facts: [
                InfoFact(L.s("sysinfo.storage.capacity", "Capacity"), d.sizeBytes.map { Format.bytes($0) }),
                InfoFact(L.s("sysinfo.storage.smart", "Health (SMART)"), d.smartStatus.map { smartText($0) }, severity: sev),
                InfoFact(L.s("sysinfo.storage.trim", "TRIM"), d.trim.map { $0 ? L.s("sysinfo.storage.trimOn", "Supported") : L.s("sysinfo.no", "No") }),
                InfoFact(L.s("sysinfo.storage.firmware", "Firmware"), d.revision),
                InfoFact(L.s("sysinfo.machine.serial", "Serial number"), d.serial, sensitive: true),
            ].filter { !$0.value.isEmpty }, severity: sev, symbol: "internaldrive"))
        }
        for v in visibleVolumes(inv) {
            let sev = volumeSeverity(v)
            let external = v.isInternal == false
            var facts = [
                InfoFact(L.s("sysinfo.storage.free", "Free"), v.freeBytes.map { fb in L.s("sysinfo.storage.freeOf", "{0} of {1}", Format.bytes(fb), v.sizeBytes.map { Format.bytes($0) } ?? "?") }, severity: sev == .ok ? nil : sev),
                InfoFact(L.s("sysinfo.storage.fs", "Format"), v.fileSystem),
            ]
            if external { facts.append(InfoFact(L.s("sysinfo.storage.connection", "Connection"), v.protocolName)) }
            items.append(InfoItem(title: v.name, subtitle: v.mountPoint == "/" ? L.s("sysinfo.storage.startup", "Start-up volume") : (external ? L.s("sysinfo.storage.externalVolume", "External volume") : v.deviceName),
                                  facts: facts.filter { !$0.value.isEmpty }, severity: sev, symbol: external ? "externaldrive" : "folder"))
        }
        card.items = items
        if let worst = items.compactMap(\.severity).max(), worst >= .warning {
            card.severity = worst
            card.status = inv.drives.contains(where: \.smartFailing)
                ? L.s("sysinfo.storage.failing", "A drive reports a health problem. Back up your data now.")
                : L.s("sysinfo.storage.almostFull", "A volume is almost full. macOS slows down and updates can fail when free space runs out.")
        }
        card.headline = inv.drives.first.map { d in [d.name, d.sizeBytes.map { Format.bytes($0) }].compactMap { $0 }.joined(separator: " · ") }
        card.searchQuery = inv.drives.first?.name
        card.slowTypes = ["SPNVMeDataType", "SPStorageDataType"]
        return card
    }

    static func smartText(_ raw: String) -> String {
        let s = raw.lowercased()
        if s.contains("verified") { return L.s("sysinfo.storage.smartOk", "Verified (no problems reported)") }
        if s.contains("fail") { return L.s("sysinfo.storage.smartFail", "Failing: back up now") }
        if s.contains("not supported") { return L.s("sysinfo.storage.smartNA", "Not reported by this drive") }
        return raw
    }

    // MARK: power / battery

    static func power(_ inv: HardwareInventory) -> InfoCard? {
        let b = inv.battery, p = inv.power
        if b == nil && p?.adapterWatts == nil && p?.lowPowerMode == nil { return nil }
        var card = InfoCard(id: "power", title: b != nil ? L.s("sysinfo.card.battery", "Battery and power") : L.s("sysinfo.card.power", "Power"), symbol: b != nil ? "battery.75percent" : "powerplug")
        if let b {
            card.drawing = Catalog.batteryKey
            var sev: Severity = .ok
            if b.needsService { sev = .warning }
            if let h = b.healthPercent, h < 80 { sev = max(sev, .warning) }
            card.severity = sev
            card.headline = b.percent.map { L.s("sysinfo.battery.charge", "{0} charged", Format.percent($0)) }
            card.facts += [
                InfoFact(L.s("sysinfo.battery.condition", "Condition"), b.condition.map(conditionText), severity: b.needsService ? .warning : nil),
                InfoFact(L.s("sysinfo.battery.health", "Maximum capacity"), b.healthPercent.map { Format.percent($0) }, severity: (b.healthPercent ?? 100) < 80 ? .warning : nil),
                InfoFact(L.s("sysinfo.battery.cycles", "Charge cycles"), b.cycleCount.map { c in b.designCycleCount.map { L.s("sysinfo.battery.cyclesOf", "{0} of {1} rated", c, $0) } ?? "\(c)" }),
                InfoFact(L.s("sysinfo.battery.temp", "Temperature"), b.temperatureCelsius.map { Format.temperature($0) }),
            ]
            if sev >= .warning {
                card.status = L.s("sysinfo.battery.service", "The battery holds noticeably less charge than when new. An Apple service provider can replace it.")
            }
        }
        if let p {
            card.facts += [
                InfoFact(L.s("sysinfo.power.adapter", "Power adapter"), p.adapterWatts.map { w in [L.s("sysinfo.power.watts", "{0} W", w), p.adapterName].compactMap { $0 }.joined(separator: " · ") }
                         ?? (p.adapterConnected == false && b != nil ? L.s("sysinfo.power.onBattery", "Not connected (on battery)") : nil)),
                InfoFact(L.s("sysinfo.power.mode", "Energy mode"), energyMode(p)),
            ]
        }
        card.facts = card.facts.filter { !$0.value.isEmpty }
        card.slowTypes = ["SPPowerDataType"]
        return card
    }

    static func energyMode(_ p: PowerInfo) -> String? {
        if p.lowPowerMode == true { return L.s("sysinfo.power.low", "Low Power Mode") }
        if p.highPowerMode == true { return L.s("sysinfo.power.high", "High Power Mode") }
        if p.lowPowerMode == false { return L.s("sysinfo.power.automatic", "Automatic") }
        return nil
    }

    static func conditionText(_ raw: String) -> String {
        switch raw.lowercased() {
        case "good", "normal": return L.s("sysinfo.battery.good", "Normal")
        case let s where s.contains("service"): return L.s("sysinfo.battery.serviceShort", "Service recommended")
        default: return raw
        }
    }

    // MARK: network

    static func network(_ inv: HardwareInventory) -> InfoCard? {
        guard !inv.network.isEmpty || inv.wifi != nil else { return nil }
        var card = InfoCard(id: "network", title: L.s("sysinfo.card.network", "Network"), symbol: "network")
        if let w = inv.wifi {
            let gen = w.generation
            card.items.append(InfoItem(title: "Wi-Fi", subtitle: w.connected ? L.s("sysinfo.net.connected", "Connected") : L.s("sysinfo.net.notConnected", "Not connected"), facts: [
                InfoFact(L.s("sysinfo.net.standard", "Standard"), [gen, w.phyMode].compactMap { $0 }.joined(separator: " · ")),
                InfoFact(L.s("sysinfo.net.channel", "Channel"), w.channel),
                InfoFact(L.s("sysinfo.net.rate", "Link speed"), w.rateMbps.map { L.s("sysinfo.net.mbps", "{0} Mbit/s", Format.number($0, decimals: 0)) }),
                InfoFact(L.s("sysinfo.net.signal", "Signal"), w.rssi.map { r in w.noise.map { L.s("sysinfo.net.signalNoise", "{0} dBm (noise {1} dBm)", r, $0) } ?? "\(r) dBm" }),
                InfoFact(L.s("sysinfo.net.security", "Security"), w.security),
                InfoFact(L.s("sysinfo.net.supports", "Supports"), w.supportedPHY),
                InfoFact(L.s("sysinfo.net.mac", "MAC address"), w.macAddress, sensitive: true),
            ].filter { !$0.value.isEmpty }, severity: nil, symbol: "wifi"))
            card.headline = gen.map { "Wi-Fi · \($0)" } ?? "Wi-Fi"
        }
        var idle = 0
        for n in inv.network where n.kind != "AirPort" && n.bsdName != inv.wifi?.interface {
            // Adapters without a connection are counted, not listed (docks and phones add many of them).
            guard n.active || n.bsdName.hasPrefix("bridge") else { idle += 1; continue }
            card.items.append(InfoItem(title: n.name, subtitle: n.active ? L.s("sysinfo.net.connected", "Connected") : L.s("sysinfo.net.notConnected", "Not connected"), facts: [
                InfoFact(L.s("sysinfo.net.interface", "Interface"), n.bsdName),
                InfoFact(L.s("sysinfo.net.ip", "IP address"), n.ipv4.first, sensitive: true),
                InfoFact(L.s("sysinfo.net.mac", "MAC address"), n.macAddress, sensitive: true),
            ].filter { !$0.value.isEmpty }, severity: nil, symbol: n.bsdName.hasPrefix("bridge") ? "bolt.horizontal" : "cable.connector"))
        }
        if idle > 0 { card.notes.append(L.s("sysinfo.net.idle", "{0} more network adapters are not connected.", idle)) }
        card.slowTypes = ["SPAirPortDataType", "SPNetworkDataType"]
        card.searchQuery = inv.wifi?.cardType.map { "Wi-Fi \($0)" }
        return card
    }

    // MARK: bluetooth

    static func bluetooth(_ inv: HardwareInventory) -> InfoCard? {
        guard let b = inv.bluetooth else { return nil }
        var card = InfoCard(id: "bluetooth", title: "Bluetooth", symbol: "dot.radiowaves.left.and.right")
        let connected = b.devices.filter(\.connected).count
        card.headline = b.poweredOn == false ? L.s("sysinfo.off", "Off") : L.s("sysinfo.bt.devices", "{0} connected · {1} paired", connected, b.devices.count)
        card.facts = [
            InfoFact(L.s("sysinfo.bt.chipset", "Chipset"), b.chipset),
            InfoFact(L.s("sysinfo.bt.firmware", "Firmware"), b.firmware),
            InfoFact(L.s("sysinfo.bt.transport", "Connection"), b.transport),
        ].filter { !$0.value.isEmpty }
        card.items = b.devices.prefix(12).map { d in
            InfoItem(title: d.name, subtitle: [d.kind.map(kindText), d.connected ? L.s("sysinfo.net.connected", "Connected") : L.s("sysinfo.bt.notConnected", "Paired, not connected")].compactMap { $0 }.joined(separator: " · "),
                     facts: [InfoFact(L.s("sysinfo.bt.battery", "Battery"), d.battery.map { Format.percent(Double($0)) })].filter { !$0.value.isEmpty },
                     severity: nil, symbol: symbol(forKind: d.kind))
        }
        if b.devices.count > 12 { card.notes.append(L.s("core.more", "+{0} more", b.devices.count - 12)) }
        card.slowTypes = ["SPBluetoothDataType"]
        return card
    }

    static func kindText(_ k: String) -> String {
        switch k.lowercased() {
        case "mouse": return L.s("sysinfo.kind.mouse", "Mouse")
        case "keyboard": return L.s("sysinfo.kind.keyboard", "Keyboard")
        case "headphones", "headset": return L.s("sysinfo.kind.headphones", "Headphones")
        case "speaker": return L.s("sysinfo.kind.speaker", "Speaker")
        case "trackpad": return L.s("sysinfo.kind.trackpad", "Trackpad")
        case "gamepad", "game controller": return L.s("sysinfo.kind.gamepad", "Game controller")
        default: return k
        }
    }

    static func symbol(forKind k: String?) -> String {
        switch (k ?? "").lowercased() {
        case "mouse": return "computermouse"
        case "keyboard": return "keyboard"
        case "headphones", "headset": return "headphones"
        case "speaker": return "hifispeaker"
        case "trackpad": return "rectangle.and.hand.point.up.left"
        case "gamepad", "game controller": return "gamecontroller"
        default: return "dot.radiowaves.left.and.right"
        }
    }

    // MARK: ports and peripherals

    static func ports(_ inv: HardwareInventory) -> InfoCard? {
        guard !inv.thunderboltPorts.isEmpty || !inv.usb.isEmpty || !inv.thunderbolt.isEmpty else { return nil }
        var card = InfoCard(id: "ports", title: L.s("sysinfo.card.ports", "Ports and peripherals"), symbol: "cable.connector.horizontal")
        if !inv.thunderboltPorts.isEmpty {
            let speed = inv.thunderboltPorts.compactMap(\.speed).first
            card.facts.append(InfoFact(L.s("sysinfo.ports.tb", "Thunderbolt / USB 4 ports"), [L.s("sysinfo.ports.count", "{0} ports", inv.thunderboltPorts.count), speed].compactMap { $0 }.joined(separator: " · ")))
            let used = inv.thunderboltPorts.filter(\.connected).count
            card.facts.append(InfoFact(L.s("sysinfo.ports.inUse", "In use"), "\(used)"))
        }
        let devices = (inv.thunderbolt + inv.usb.filter { !$0.builtIn })
        card.items = devices.prefix(16).map { d in
            InfoItem(title: d.name, subtitle: [d.bus, d.vendor].compactMap { $0 }.joined(separator: " · "),
                     facts: [InfoFact(L.s("sysinfo.ports.speed", "Speed"), d.speed)].filter { !$0.value.isEmpty },
                     severity: nil, symbol: d.bus == "Thunderbolt" ? "bolt" : "cable.connector")
        }
        card.headline = devices.isEmpty ? L.s("sysinfo.ports.none", "Nothing connected") : L.s("sysinfo.ports.devices", "{0} connected", devices.count)
        card.slowTypes = ["SPThunderboltDataType", "SPUSBHostDataType"]
        return card
    }

    // MARK: audio / camera

    static func audio(_ inv: HardwareInventory) -> InfoCard? {
        guard !inv.audio.isEmpty else { return nil }
        var card = InfoCard(id: "audio", title: L.s("sysinfo.card.audio", "Audio"), symbol: "speaker.wave.2")
        card.items = inv.audio.map { a in
            var roles: [String] = []
            if a.defaultOutput { roles.append(L.s("sysinfo.audio.defaultOut", "default output")) }
            if a.defaultInput { roles.append(L.s("sysinfo.audio.defaultIn", "default input")) }
            return InfoItem(title: a.name, subtitle: ([a.transport.map(transportText)] + roles.map { Optional($0) }).compactMap { $0 }.joined(separator: " · "), facts: [
                InfoFact(L.s("sysinfo.audio.channels", "Channels"), channelText(a)),
                InfoFact(L.s("sysinfo.audio.rate", "Sample rate"), a.sampleRate.map { L.s("sysinfo.audio.khz", "{0} kHz", Format.number($0 / 1000, decimals: 1)) }),
            ].filter { !$0.value.isEmpty }, severity: nil, symbol: (a.outputs ?? 0) > 0 ? "speaker.wave.2" : "mic")
        }
        card.headline = inv.audio.first(where: \.defaultOutput)?.name
        card.slowTypes = ["SPAudioDataType"]
        return card
    }

    /// Translates the generic transport words; brand names (USB, HDMI, Bluetooth…) stay as they are.
    static func transportText(_ raw: String) -> String {
        switch raw.lowercased() {
        case "built-in", "builtin": return L.s("sysinfo.audio.builtIn", "Built-in")
        case "virtual", "aggregate": return L.s("sysinfo.audio.virtual", "Virtual")
        default: return raw
        }
    }

    static func channelText(_ a: AudioDevice) -> String? {
        var parts: [String] = []
        if let o = a.outputs, o > 0 { parts.append(L.s("sysinfo.audio.out", "{0} out", o)) }
        if let i = a.inputs, i > 0 { parts.append(L.s("sysinfo.audio.in", "{0} in", i)) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    static func cameras(_ inv: HardwareInventory) -> InfoCard? {
        guard !inv.cameras.isEmpty else { return nil }
        var card = InfoCard(id: "camera", title: L.s("sysinfo.card.camera", "Camera"), symbol: "web.camera")
        card.items = inv.cameras.map { InfoItem(title: $0.name, subtitle: $0.model, facts: [], severity: nil, symbol: "web.camera") }
        card.headline = inv.cameras.first?.name
        card.slowTypes = ["SPCameraDataType"]
        return card
    }

    // MARK: protection

    static func protection(_ inv: HardwareInventory) -> InfoCard {
        let p = inv.protection
        var card = InfoCard(id: "protection", title: L.s("sysinfo.card.protection", "Protection"), symbol: "lock.shield")
        func onOff(_ b: Bool?) -> String? { b.map { $0 ? L.s("sysinfo.on", "On") : L.s("sysinfo.off", "Off") } }
        func sev(_ b: Bool?) -> Severity? { b == false ? .warning : nil }
        card.facts = [
            InfoFact(L.s("sysinfo.prot.sip", "System Integrity Protection"), onOff(p.sip), severity: sev(p.sip)),
            InfoFact(L.s("sysinfo.prot.secureBoot", "Secure Boot"), p.secureBoot.map(secureBootText), severity: sev(p.secureBootFull)),
            InfoFact("FileVault", onOff(p.fileVault), severity: sev(p.fileVault)),
            InfoFact(L.s("sysinfo.prot.firewall", "Firewall"), onOff(p.firewall), severity: sev(p.firewall)),
            InfoFact("Gatekeeper", onOff(p.gatekeeper), severity: sev(p.gatekeeper)),
        ].filter { !$0.value.isEmpty }
        let score = p.score
        if score.known > 0 {
            card.headline = L.s("sysinfo.prot.score", "{0} of {1} protections active", score.active, score.known)
            card.severity = score.active < score.known ? .warning : .ok
            if score.active < score.known {
                card.status = L.s("sysinfo.prot.advice", "Turning the missing protections back on makes the Mac harder to attack. FileVault and the firewall are in System Settings > Privacy & Security and Network.")
            }
        }
        card.slowTypes = ["SPiBridgeDataType"]
        return card
    }

    static func secureBootText(_ raw: String) -> String {
        let s = raw.lowercased()
        if s.contains("full") { return L.s("sysinfo.prot.full", "Full Security") }
        if s.contains("reduced") { return L.s("sysinfo.prot.reduced", "Reduced Security") }
        if s.contains("permissive") { return L.s("sysinfo.prot.permissive", "Permissive Security") }
        return raw
    }

    // MARK: macOS

    public static let updateStaleDays = 60

    static func macOS(_ inv: HardwareInventory, now: Date) -> InfoCard {
        let os = inv.os
        var card = InfoCard(id: "macos", title: "macOS", symbol: "apple.logo")
        let name = os.major.flatMap { MacOSSupport.marketingName(major: $0) }
        card.headline = ["macOS", name, os.productVersion].compactMap { $0 }.joined(separator: " ")
        card.facts = [
            InfoFact(L.s("sysinfo.os.version", "Version"), os.productVersion.map { v in os.build.map { "\(v) (\($0))" } ?? v }),
            InfoFact(L.s("sysinfo.os.kernel", "Kernel"), os.kernel),
            InfoFact(L.s("sysinfo.os.startupDisk", "Start-up disk"), os.bootVolume),
            InfoFact(L.s("sysinfo.os.bootMode", "Start-up mode"), os.bootMode.map { $0 == "normal" ? L.s("sysinfo.os.normal", "Normal") : ($0 == "safe" ? L.s("sysinfo.os.safe", "Safe Mode") : $0) }),
            InfoFact(L.s("sysinfo.os.setup", "Set up on"), os.setupDate.map { Format.date($0) }),
            InfoFact(L.s("sysinfo.os.lastUpdate", "Last macOS update"), os.lastUpdate.map { d in [Format.date(d), os.lastUpdateName].compactMap { $0 }.joined(separator: " · ") }),
        ].filter { !$0.value.isEmpty }
        if let major = os.major {
            switch MacOSSupport.status(major: major) {
            case .unsupported:
                card.severity = .critical
                card.status = L.s("sysinfo.os.unsupported", "This macOS version no longer receives security updates. Upgrade macOS, or if this Mac cannot run a newer version, plan a replacement.")
            case .current, .supported, .newer:
                card.severity = .ok
            }
        }
        if let days = daysSinceUpdate(os, now: now), days > updateStaleDays {
            card.severity = max(card.severity ?? .ok, .warning)
            card.status = card.status ?? L.s("sysinfo.os.staleAdvice", "No macOS update for {0} days. Open Software Update to check for security fixes.", days)
        }
        card.searchQuery = card.headline
        card.slowTypes = ["SPSoftwareDataType"]
        return card
    }

    public static func daysSinceUpdate(_ os: OSInfo, now: Date) -> Int? {
        guard let last = os.lastUpdate ?? os.setupDate else { return nil }
        return max(0, Int(now.timeIntervalSince(last) / 86_400))
    }

    /// Timeline points: set up -> last update -> today (fraction 0…1 along the line).
    public static func timeline(_ os: OSInfo, now: Date) -> [(label: String, date: Date, fraction: Double)] {
        var pts: [(String, Date)] = []
        if let s = os.setupDate { pts.append((L.s("sysinfo.os.tlSetup", "Set up"), s)) }
        if let u = os.lastUpdate, u > (os.setupDate ?? .distantPast) { pts.append((L.s("sysinfo.os.tlUpdate", "Last update"), u)) }
        pts.append((L.s("sysinfo.os.tlToday", "Today"), now))
        guard let first = pts.first?.1, now > first else { return pts.map { ($0.0, $0.1, 1) } }
        let span = now.timeIntervalSince(first)
        return pts.map { ($0.0, $0.1, min(1, max(0, $0.1.timeIntervalSince(first) / span))) }
    }
}

/// The "To check" list: almost full volumes, unsupported or stale macOS, protections off, battery service.
public enum Attention {
    public static func items(_ inv: HardwareInventory, now: Date = Date()) -> [Problem] {
        var out: [Problem] = []
        for d in inv.drives where d.smartFailing {
            out.append(Problem(id: "smart.\(d.name)", severity: .critical, title: L.s("sysinfo.attn.smart", "{0} reports a health problem", d.name),
                               explanation: L.s("sysinfo.storage.failing", "A drive reports a health problem. Back up your data now."),
                               actionTitle: L.s("sysinfo.attn.openStorage", "Open Storage"), action: .page(PageID.storage.rawValue, target: "smart")))
        }
        for v in InfoCards.visibleVolumes(inv) {
            let sev = InfoCards.volumeSeverity(v)
            guard sev >= .warning, let free = v.freeBytes else { continue }
            out.append(Problem(id: "disk.\(v.name)", severity: sev, title: L.s("sysinfo.attn.diskLow", "{0} almost full · {1} free", v.name, Format.bytes(free)),
                               explanation: L.s("sysinfo.storage.almostFull", "A volume is almost full. macOS slows down and updates can fail when free space runs out."),
                               actionTitle: L.s("sysinfo.attn.freeSpace", "Free up space"), action: .page(PageID.storage.rawValue, target: "space")))
        }
        if let major = inv.os.major, MacOSSupport.status(major: major) == .unsupported {
            out.append(Problem(id: "os.unsupported", severity: .critical, title: L.s("sysinfo.attn.osUnsupported", "macOS {0} no longer receives security updates", major),
                               explanation: L.s("sysinfo.os.unsupported", "This macOS version no longer receives security updates. Upgrade macOS, or if this Mac cannot run a newer version, plan a replacement."),
                               actionTitle: L.s("sysinfo.attn.softwareUpdate", "Software Update"), action: .url(SettingsPane.softwareUpdate)))
        }
        if let days = InfoCards.daysSinceUpdate(inv.os, now: now), days > InfoCards.updateStaleDays {
            out.append(Problem(id: "os.stale", severity: .warning, title: L.s("sysinfo.attn.stale", "No macOS update for {0} days", days),
                               explanation: L.s("sysinfo.os.staleAdvice", "No macOS update for {0} days. Open Software Update to check for security fixes.", days),
                               actionTitle: L.s("sysinfo.attn.softwareUpdate", "Software Update"), action: .url(SettingsPane.softwareUpdate)))
        }
        let score = inv.protection.score
        if score.known > 0, score.active < score.known {
            out.append(Problem(id: "protection", severity: .warning, title: L.s("sysinfo.prot.score", "{0} of {1} protections active", score.active, score.known),
                               explanation: L.s("sysinfo.prot.advice", "Turning the missing protections back on makes the Mac harder to attack. FileVault and the firewall are in System Settings > Privacy & Security and Network."),
                               actionTitle: L.s("sysinfo.attn.privacy", "Privacy & Security"), action: .url(SettingsPane.privacySecurity)))
        }
        if let b = inv.battery, b.needsService || (b.healthPercent ?? 100) < 80 {
            out.append(Problem(id: "battery", severity: .warning, title: L.s("sysinfo.attn.battery", "Battery service recommended"),
                               explanation: L.s("sysinfo.battery.service", "The battery holds noticeably less charge than when new. An Apple service provider can replace it."),
                               actionTitle: L.s("sysinfo.attn.openPower", "Open Power"), action: .page(PageID.power.rawValue, target: "battery")))
        }
        return out.sorted { $0.severity > $1.severity }
    }
}
