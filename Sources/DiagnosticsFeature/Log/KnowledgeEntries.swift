import Foundation
import CheckupCore

/// The macOS knowledge base. Ordered from specific to general: the first match wins.
///
/// Where the patterns come from (kept here rather than in a separate file, because SwiftPM would warn
/// about an undeclared non-source file in this target):
/// - Message texts seen in `log show --style ndjson` on macOS 14–27 (Apple silicon): kernel panic lines,
///   `memorystatus`/jetsam kills, `thermalmonitord` pressure levels, `powerd` sleep/wake and DarkWake lines,
///   "Previous shutdown cause", launchd "Service only ran for" / "exited with abnormal code", `ReportCrash`.
/// - Apple Platform Security and Platform Deployment guides: SEP, Gatekeeper/`syspolicyd`, XProtect,
///   AMFI code-signature messages, TCC and sandbox denials (routine noise unless an app misbehaves).
/// - man pages and tool output: `fsck_apfs`, `diskarbitrationd`, `backupd` (Time Machine), `mds` (Spotlight),
///   `mDNSResponder`, `cupsd`, `softwareupdated`.
/// - SMD Win's Windows knowledge base (Services/EventKnowledge.cs) for the grouping of serious / watch /
///   routine and the plain-language style of the texts in `diag.kb.<id>.*`.
enum KnowledgeEntries {
    enum Level { case serious, watch, routine }

    static func e(_ id: String, _ level: Level, page: PageID? = nil, target: String? = nil, _ rule: KBRule) -> KnowledgeEntry {
        let sev: Severity = level == .serious ? .critical : level == .watch ? .warning : .ok
        return KnowledgeEntry(id: id, match: rule.matches, severity: sev, harmless: level == .routine, page: page, pageTarget: target)
    }

    static let wifiProcs = ["airportd", "wifid", "WiFiAgent", "wifip2pd", "wifianalyticsd", "wifivelocityd"]
    static let spotlightProcs = ["mds", "mds_stores", "mdworker", "mdworker_shared", "mdsync", "corespotlightd", "Spotlight"]

