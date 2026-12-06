import Foundation
import IOKit
import IOKit.ps
import CheckupCore

/// Everything the battery cards show, read from AppleSmartBattery. Richer than core's `BatteryState`
/// (capacities in mAh, cells, adapter, charger state) and tolerant of macOS moving keys into `BatteryData`.
struct BatteryInfo: Codable, Equatable, Sendable {
    var percent: Double
    var isCharging: Bool
    var externalConnected: Bool
    var fullyCharged: Bool
    var voltage: Double?            // V
    var amperage: Double?           // A, negative = discharging
    var cycleCount: Int?
    var designCycleCount: Int?
    var designCapacity: Double?     // mAh
    var fullChargeCapacity: Double? // mAh (AppleRawMaxCapacity / FullChargeCapacity)
    var nominalCapacity: Double?    // mAh
    var remainingCapacity: Double?  // mAh
    var temperatureC: Double?
    var minutesToEmpty: Int?
    var minutesToFull: Int?
    var adapterWatts: Int?
    var adapterName: String?
    var adapterVoltage: Double?
    var notChargingReason: Int?
    var cellVoltages: [Double] = []
    var serial: String?
    var deviceName: String?
    var manufacturer: String?
    var manufactureDate: Date?
    var systemPowerIn: Double?      // W from the adapter (PowerTelemetryData)
    var systemLoad: Double?         // W whole system (PowerTelemetryData)

    /// Signed battery power in W (positive = charging).
    var watts: Double? {
        guard let v = voltage, let a = amperage else { return nil }
        return v * a
    }

    var healthPercent: Double? {
        guard let design = designCapacity, design > 0, let full = fullChargeCapacity ?? nominalCapacity, full > 0 else { return nil }
        return min(100, full / design * 100)
    }

    /// Nominal pack voltage: 3.85 V per cell in series when the cell count is known.
    var nominalVoltage: Double? {
        cellVoltages.isEmpty ? nil : Double(cellVoltages.count) * 3.85
    }

    private var whVoltage: Double? { nominalVoltage ?? voltage }
    var fullChargeWh: Double? { fullChargeCapacity.flatMap { c in whVoltage.map { c * $0 / 1000 } } }
    var designWh: Double? { designCapacity.flatMap { c in whVoltage.map { c * $0 / 1000 } } }
    var nowWh: Double? {
        if let r = remainingCapacity, let v = whVoltage { return r * v / 1000 }
        return fullChargeWh.map { $0 * percent / 100 }
    }
}

enum BatteryParser {
    /// Pure: AppleSmartBattery property dictionary → BatteryInfo (nil when no battery).
    static func parse(_ p: [String: Any]) -> BatteryInfo? {
        let data = p["BatteryData"] as? [String: Any] ?? [:]
        func num(_ k: String) -> Double? { ((p[k] ?? data[k]) as? NSNumber)?.doubleValue }
        func signed(_ k: String) -> Double? { ((p[k] ?? data[k]) as? NSNumber).map { Double($0.int64Value) } }
        func bool(_ k: String) -> Bool? {
            if let b = p[k] as? Bool { return b }
            return (p[k] as? NSNumber)?.boolValue
        }
        guard let current = num("CurrentCapacity"), let maxCap = num("MaxCapacity"), maxCap > 0 else { return nil }
        if let installed = bool("BatteryInstalled"), !installed { return nil }
        var b = BatteryInfo(percent: min(100, current / maxCap * 100),
                            isCharging: bool("IsCharging") ?? false,
                            externalConnected: bool("ExternalConnected") ?? false,
                            fullyCharged: bool("FullyCharged") ?? false)
        if let mv = num("Voltage") ?? num("AppleRawBatteryVoltage"), mv > 0 { b.voltage = mv / 1000 }
        if let ma = signed("InstantAmperage") ?? signed("Amperage") { b.amperage = ma / 1000 }
        b.cycleCount = num("CycleCount").map(Int.init)
        b.designCycleCount = num("DesignCycleCount9C").map(Int.init)
        b.designCapacity = num("DesignCapacity")
        // On recent macOS MaxCapacity is a percentage (100); the raw mAh figure is AppleRawMaxCapacity.
        b.fullChargeCapacity = num("AppleRawMaxCapacity") ?? num("FullChargeCapacity") ?? (maxCap > 150 ? maxCap : nil)
        b.nominalCapacity = num("NominalChargeCapacity")
        b.remainingCapacity = num("AppleRawCurrentCapacity") ?? num("RemainingCapacity") ?? (current > 150 ? current : nil)
        if let t = num("Temperature") ?? num("VirtualTemperature"), t > 0 { b.temperatureC = t / 100 }
        if let t = num("AvgTimeToEmpty") ?? num("TimeRemaining"), t > 0, t < 65535, !b.externalConnected { b.minutesToEmpty = Int(t) }
        if let t = num("AvgTimeToFull"), t > 0, t < 65535 { b.minutesToFull = Int(t) }
        if let a = p["AdapterDetails"] as? [String: Any] {
            b.adapterWatts = (a["Watts"] as? NSNumber)?.intValue
            b.adapterName = (a["Name"] as? String) ?? (a["Description"] as? String)
            b.adapterVoltage = (a["AdapterVoltage"] as? NSNumber).map { $0.doubleValue / 1000 }
        }
        if let c = p["ChargerData"] as? [String: Any] { b.notChargingReason = (c["NotChargingReason"] as? NSNumber)?.intValue }
        if let cells = (data["CellVoltage"] ?? p["CellVoltage"]) as? [NSNumber] {
            b.cellVoltages = cells.map { $0.doubleValue / 1000 }.filter { $0 > 0 }
        }
        b.serial = (p["Serial"] as? String) ?? (p["BatterySerialNumber"] as? String)
        b.deviceName = p["DeviceName"] as? String
        b.manufacturer = p["Manufacturer"] as? String
        if let raw = num("ManufactureDate") { b.manufactureDate = decodeManufactureDate(Int(raw)) }
        if let t = p["PowerTelemetryData"] as? [String: Any] {
            if let w = (t["SystemPowerIn"] as? NSNumber)?.doubleValue, w > 0, w < 1_000_000 { b.systemPowerIn = w / 1000 }
            if let w = (t["SystemLoad"] as? NSNumber)?.doubleValue, w > 0, w < 1_000_000 { b.systemLoad = w / 1000 }
        }
        return b
    }

