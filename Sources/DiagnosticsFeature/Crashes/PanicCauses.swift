import Foundation
import CheckupCore

/// Likely cause of a kernel panic, as guidance (not a certain diagnosis). Texts are translated when
/// the value is built, so build it at render time (never store it).
public struct PanicCause: Equatable {
    public var id: String
    public var severity: Severity
    public var area: String
    public var title: String
    public var explanation: String
    public var advice: [String]
    public var page: PageID?
    public var pageTarget: String?
}

public enum PanicCauses {
    /// Rule ids in evaluation order (used by tests and the pattern line).
    public static let ruleOrder = ["manual", "kext", "watchdog-graphics", "watchdog", "sleep-wake", "storage", "sep",
                                   "graphics", "hardware", "peripherals", "system-files", "memory", "unknown"]

    /// Pure: decides the rule id from the parsed panic.
    public static func ruleID(_ info: PanicInfo) -> String {
        let text = info.panicString
        let reason = info.reason
        func has(_ needles: [String], in hay: String) -> Bool {
            needles.contains { hay.range(of: $0, options: .caseInsensitive) != nil }
        }
        if has(["NMI", "DebugNow", "user requested", "Debugger triggered", "requested by user", "panic triggered by"], in: reason) { return "manual" }
        if !info.thirdPartyKexts.isEmpty { return "kext" }
        if has(["watchdog timeout"], in: reason) {
            return has(["WindowServer"], in: reason) ? "watchdog-graphics" : "watchdog"
        }
        if has(["Sleep transition timed out", "Wake transition timed out", "sleep wake", "SleepWake", "wake failure"], in: text) { return "sleep-wake" }
        if has(["AppleNVMe", "nvme", "NAND", "apfs", "AppleANS"], in: reason) { return "storage" }
        if has(["SEP Panic", "AppleSEPManager", "SEP ROM", "sep panic"], in: text) { return "sep" }
        if has(["DCP PANIC", "AGX", "IOGPU", "AppleDCP", "GPU Panic"], in: text) { return "graphics" }
        if has(["thermal", "SMC", "async abort", "SError", "CATERR", "AppleT8", "AppleT6", "overtemp", "power fault"], in: reason) { return "hardware" }
        if has(["AppleThunderbolt", "IOUSBHost", "AppleTCON", "AppleUSB", "IOThunderbolt", "AppleHPM"], in: text) || text.contains("ATC") { return "peripherals" }
        if has(["initproc exited", "Unsupported", "launchd exited", "no launchd"], in: reason) { return "system-files" }
        if has(["Data Abort", "data abort", "zone", "memory", "Kernel data abort", "page fault"], in: reason) { return "memory" }
        return "unknown"
    }

