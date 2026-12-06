import Foundation
import CheckupCore

/// What a Fix button does.
enum PowerFix: Equatable, Sendable {
    case pmset([PmsetChange])
    case quitApp(pid: Int32, name: String)
    case cancelSchedule(ScheduledEvent)
    case restart
    case openURL(String)

    /// A fix that only changes revertible settings (used by "Fix all safe").
    var isSafe: Bool { if case .pmset = self { return true }; return false }
}

struct PowerFinding: Identifiable, Equatable, Sendable {
    var id: String
    var severity: Severity
    var title: String
    var explanation: String
    var fix: PowerFix?
    var fixTitle: String?
}

/// Everything PowerCheck looks at beyond the schema's four inputs (all optional).
struct PowerCheckContext: Sendable {
    var isLaptop: Bool = MachineInfo.current.isLaptop
    var uptime: TimeInterval = MachineInfo.current.uptime
    var schedule: [ScheduledEvent] = []
    var condition: String? = nil
    var recommendedAdapterWatts: Int? = nil
    var now: Date = Date()
    var hidden: Set<String> = []
}

enum PowerCheck {
    /// Long-held assertion threshold.
    static let longHold: Double = 3600
    static let restartDays = 14
    static let darkWakesPerNight = 30

    /// Processes that hold assertions for macOS itself; reported, but never offered for quitting.
    static let systemProcesses: Set<String> = ["powerd", "WindowServer", "coreaudiod", "kernel_task", "mds", "mds_stores", "backupd",
                                                "softwareupdated", "bluetoothd", "sharingd", "useractivityd", "apsd", "airportd", "hidd",
                                                "UserEventAgent", "launchd", "loginwindow", "dasd", "cloudd", "nsurlsessiond", "PowerUIAgent"]

    static func evaluate(settings: PowerSettings, assertions: [PowerAssertion], battery: BatteryState?, events: [PowerEvent]) -> [PowerFinding] {
        evaluate(settings: settings, assertions: assertions, battery: battery, events: events, context: PowerCheckContext())
    }