    static let all: [KnowledgeEntry] = [
        // Serious
        e("kernel-panic", .serious, page: .crashes, KBRule(any: ["panic(cpu", "kernel panic", "paniclog", "panic medic"])),
        e("disk-io-error", .serious, page: .storage, target: "smart", KBRule(any: ["I/O error", "media error", "unrecoverable read", "medium error", "IOBlockStorageDriver: error"])),
        e("nvme-error", .serious, page: .storage, target: "smart", KBRule(all: [["AppleNVMe", "nvme", "AppleANS"], ["timeout", "abort", "error", "fail", "reset"]])),
        e("apfs-corruption", .serious, page: .storage, target: "smart", KBRule(all: [["apfs", "nx_"], ["corrupt", "checksum", "inconsisten", "invalid", "fsck"]])),
        e("smart-failing", .serious, page: .storage, target: "smart", KBRule(all: [["SMART"], ["failing", "fail", "threshold"]])),
        e("memory-ecc", .serious, page: .memory, target: "test", KBRule(any: ["ECC error", "memory error", "uncorrectable", "DRAM error"])),
        e("windowserver-watchdog", .serious, page: .crashes, KBRule(process: ["WindowServer"], any: ["watchdog", "hang", "timed out", "not responding"])),
        e("watchdog-timeout", .serious, page: .crashes, KBRule(any: ["watchdog timeout", "no successful checkins", "watchdogd"])),
        e("gpu-restart", .serious, page: .crashes, KBRule(all: [["GPU", "AGX", "IOGPU"], ["restart", "hang", "reset", "timeout", "fault"]], exclude: ["Sandbox"])),
        e("sep-fault", .serious, KBRule(all: [["SEP ", "AppleSEPManager", "Secure Enclave"], ["panic", "fail", "fault"]])),
        e("thermal-trap", .serious, page: .thermal, target: "sensors", KBRule(any: ["thermal trap", "overtemp", "thermal shutdown", "emergency shutdown"])),
        e("usb-overcurrent", .serious, page: .extensions, KBRule(any: ["over-current", "overcurrent", "over current"])),
        e("gatekeeper-block", .serious, page: .applications, KBRule(process: ["syspolicyd"], any: ["blocked", "rejected", "not notarized", "malware", "revoked"])),
        e("xprotect-detection", .serious, page: .applications, KBRule(process: ["XProtect", "XprotectService", "XProtectRemediator", "XProtectPluginService", "MRT"], subsystem: ["com.apple.XProtect"], any: ["detect", "malware", "remediat", "found"])),
        // Watch
        e("shutdown-cause", .watch, page: .power, target: "history", KBRule(any: ["Previous shutdown cause"])),
        e("battery-fault", .watch, page: .power, target: "battery", KBRule(all: [["battery", "AppleSmartBattery"], ["permanent failure", "fail", "fault", "service"]])),
        e("jetsam", .watch, page: .memory, KBRule(any: ["memorystatus", "jetsam", "killing_top_process", "kill_idle", "low memory"])),
        e("low-swap", .watch, page: .memory, KBRule(any: ["low swap", "swap space", "compressor is full", "compressor exhausted", "vm compressor"])),
        e("thermal-pressure", .watch, page: .thermal, target: "sensors", KBRule(any: ["thermal pressure", "thermalpressure", "thermal level", "thermal state", "thermal notification"])),
        e("sleep-wake-failure", .watch, page: .power, target: "sleep", KBRule(any: ["sleep wake failure", "sleep failure", "wake failure", "sleep transition timed out", "wake transition timed out", "failed to sleep"])),
        e("darkwake", .watch, page: .power, target: "sleep", KBRule(any: ["DarkWake"])),
        e("launchd-respawn", .watch, page: .backgroundItems, KBRule(process: ["launchd"], any: ["Pushing respawn out", "Service only ran for", "throttl"])),
        e("launchd-abnormal", .watch, page: .backgroundItems, KBRule(process: ["launchd"], any: ["exited with abnormal code", "exited due to", "crashed", "exit status"])),
        e("app-crash-saved", .watch, page: .crashes, KBRule(process: ["ReportCrash"])),
        e("app-hang", .watch, page: .crashes, KBRule(any: ["not responding", "hang detected", "spindump"])),
        e("resource-exceeded", .watch, page: .crashes, KBRule(any: ["cpu_resource", "cpu limit", "disk writes", "wakeups limit", "exceeded limit", "exceeding limit"])),
        e("usb-enumeration", .watch, page: .extensions, KBRule(all: [["USB", "IOUSBHost", "AppleUSB"], ["enumerat", "failed", "not responding", "reset"]])),
        e("thunderbolt-link", .watch, page: .extensions, KBRule(all: [["Thunderbolt", "IOThunderbolt", "AppleHPM", "USB4"], ["error", "fail", "link down", "timeout"]])),
        e("bluetooth-disconnect", .watch, page: .extensions, KBRule(process: ["bluetoothd"], any: ["supervision timeout", "connection timeout", "link loss", "disconnected unexpectedly", "LMP response timeout"])),
        e("wifi-deauth", .watch, page: .network, target: "wifi", KBRule(process: wifiProcs, any: ["deauth", "disassoc", "roam fail", "link down", "beacon loss", "auth fail", "linkdown"])),
        e("dns-failure", .watch, page: .network, target: "dns", KBRule(process: ["mDNSResponder"], any: ["timed out", "timeout", "servfail", "no dns servers", "nxdomain", "no servers"])),
        e("network-down", .watch, page: .network, target: "diagnose", KBRule(process: ["configd"], any: ["network is unreachable", "link down", "no network"])),
        e("timemachine-fail", .watch, page: .tools, target: "reinstall", KBRule(process: ["backupd", "backupd-helper"], any: ["fail", "error", "could not", "unable"])),
        e("spotlight-index", .watch, page: .tools, target: "repair", KBRule(process: spotlightProcs, any: ["corrupt", "rebuild", "failed to open index", "index damaged"])),
        e("software-update-fail", .watch, page: .applications, KBRule(process: ["softwareupdated", "SoftwareUpdateNotificationManager", "softwareupdate"], any: ["fail", "error", "unable"])),
        e("code-signature", .watch, page: .applications, KBRule(any: ["code signature invalid", "code signing", "signature not valid", "AMFI: "])),
        e("disk-full", .watch, page: .storage, target: "space", KBRule(any: ["No space left on device", "ENOSPC", "low disk space", "VolumeLowSpace", "disk is full", "almost full"])),
        e("diskarbitration", .watch, page: .storage, KBRule(process: ["diskarbitrationd", "fsck_apfs", "fsck_hfs"], any: ["fail", "error", "unable to mount", "fsck"])),
        e("printing", .watch, page: .tools, target: "repair", KBRule(process: ["cupsd", "cups"], any: ["fail", "stopped", "error", "unable"])),
        e("keychain", .watch, KBRule(process: ["securityd", "secd"], any: ["corrupt", "failed to unlock", "integrity", "keychain is locked"])),
        e("auth-failure", .watch, KBRule(process: ["opendirectoryd", "authd", "loginwindow"], any: ["authentication failed", "failed to authenticate", "incorrect password", "auth failed"])),
        e("audio-glitch", .watch, KBRule(process: ["coreaudiod"], any: ["overload", "glitch", "skipped cycle", "io cycle"])),
        // Routine noise (hidden by "Hide harmless")
        e("sandbox-deny", .routine, KBRule(any: ["Sandbox:", "deny(", "sandbox violation"])),
        e("tcc", .routine, KBRule(process: ["tccd"])),
        e("cfprefsd", .routine, KBRule(process: ["cfprefsd"])),
        e("coreanalytics", .routine, KBRule(process: ["analyticsd", "SubmitDiagInfo"], subsystem: ["com.apple.CoreAnalytics"])),
        e("runningboard", .routine, KBRule(process: ["runningboardd"], subsystem: ["com.apple.runningboard"])),
        e("trustd", .routine, KBRule(process: ["trustd"])),
        e("symptomsd", .routine, KBRule(process: ["symptomsd", "symptomsd-diag"])),
        e("locationd", .routine, KBRule(process: ["locationd"])),
        e("icloud-sync", .routine, KBRule(process: ["cloudd", "bird", "nsurlsessiond", "CloudKeychainProxy", "fileproviderd", "cloudphotod", "akd"])),
        e("apsd", .routine, KBRule(process: ["apsd"])),
        e("xpc-connection", .routine, KBRule(any: ["XPC_ERROR_CONNECTION_INVALID", "connection invalid", "connection interrupted", "Code=4099", "Code=4097"])),
        e("launchservices", .routine, KBRule(process: ["lsd"])),
        e("continuity", .routine, KBRule(process: ["sharingd", "rapportd", "identityservicesd", "imagent", "useractivityd"])),
        e("intelligence", .routine, KBRule(process: ["assistantd", "siriactionsd", "intelligenceplatformd", "suggestd", "siriknowledged", "knowledgeconstructiond", "duetexpertd", "biomed"])),
        e("screen-time", .routine, KBRule(process: ["ScreenTimeAgent", "familycircled", "UsageTrackingAgent"])),
        e("network-framework", .routine, KBRule(subsystem: ["com.apple.network"], any: [])),
        e("bluetooth-routine", .routine, KBRule(process: ["bluetoothd", "BTLEServer"])),
        e("wifi-routine", .routine, KBRule(process: wifiProcs)),
        e("spotlight-routine", .routine, KBRule(process: spotlightProcs)),
        e("mdns-routine", .routine, KBRule(process: ["mDNSResponder"])),
        e("powerd-routine", .routine, KBRule(process: ["powerd"])),
        e("windowserver-routine", .routine, KBRule(process: ["WindowServer"])),
        e("media-routine", .routine, KBRule(process: ["mediaremoted", "mediaanalysisd", "photoanalysisd", "coreaudiod", "audiomxd"])),
        e("security-routine", .routine, KBRule(process: ["securityd", "secd", "syspolicyd", "amfid"])),
        e("ui-routine", .routine, KBRule(process: ["Finder", "Dock", "ControlCenter", "NotificationCenter", "SystemUIServer", "WindowManager"])),
        e("webkit-routine", .routine, KBRule(process: ["com.apple.WebKit.Networking", "com.apple.WebKit.WebContent", "com.apple.WebKit.GPU", "Safari"])),
        e("appstore-routine", .routine, KBRule(process: ["appstoreagent", "storekitagent", "commerce", "storedownloadd"])),
    ]
}