    public static func likelyCause(_ info: PanicInfo) -> PanicCause {
        let id = ruleID(info)
        let kext = info.thirdPartyKexts.first?.bundleID ?? ""
        let task = info.panickedTask ?? ""
        switch id {
        case "manual":
            return PanicCause(id: id, severity: .info, area: L.s("diag.cause.area.manual", "Started on purpose"),
                              title: L.s("diag.cause.manual.title", "Panic started on purpose"),
                              explanation: L.s("diag.cause.manual.text", "This panic was triggered deliberately (a key combination, a debugger or a test tool). It is not a sign of a fault."),
                              advice: [L.s("diag.cause.manual.s1", "Nothing to do unless you did not start it yourself.")], page: nil)
        case "kext":
            return PanicCause(id: id, severity: .critical, area: L.s("diag.cause.area.kext", "Third-party extension"),
                              title: L.s("diag.cause.kext.title", "A third-party extension ({0}) was involved", kext),
                              explanation: L.s("diag.cause.kext.text", "The kernel stopped while running code from an extension that is not part of macOS. Outdated or incompatible extensions are the most common cause of panics on a Mac."),
                              advice: [L.s("diag.cause.kext.s1", "Update the app that installed {0}, or remove it if you no longer need it.", kext),
                                       L.s("diag.cause.kext.s2", "Check the vendor's website for a version made for your macOS release."),
                                       L.s("diag.cause.kext.s3", "If panics continue after removing it, run Apple Diagnostics.")],
                              page: .extensions, pageTarget: nil)
        case "watchdog-graphics":
            return PanicCause(id: id, severity: .critical, area: L.s("diag.cause.area.graphics", "Graphics and displays"),
                              title: L.s("diag.cause.watchdogGraphics.title", "The screen system stopped responding"),
                              explanation: L.s("diag.cause.watchdogGraphics.text", "WindowServer, which draws everything on screen, stopped answering for minutes, so macOS restarted the Mac. External monitors, docks and graphics-heavy apps are frequent triggers."),
                              advice: [L.s("diag.cause.watchdogGraphics.s1", "Unplug external displays and docks for a few days to see if the panics stop."),
                                       L.s("diag.cause.watchdogGraphics.s2", "Update macOS and the apps you were using at the time."),
                                       L.s("diag.cause.watchdogGraphics.s3", "Check the Crashes page for graphics restarts around the same time.")],
                              page: .systemInfo, pageTarget: nil)
        case "watchdog":
            return PanicCause(id: id, severity: .warning, area: L.s("diag.cause.area.software", "System software"),
                              title: L.s("diag.cause.watchdog.title", "A system service stopped responding ({0})", task.isEmpty ? "watchdog" : task),
                              explanation: L.s("diag.cause.watchdog.text", "A background service did not check in for a long time, so the watchdog restarted the Mac. This usually points to a software hang, sometimes to a slow or failing disk."),
                              advice: [L.s("diag.cause.watchdog.s1", "Install macOS updates."),
                                       L.s("diag.cause.watchdog.s2", "Check background items for third-party services you do not need."),
                                       L.s("diag.cause.watchdog.s3", "Check the disk's health on the Storage page.")],
                              page: .backgroundItems, pageTarget: nil)
        case "sleep-wake":
            return PanicCause(id: id, severity: .warning, area: L.s("diag.cause.area.power", "Sleep and power"),
                              title: L.s("diag.cause.sleep.title", "Sleep or wake did not finish in time"),
                              explanation: L.s("diag.cause.sleep.text", "Going to sleep or waking up took too long, usually because a connected device or a driver did not respond."),
                              advice: [L.s("diag.cause.sleep.s1", "Disconnect USB and Thunderbolt devices before sleep for a few days."),
                                       L.s("diag.cause.sleep.s2", "Check what wakes the Mac on the Power page."),
                                       L.s("diag.cause.sleep.s3", "Install macOS updates.")],
                              page: .power, pageTarget: "sleep")
        case "storage":
            return PanicCause(id: id, severity: .critical, area: L.s("diag.cause.area.storage", "Storage"),
                              title: L.s("diag.cause.storage.title", "The internal storage stopped responding"),
                              explanation: L.s("diag.cause.storage.text", "The panic happened in the storage driver or file system. This can be a software problem, a very full disk, or a failing drive."),
                              advice: [L.s("diag.cause.storage.s1", "Back up now with Time Machine."),
                                       L.s("diag.cause.storage.s2", "Check the drive's health and free space on the Storage page."),
                                       L.s("diag.cause.storage.s3", "Run First Aid on the startup disk from the Tools page.")],
                              page: .storage, pageTarget: "smart")
        case "sep":
            return PanicCause(id: id, severity: .critical, area: L.s("diag.cause.area.security", "Security chip"),
                              title: L.s("diag.cause.sep.title", "The Secure Enclave reported a fault"),
                              explanation: L.s("diag.cause.sep.text", "The Secure Enclave handles Touch ID, passwords and encryption. A panic there is usually fixed by a macOS update; if it repeats it can be a hardware fault."),
                              advice: [L.s("diag.cause.sep.s1", "Install macOS updates."),
                                       L.s("diag.cause.sep.s2", "If it happens again, contact Apple Support or an authorised service provider.")], page: nil)
        case "graphics":
            return PanicCause(id: id, severity: .critical, area: L.s("diag.cause.area.graphics", "Graphics and displays"),
                              title: L.s("diag.cause.graphics.title", "The graphics or display controller failed"),
                              explanation: L.s("diag.cause.graphics.text", "The panic came from the GPU or the display controller. External monitors, adapters and docks are common triggers."),
                              advice: [L.s("diag.cause.graphics.s1", "Try another cable or adapter for external displays, or none for a while."),
                                       L.s("diag.cause.graphics.s2", "Install macOS updates."),
                                       L.s("diag.cause.graphics.s3", "Run a GPU stress test on the Temp & Stress page.")],
                              page: .thermal, pageTarget: "stress")
        case "hardware":
            return PanicCause(id: id, severity: .critical, area: L.s("diag.cause.area.hardware", "Hardware"),
                              title: L.s("diag.cause.hardware.title", "A hardware error was reported"),
                              explanation: L.s("diag.cause.hardware.text", "The chip or the power and temperature controller reported an error. Heat, power problems or a hardware fault can cause this."),
                              advice: [L.s("diag.cause.hardware.s1", "Check temperatures and run a short stress test on the Temp & Stress page."),
                                       L.s("diag.cause.hardware.s2", "Run Apple Diagnostics (see Tools > Tests & reports)."),
                                       L.s("diag.cause.hardware.s3", "If panics repeat, contact Apple Support.")],
                              page: .thermal, pageTarget: "sensors")
        case "peripherals":
            return PanicCause(id: id, severity: .warning, area: L.s("diag.cause.area.peripherals", "Connected devices"),
                              title: L.s("diag.cause.peripherals.title", "A USB-C or Thunderbolt device was involved"),
                              explanation: L.s("diag.cause.peripherals.text", "The panic happened in the code that handles USB-C, Thunderbolt or a dock."),
                              advice: [L.s("diag.cause.peripherals.s1", "Unplug docks and hubs, then reconnect devices one at a time over several days."),
                                       L.s("diag.cause.peripherals.s2", "Update the dock's firmware if the maker offers one."),
                                       L.s("diag.cause.peripherals.s3", "Try another port or cable.")],
                              page: .extensions, pageTarget: nil)
        case "system-files":
            return PanicCause(id: id, severity: .critical, area: L.s("diag.cause.area.systemFiles", "System files"),
                              title: L.s("diag.cause.systemFiles.title", "macOS could not start its first process"),
                              explanation: L.s("diag.cause.systemFiles.text", "The core startup process of macOS ended. This usually means damaged system files or an incompatible change to the system."),
                              advice: [L.s("diag.cause.systemFiles.s1", "Check system integrity on the Tools page."),
                                       L.s("diag.cause.systemFiles.s2", "Reinstall macOS from Recovery; your files are kept.")],
                              page: .tools, pageTarget: "repair")
        case "memory":
            return PanicCause(id: id, severity: .warning, area: L.s("diag.cause.area.memory", "Kernel or memory"),
                              title: L.s("diag.cause.memory.title", "The kernel read memory it should not have"),
                              explanation: L.s("diag.cause.memory.text", "No third-party extension was named. This is usually a bug in macOS itself; repeated cases can point to faulty memory."),
                              advice: [L.s("diag.cause.memory.s1", "Install macOS updates."),
                                       L.s("diag.cause.memory.s2", "If it repeats, run the memory test on the Memory page and Apple Diagnostics.")],
                              page: .memory, pageTarget: "test")
        default:
            return PanicCause(id: "unknown", severity: .warning, area: L.s("diag.cause.area.unknown", "Unknown"),
                              title: L.s("diag.cause.unknown.title", "The cause is not clear from the report"),
                              explanation: L.s("diag.cause.unknown.text", "The report does not match a known pattern. One panic on its own is rarely a concern; several in a short time are."),
                              advice: [L.s("diag.cause.unknown.s1", "Install macOS and app updates."),
                                       L.s("diag.cause.unknown.s2", "Note what you were doing when it happened."),
                                       L.s("diag.cause.unknown.s3", "If panics repeat, run Apple Diagnostics and contact Apple Support with the report.")], page: nil)
        }
    }

    /// Pattern line across several panics (pure: returns nil for fewer than 2).
    public enum Pattern: Equatable { case sameKext(String, Int, Int), sameArea(String, Int, Int), mixed(Int) }

    public static func pattern(_ infos: [PanicInfo]) -> Pattern? {
        guard infos.count >= 2 else { return nil }
        let m = infos.count
        var kextCounts: [String: Int] = [:]
        for i in infos { for k in Set(i.thirdPartyKexts.map(\.bundleID)) { kextCounts[k, default: 0] += 1 } }
        if let top = kextCounts.max(by: { $0.value < $1.value }), top.value * 2 > m || (top.value >= 2 && top.value == m) {
            return .sameKext(top.key, top.value, m)
        }
        var areaCounts: [String: Int] = [:]
        for i in infos { areaCounts[ruleID(i), default: 0] += 1 }
        if let top = areaCounts.max(by: { $0.value < $1.value }), top.value * 2 > m, top.key != "unknown" {
            return .sameArea(top.key, top.value, m)
        }
        return .mixed(m)
    }
}