    static func evaluate(settings: PowerSettings, assertions: [PowerAssertion], battery: BatteryState?, events: [PowerEvent], context c: PowerCheckContext) -> [PowerFinding] {
        var f: [PowerFinding] = []

        // 1. Apps that keep the Mac awake for a long time.
        for a in assertions where (a.category == .sleep || a.category == .screen) && !a.isRoutineSystem && !c.hidden.contains(a.hideKey) {
            guard let age = a.ageSeconds, age >= longHold else { continue }
            let system = systemProcesses.contains(a.process)
            let name = AppNaming.friendly(a.process)
            f.append(PowerFinding(id: "awake-\(a.id)", severity: system ? .info : .warning,
                                  title: L.s("power.check.keepsAwake", "{0} keeps the Mac awake", name),
                                  explanation: L.s("power.check.keepsAwakeText", "It has stopped sleep for {0} (\"{1}\"). While it does, the Mac does not go to sleep on its own.", Format.duration(age), a.name),
                                  fix: system ? nil : .quitApp(pid: a.pid, name: name),
                                  fixTitle: system ? nil : L.s("power.action.quit", "Quit app")))
            if f.filter({ $0.id.hasPrefix("awake-") }).count >= 3 { break }
        }

        // 2. Third-party scheduled wakes.
        for e in c.schedule where !e.repeating && !e.isSystem && e.type.contains("wake") {
            f.append(PowerFinding(id: "sched-\(e.id)", severity: .info,
                                  title: L.s("power.check.wakes", "{0} can turn the Mac on", e.owner ?? e.type),
                                  explanation: L.s("power.check.wakesText", "A scheduled event wakes the Mac from sleep at {0}.", e.date.map { Format.date($0, time: true) } ?? e.text),
                                  fix: .cancelSchedule(e), fixTitle: L.s("power.action.cancelWake", "Cancel")))
        }

        // 3/4. Never sleeps.
        let acSleep = settings[.ac]?["sleep"].flatMap(Int.init)
        let battSleep = settings[.battery]?["sleep"].flatMap(Int.init)
        if acSleep == 0 {
            f.append(PowerFinding(id: "never-ac", severity: .info,
                                  title: c.isLaptop ? L.s("power.check.neverAC", "The Mac never sleeps on the power adapter") : L.s("power.check.neverDesk", "The Mac never sleeps"),
                                  explanation: L.s("power.check.neverACText", "Fine if it should always stay on. Otherwise 1 hour of sleep saves energy."),
                                  fix: .pmset([PmsetChange(source: .ac, key: "sleep", value: "60")]), fixTitle: L.s("power.action.set1h", "Set 1 hour")))
        }
        if c.isLaptop && battSleep == 0 {
            f.append(PowerFinding(id: "never-batt", severity: .warning,
                                  title: L.s("power.check.neverBatt", "The Mac never sleeps on battery"),
                                  explanation: L.s("power.check.neverBattText", "Left on, the battery runs down completely."),
                                  fix: .pmset([PmsetChange(source: .battery, key: "sleep", value: "15")]), fixTitle: L.s("power.action.set15", "Set 15 min")))
        }

        // 5. High Power Mode on battery.
        if c.isLaptop, settings[.battery]?["powermode"] == "2" {
            f.append(PowerFinding(id: "high-batt", severity: .info,
                                  title: L.s("power.check.highBatt", "High Power Mode is on while on battery"),
                                  explanation: L.s("power.check.highBattText", "It keeps the chip at full speed: more heat, fan noise and a shorter battery life."),
                                  fix: .pmset([PmsetChange(source: .battery, key: "powermode", value: "0")]), fixTitle: L.s("power.action.setAuto", "Set Automatic")))
        }

        // 6. Long uptime.
        let days = Int(c.uptime / 86400)
        if days >= restartDays {
            f.append(PowerFinding(id: "restart", severity: .info,
                                  title: L.s("power.check.noRestart", "The Mac has not restarted for {0} days", days),
                                  explanation: L.s("power.check.noRestartText", "A restart now and then installs pending updates, frees memory and clears stuck background tasks."),
                                  fix: .restart, fixTitle: L.s("power.action.restart", "Restart now")))
        }

        // 7. Network wake on battery.
        if c.isLaptop, settings[.battery]?["womp"] == "1" {
            f.append(PowerFinding(id: "womp-batt", severity: .info,
                                  title: L.s("power.check.wompBatt", "Network access can wake the Mac on battery"),
                                  explanation: L.s("power.check.wompBattText", "Network traffic can then wake it at random times and use battery."),
                                  fix: .pmset([PmsetChange(source: .battery, key: "womp", value: "0")]), fixTitle: L.s("power.action.turnOff", "Turn off")))
        }

        // 8. Frequent dark wakes overnight.
        if let (count, cause) = nightDarkWakes(events, now: c.now), count >= darkWakesPerNight {
            f.append(PowerFinding(id: "darkwakes", severity: .info,
                                  title: L.s("power.check.darkWakes", "The Mac woke {0} times last night without turning on the screen", count),
                                  explanation: L.s("power.check.darkWakesText", "Most were caused by: {0}. Short maintenance wakes are normal; very many use battery.", WakeCause.describe(cause)),
                                  fix: settings[.battery]?["powernap"] == "1" && c.isLaptop ? .pmset([PmsetChange(source: .battery, key: "powernap", value: "0")]) : nil,
                                  fixTitle: settings[.battery]?["powernap"] == "1" && c.isLaptop ? L.s("power.action.napOff", "Turn off Power Nap on battery") : nil))
        }

        // 9. Small adapter.
        if let b = battery, b.externalConnected, let w = b.adapterWatts, w > 0, let rec = c.recommendedAdapterWatts, Double(w) < Double(rec) * 0.5 {
            f.append(PowerFinding(id: "adapter", severity: .info,
                                  title: L.s("power.check.adapter", "The power adapter ({0} W) is small for this Mac", w),
                                  explanation: L.s("power.check.adapterText", "This Mac came with about {0} W. With a smaller adapter it charges slowly and can drain while busy.", rec),
                                  fix: nil, fixTitle: nil))
        }

        // 10. Battery service.
        if let cond = c.condition?.lowercased(), cond.contains("service") || cond.contains("replace") {
            f.append(PowerFinding(id: "service", severity: .warning,
                                  title: L.s("power.health.serviceTitle", "macOS recommends a battery service"),
                                  explanation: L.s("power.health.serviceText", "The battery holds much less charge than when new or reports a fault. An Apple Store or authorised service provider can test and replace it."),
                                  fix: .openURL(SettingsPane.battery), fixTitle: L.s("power.openBatterySettings", "Open Battery settings")))
        }

        // OK lines.
        if !f.contains(where: { $0.severity >= .warning }) {
            f.append(PowerFinding(id: "ok-sleep", severity: .ok, title: L.s("power.check.okSleep", "Nothing stops the Mac from sleeping"),
                                  explanation: L.s("power.check.okSleepText", "No app keeps it awake for long right now."), fix: nil, fixTitle: nil))
        }
        if !f.contains(where: { $0.id == "high-batt" }) {
            f.append(PowerFinding(id: "ok-mode", severity: .ok, title: L.s("power.check.okMode", "Energy settings are normal"),
                                  explanation: L.s("power.check.okModeText", "The chip slows down when idle and speeds up when needed."), fix: nil, fixTitle: nil))
        }
        return f.sorted { $0.severity > $1.severity }
    }