    /// Smart Battery date: ((year-1980) << 9) | (month << 5) | day.
    static func decodeManufactureDate(_ v: Int) -> Date? {
        let day = v & 0x1f, month = (v >> 5) & 0xf, year = (v >> 9) + 1980
        guard (1...31).contains(day), (1...12).contains(month), (2005...2100).contains(year) else { return nil }
        return Calendar(identifier: .gregorian).date(from: DateComponents(year: year, month: month, day: day))
    }

    /// Live read (unprivileged).
    static func read() -> BatteryInfo? {
        IORegistry.properties(className: "AppleSmartBattery").flatMap(parse)
    }
}

/// Facts from `system_profiler SPPowerDataType -json`: macOS's own condition and maximum capacity.
struct SystemPowerProfile: Equatable, Sendable {
    var condition: String?
    var maximumCapacityPercent: Double?
    var cycleCount: Int?
    var serial: String?
    var chargerWatts: Int?
    var upsInstalled: Bool?

    var serviceRecommended: Bool {
        guard let c = condition?.lowercased() else { return false }
        return c.contains("service") || c.contains("replace") || c == "poor" || c == "fair" || c == "check battery"
    }

    static func parse(_ data: Data) -> SystemPowerProfile? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = root["SPPowerDataType"] as? [[String: Any]] else { return nil }
        var p = SystemPowerProfile()
        for item in items {
            if let h = item["sppower_battery_health_info"] as? [String: Any] {
                p.condition = h["sppower_battery_health"] as? String
                if let m = h["sppower_battery_health_maximum_capacity"] as? String {
                    p.maximumCapacityPercent = Double(m.replacingOccurrences(of: "%", with: "").trimmingCharacters(in: .whitespaces))
                }
                p.cycleCount = (h["sppower_battery_cycle_count"] as? NSNumber)?.intValue
            }
            if let m = item["sppower_battery_model_info"] as? [String: Any] { p.serial = m["sppower_battery_serial_number"] as? String }
            if let w = item["sppower_ac_charger_watts"] as? String { p.chargerWatts = Int(w) }
            if let u = item["sppower_ups_installed"] as? String { p.upsInstalled = u.uppercased() == "TRUE" }
        }
        return p
    }

    static func read() async -> SystemPowerProfile? {
        let r = await PowerEnvironment.shell.run("/usr/sbin/system_profiler", ["-json", "SPPowerDataType"], timeout: 30)
        guard r.ok else { return nil }
        return parse(Data(r.stdout.utf8))
    }
}

/// Internal battery present? (IOPS list, then registry.)
enum BatteryPresence {
    static func hasInternalBattery() -> Bool {
        if let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
           let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] {
            for ps in list {
                if let d = IOPSGetPowerSourceDescription(info, ps)?.takeUnretainedValue() as? [String: Any],
                   (d[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType { return true }
            }
        }
        return MachineInfo.current.hasBattery
    }
}

// MARK: - Verdicts (pure)

enum BatteryVerdictKind: String, Codable, Sendable { case charging, full, pluggedIdle, notCharging, onBattery, onBatteryLow }

struct BatteryAssessment: Equatable, Sendable {
    var verdict: BatteryVerdictKind
    var severity: Severity
    var voltageLow: Bool
    var healthTrusted: Bool
}

enum BatteryVerdict {
    static let stuckBelowPercent = 5.0
    static let fullFromPercent = 95.0