    /// Dark wakes between 22:00 yesterday and 07:00 today (or the last 9 night hours before `now`), with the most common cause.
    static func nightDarkWakes(_ events: [PowerEvent], now: Date, calendar: Calendar = .current) -> (Int, String)? {
        let today7 = calendar.date(bySettingHour: 7, minute: 0, second: 0, of: now) ?? now
        let end = now < today7 ? now : today7
        let start = calendar.date(byAdding: .hour, value: -9, to: end) ?? end
        let wakes = events.filter { $0.kind == .darkWake && $0.date >= start && $0.date <= end }
        guard !wakes.isEmpty else { return nil }
        var counts: [String: Int] = [:]
        for w in wakes { counts[WakeCause.classify(w.detail).rawValue, default: 0] += 1 }
        let top = counts.max { $0.value < $1.value }?.key ?? WakeCause.other.rawValue
        return (wakes.count, top)
    }

    /// Summary line for the Power Check window.
    static func summary(_ findings: [PowerFinding]) -> String {
        let warn = findings.filter { $0.severity >= .warning }.count
        let info = findings.filter { $0.severity == .info }.count
        if warn == 0 && info == 0 { return L.s("power.check.allFine", "Everything looks fine.") }
        return L.s("power.check.summary", "{0} to look at, {1} suggestion(s), the rest is fine.", warn, info)
    }

    /// Adapter wattage that ships with the model (rough, by marketing name).
    static func recommendedAdapterWatts(marketingName: String?, model: String) -> Int? {
        guard let n = marketingName?.lowercased() else { return nil }
        if n.contains("macbook air") { return n.contains("15") ? 35 : 30 }
        if n.contains("macbook pro") { return n.contains("16") ? 140 : 70 }
        return nil
    }
}

/// Decoded wake reasons ("lid", "pwrbtn", "rtc", "wifibt"…), from fixed English tokens of the power log.
enum WakeCause: String, CaseIterable, Sendable {
    case lid, powerButton, userInput, scheduled, network, bluetooth, notification, usb, power, other

    static func classify(_ raw: String) -> WakeCause {
        let r = raw.lowercased()
        if r.contains("lid") { return .lid }
        if r.contains("pwrbtn") || r.contains("power button") { return .powerButton }
        if r.contains("multi-touch") || r.contains("keyboard") || r.contains("useractivity") || r.contains("hid") || r.contains("trackpad") { return .userInput }
        if r.contains("notification") { return .notification }
        if r.contains("wifibt") || r.contains("bluetooth") { return .bluetooth }
        if r.contains("rtc") || r.contains("sleepservice") || r.contains("maintenance") || r.contains("spmi") { return .scheduled }
        if r.contains("arpt") || r.contains("wlan") || r.contains("en0") || r.contains("network") || r.contains("magic") { return .network }
        if r.contains("usb") || r.contains("xhc") { return .usb }
        if r.contains("acattach") || r.contains("adapter") || r.contains("ac ") { return .power }
        return .other
    }

    var text: String {
        switch self {
        case .lid: return L.s("power.wake.lid", "lid opened")
        case .powerButton: return L.s("power.wake.button", "power button")
        case .userInput: return L.s("power.wake.input", "keyboard or trackpad")
        case .scheduled: return L.s("power.wake.scheduled", "scheduled maintenance")
        case .network: return L.s("power.wake.network", "network")
        case .bluetooth: return L.s("power.wake.bluetooth", "Wi-Fi or Bluetooth")
        case .notification: return L.s("power.wake.notification", "a notification")
        case .usb: return L.s("power.wake.usb", "USB device")
        case .power: return L.s("power.wake.power", "power adapter connected")
        case .other: return L.s("power.wake.other", "another reason")
        }
    }

    static func describe(_ rawOrCase: String) -> String {
        (WakeCause(rawValue: rawOrCase) ?? classify(rawOrCase)).text
    }
}

/// Friendly display names for process names.
enum AppNaming {
    static func friendly(_ process: String) -> String {
        switch process {
        case "powerd": return L.s("power.name.powerd", "macOS power management")
        case "coreaudiod": return L.s("power.name.coreaudiod", "Audio (coreaudiod)")
        case "WindowServer": return L.s("power.name.windowserver", "Display server")
        case "mds", "mds_stores": return "Spotlight"
        case "backupd": return "Time Machine"
        case "softwareupdated": return L.s("power.name.softwareupdate", "Software Update")
        case "bluetoothd": return "Bluetooth"
        case "sharingd": return L.s("power.name.sharingd", "AirDrop and sharing")
        case "caffeinate": return L.s("power.name.caffeinate", "caffeinate (Terminal)")
        default: return process
        }
    }
}