    /// Below three quarters of the nominal voltage the pack is deeply discharged or faulty.
    static func isVoltageLow(voltage: Double?, nominal: Double?) -> Bool {
        guard let v = voltage, let n = nominal, n > 3, n < 30, v > 0.5 else { return false }
        return v < n * 0.75
    }

    /// Port of SMD Win's BatteryCondition.Assess. `confirmed` = same state seen in two readings in a row.
    static func assess(percent: Double, onAC: Bool, charging: Bool, full: Bool, voltage: Double?, nominal: Double?, confirmed: Bool) -> BatteryAssessment {
        let vLow = isVoltageLow(voltage: voltage, nominal: nominal)
        if charging { return BatteryAssessment(verdict: .charging, severity: .ok, voltageLow: vLow, healthTrusted: !vLow) }
        if !onAC {
            if percent <= 10 {
                return BatteryAssessment(verdict: .onBatteryLow, severity: percent <= stuckBelowPercent ? .critical : .warning, voltageLow: vLow, healthTrusted: true)
            }
            return BatteryAssessment(verdict: .onBattery, severity: .ok, voltageLow: vLow, healthTrusted: true)
        }
        if percent <= stuckBelowPercent && !full {
            if confirmed || vLow { return BatteryAssessment(verdict: .notCharging, severity: .critical, voltageLow: vLow, healthTrusted: false) }
            return BatteryAssessment(verdict: .pluggedIdle, severity: .ok, voltageLow: vLow, healthTrusted: true)
        }
        if full || percent >= fullFromPercent { return BatteryAssessment(verdict: .full, severity: .ok, voltageLow: vLow, healthTrusted: !vLow) }
        return BatteryAssessment(verdict: .pluggedIdle, severity: .ok, voltageLow: vLow, healthTrusted: !vLow)
    }

    static func assess(_ b: BatteryInfo, confirmed: Bool) -> BatteryAssessment {
        assess(percent: b.percent, onAC: b.externalConnected, charging: b.isCharging, full: b.fullyCharged,
               voltage: b.voltage, nominal: b.nominalVoltage, confirmed: confirmed)
    }

    /// Schema signature: one-word state of core's BatteryState.
    static func state(_ b: BatteryState) -> (severity: Severity, headline: String) {
        let a = assess(percent: b.percent, onAC: b.externalConnected, charging: b.isCharging, full: b.fullyCharged,
                       voltage: b.voltage, nominal: nil, confirmed: true)
        return (a.severity, headline(a.verdict))
    }

    static func headline(_ v: BatteryVerdictKind) -> String {
        switch v {
        case .charging: return L.s("power.batt.state.charging", "Charging")
        case .full: return L.s("power.batt.state.full", "Fully charged")
        case .pluggedIdle: return L.s("power.batt.state.pluggedIdle", "Plugged in, not charging")
        case .notCharging: return L.s("power.batt.state.notCharging", "Not charging")
        case .onBattery: return L.s("power.batt.state.onBattery", "On battery")
        case .onBatteryLow: return L.s("power.batt.state.low", "Battery low")
        }
    }

    /// Plain explanation under the headline (nil when the headline says it all).
    static func explanation(_ a: BatteryAssessment, battery b: BatteryInfo) -> String? {
        if a.voltageLow {
            return L.s("power.batt.why.voltageLow", "The battery voltage is far below normal: it is deeply discharged or faulty. Check the charger and connector first; if it stays like this, have the battery checked.")
        }
        switch a.verdict {
        case .notCharging:
            return L.s("power.batt.why.notCharging", "It shows {0} while plugged in and takes no charge. Check the charger and connector first; if it stays like this, the battery may be faulty.", Format.percent(b.percent))
        case .pluggedIdle:
            if b.percent >= 75 && b.percent <= 85 {
                return L.s("power.batt.why.limit", "macOS is holding the charge around 80 % to make the battery last longer (Optimized Battery Charging or a charge limit). It finishes charging when you are likely to need it.")
            }
            if let r = b.notChargingReason, r != 0 {
                return L.s("power.batt.why.paused", "macOS paused charging, usually because the battery is warm or charge management is active. It resumes by itself.")
            }
            if let w = b.adapterWatts, w > 0, w < 30 {
                return L.s("power.batt.why.weakAdapter", "The power adapter ({0} W) is too weak to charge while the Mac is busy.", w)
            }
            return L.s("power.batt.why.idle", "The power adapter is running the Mac; the battery is not being charged right now. This is normal near a full charge.")
        case .onBatteryLow:
            return L.s("power.batt.why.low", "Connect the power adapter soon. macOS will put the Mac to sleep before the battery is empty.")
        default:
            return nil
        }
    }

    /// Health verdict (schema signature). Thresholds from SMD Win: ≥ 80 % good, ≥ 60 % worn, below that replace soon.
    static func health(maxCapacityPercent: Double?, cycles: Int?, designCycles: Int?, condition: String?, temperatureC: Double?) -> (severity: Severity, headline: String, reasons: [Problem]) {
        var reasons: [Problem] = []
        let service = condition.map { c -> Bool in
            let l = c.lowercased(); return l.contains("service") || l.contains("replace") || l == "poor" || l == "check battery"
        } ?? false
        if service {
            reasons.append(Problem(id: "power.health.service", severity: .warning,
                                   title: L.s("power.health.serviceTitle", "macOS recommends a battery service"),
                                   explanation: L.s("power.health.serviceText", "The battery holds much less charge than when new or reports a fault. An Apple Store or authorised service provider can test and replace it."),
                                   actionTitle: L.s("power.openBatterySettings", "Open Battery settings"), action: .url(SettingsPane.battery)))
        }
        if let cap = maxCapacityPercent {
            if cap < 60 {
                reasons.append(Problem(id: "power.health.capacityLow", severity: .critical,
                                       title: L.s("power.health.capLowTitle", "The battery holds only {0} of its original charge", Format.percent(cap)),
                                       explanation: L.s("power.health.capLowText", "Runtime is much shorter than when new. Plan a battery replacement.")))
            } else if cap < 80 {
                reasons.append(Problem(id: "power.health.capacityWorn", severity: .warning,
                                       title: L.s("power.health.capWornTitle", "The battery is worn: {0} of its original charge", Format.percent(cap)),
                                       explanation: L.s("power.health.capWornText", "Below 80 % batteries are considered worn. It still works, with shorter runtime.")))
            }
        }
        if let c = cycles, let d = designCycles, d > 0 {
            if c >= d {
                reasons.append(Problem(id: "power.health.cycles", severity: .warning,
                                       title: L.s("power.health.cyclesTitle", "{0} charge cycles: past the design limit of {1}", c, d),
                                       explanation: L.s("power.health.cyclesText", "The battery may keep working, but capacity drops faster from here.")))
            } else if Double(c) >= Double(d) * 0.9 {
                reasons.append(Problem(id: "power.health.cyclesNear", severity: .info,
                                       title: L.s("power.health.cyclesNearTitle", "{0} of {1} design charge cycles used", c, d),
                                       explanation: L.s("power.health.cyclesNearText", "The battery is close to the end of its design life.")))
            }
        }
        if let t = temperatureC, t >= 45 {
            reasons.append(Problem(id: "power.health.hot", severity: .warning,
                                   title: L.s("power.health.hotTitle", "The battery is hot: {0}", Format.temperature(t)),
                                   explanation: L.s("power.health.hotText", "Heat wears batteries faster. Keep the Mac on a hard surface and out of the sun.")))
        }
        let sev = Severity.worst(reasons.map(\.severity))
        let headline: String
        if service { headline = L.s("power.health.word.service", "Service recommended") }
        else if let cap = maxCapacityPercent {
            headline = cap >= 80 ? L.s("power.health.word.good", "Good") : cap >= 60 ? L.s("power.health.word.worn", "Worn") : L.s("power.health.word.replace", "Replace soon")
        } else { headline = L.s("power.health.word.unknown", "Health cannot be worked out") }
        return (reasons.isEmpty ? (maxCapacityPercent == nil && condition == nil ? .notTested : .ok) : sev, headline, reasons)
    }

    /// Hours of runtime at `watts` from `percent` of a `fullChargeWh` battery (nil when not computable).
    static func runtimeEstimate(percent: Double, watts: Double, fullChargeWh: Double) -> TimeInterval? {
        let w = abs(watts)
        guard w > 0.3, fullChargeWh > 0, percent > 0 else { return nil }
        return fullChargeWh * min(percent, 100) / 100 / w * 3600
    }
}

/// Monthly energy cost (pure).
enum EnergyCost {
    static func kWhPerMonth(watts: Double, hoursPerDay: Double) -> Double { max(0, watts) * max(0, hoursPerDay) * 30 / 1000 }
    static func monthly(watts: Double, hoursPerDay: Double, pricePerKWh: Double) -> Double {
        kWhPerMonth(watts: watts, hoursPerDay: hoursPerDay) * max(0, pricePerKWh)
    }
}
