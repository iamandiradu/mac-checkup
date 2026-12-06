import Foundation
import CheckupCore

/// How safe it is to turn a background service off.
enum ServiceRisk: String, Codable, Sendable {
    /// Needed by macOS or by security software: keep it.
    case keep
    /// Safe to turn off; can be turned back on.
    case safe
    /// Third-party: change only if you know you do not need it.
    case caution

    var title: String {
        switch self {
        case .keep: return L.s("soft.risk.keep", "Keep")
        case .safe: return L.s("soft.risk.safe", "Safe to turn off")
        case .caution: return L.s("soft.risk.caution", "Check first")
        }
    }
    var severity: Severity {
        switch self { case .keep: return .critical; case .safe: return .ok; case .caution: return .warning }
    }
    var advice: String {
        switch self {
        case .keep: return L.s("soft.risk.keep.advice", "Needed by macOS or by security software. Keep it as it is.")
        case .safe: return L.s("soft.risk.safe.advice", "Safe to turn off. It can be turned back on at any time.")
        case .caution: return L.s("soft.risk.caution.advice", "Change it only if you know this Mac does not need it.")
        }
    }
}

/// Curated, explained list of well-known launchd jobs (the "Key services" view).
struct KnownService: Sendable {
    var labels: [String]          // exact labels; a trailing "*" matches a prefix
    var nameKey: String
    var name: String
    var descKey: String
    var desc: String
    var risk: ServiceRisk
    var isKey: Bool               // shown in "Key services"

    var friendlyName: String { L.s(nameKey, name) }
    var description: String { L.s(descKey, desc) }
}

enum ServiceKnowledge {
    static let all: [KnownService] = [
        KnownService(labels: ["com.apple.metadata.mds", "com.apple.metadata.mds.index", "com.apple.mdworker.*"], nameKey: "soft.kb.spotlight", name: "Spotlight indexing",
                     descKey: "soft.kb.spotlight.d", desc: "Indexes files so Spotlight, Finder and Mail can find them quickly.", risk: .keep, isKey: true),
        KnownService(labels: ["com.apple.backupd", "com.apple.backupd-helper"], nameKey: "soft.kb.backupd", name: "Time Machine",
                     descKey: "soft.kb.backupd.d", desc: "Makes the Time Machine backups.", risk: .keep, isKey: true),
        KnownService(labels: ["com.apple.softwareupdated", "com.apple.softwareupdate_notify_agent"], nameKey: "soft.kb.swupdate", name: "Software Update",
                     descKey: "soft.kb.swupdate.d", desc: "Checks for and installs macOS updates. Control it with the automatic updates switch instead.", risk: .keep, isKey: true),
        KnownService(labels: ["com.apple.bluetoothd"], nameKey: "soft.kb.bluetooth", name: "Bluetooth",
                     descKey: "soft.kb.bluetooth.d", desc: "Connects Bluetooth keyboards, mice, headphones and other devices.", risk: .keep, isKey: true),
        KnownService(labels: ["org.cups.cupsd"], nameKey: "soft.kb.cups", name: "Printing (CUPS)",
                     descKey: "soft.kb.cups.d", desc: "Sends documents to printers. Starts only when something prints.", risk: .keep, isKey: true),
        KnownService(labels: ["com.apple.sharingd"], nameKey: "soft.kb.sharingd", name: "AirDrop and Handoff",
                     descKey: "soft.kb.sharingd.d", desc: "AirDrop, Handoff, Universal Clipboard and sharing between your devices.", risk: .keep, isKey: true),
        KnownService(labels: ["com.apple.photoanalysisd"], nameKey: "soft.kb.photoanalysis", name: "Photos analysis",
                     descKey: "soft.kb.photoanalysis.d", desc: "Recognises faces and objects in the Photos library. It works mostly while the Mac is idle and plugged in.", risk: .keep, isKey: true),
        KnownService(labels: ["com.apple.cloudd", "com.apple.bird"], nameKey: "soft.kb.icloud", name: "iCloud sync",
                     descKey: "soft.kb.icloud.d", desc: "Keeps iCloud Drive and app data in sync with your other devices.", risk: .keep, isKey: true),
        KnownService(labels: ["com.apple.mDNSResponder", "com.apple.mDNSResponderHelper"], nameKey: "soft.kb.mdns", name: "Name resolution (DNS / Bonjour)",
                     descKey: "soft.kb.mdns.d", desc: "Turns web addresses into IP addresses and finds printers and devices on the network. Without it there is no internet.", risk: .keep, isKey: true),
        KnownService(labels: ["com.apple.audio.coreaudiod"], nameKey: "soft.kb.coreaudio", name: "Sound",
                     descKey: "soft.kb.coreaudio.d", desc: "Plays and records all sound on the Mac.", risk: .keep, isKey: true),
        KnownService(labels: ["com.apple.WindowServer"], nameKey: "soft.kb.windowserver", name: "Window server",
                     descKey: "soft.kb.windowserver.d", desc: "Draws everything you see on the screen.", risk: .keep, isKey: true),
        KnownService(labels: ["com.apple.locationd"], nameKey: "soft.kb.locationd", name: "Location Services",
                     descKey: "soft.kb.locationd.d", desc: "Tells apps where the Mac is, when you allowed them. Turn it off in Privacy & Security, not here.", risk: .keep, isKey: true),
        KnownService(labels: ["com.apple.XProtect.daemon.scan", "com.apple.XprotectFramework.PluginService", "com.apple.XProtect.*"], nameKey: "soft.kb.xprotect", name: "XProtect (malware protection)",
                     descKey: "soft.kb.xprotect.d", desc: "Apple's built-in malware scanner.", risk: .keep, isKey: true),
        KnownService(labels: ["com.apple.syspolicyd"], nameKey: "soft.kb.gatekeeper", name: "Gatekeeper",
                     descKey: "soft.kb.gatekeeper.d", desc: "Checks that apps come from identified developers before they open.", risk: .keep, isKey: true),
        KnownService(labels: ["com.apple.powerd"], nameKey: "soft.kb.powerd", name: "Power management",
                     descKey: "soft.kb.powerd.d", desc: "Sleep, wake, battery and energy settings.", risk: .keep, isKey: true),
        KnownService(labels: ["com.apple.Siri.agent", "com.apple.assistantd"], nameKey: "soft.kb.siri", name: "Siri",
                     descKey: "soft.kb.siri.d", desc: "Siri and dictation. Turn Siri off in System Settings > Apple Intelligence & Siri.", risk: .keep, isKey: true),
        KnownService(labels: ["com.apple.analyticsd", "com.apple.SubmitDiagInfo"], nameKey: "soft.kb.analytics", name: "Analytics",
                     descKey: "soft.kb.analytics.d", desc: "Collects diagnostic data. It is only sent to Apple when Share Mac Analytics is on.", risk: .keep, isKey: true),
        KnownService(labels: ["com.apple.diagnosticd"], nameKey: "soft.kb.diagnosticd", name: "Diagnostics log",
                     descKey: "soft.kb.diagnosticd.d", desc: "Writes the unified system log that Mac Checkup reads for problems.", risk: .keep, isKey: true),
        KnownService(labels: ["com.apple.screensharing", "com.apple.screensharing.agent"], nameKey: "soft.kb.screensharing", name: "Screen Sharing",
                     descKey: "soft.kb.screensharing.d", desc: "Lets other Macs see and control this screen when Screen Sharing is turned on in Sharing settings.", risk: .keep, isKey: true),
        KnownService(labels: ["com.apple.smbd"], nameKey: "soft.kb.smbd", name: "File Sharing",
                     descKey: "soft.kb.smbd.d", desc: "Shares folders with other computers when File Sharing is turned on in Sharing settings.", risk: .keep, isKey: true),
        // Common third-party jobs.
        KnownService(labels: ["com.google.keystone.*", "com.google.GoogleUpdater.wake*", "com.google.GoogleUpdater.*"], nameKey: "soft.kb.googleupdate", name: "Google updater",
                     descKey: "soft.kb.googleupdate.d", desc: "Keeps Chrome and other Google apps up to date. If it is turned off, update them yourself. Chrome re-adds it when it starts.", risk: .safe, isKey: false),
        KnownService(labels: ["com.microsoft.update.agent", "com.microsoft.autoupdate.helper"], nameKey: "soft.kb.msupdate", name: "Microsoft AutoUpdate",
                     descKey: "soft.kb.msupdate.d", desc: "Updates Office, Teams and other Microsoft apps. Office re-adds it when it starts.", risk: .safe, isKey: false),
        KnownService(labels: ["com.adobe.ARMDC.Communicator", "com.adobe.ARMDC.SMJobBlessHelper", "com.adobe.ARMDCHelper.*", "com.adobe.AdobeCreativeCloud", "com.adobe.ccxprocess", "com.adobe.GC.*", "com.adobe.agsservice"], nameKey: "soft.kb.adobe", name: "Adobe updater and licensing",
                     descKey: "soft.kb.adobe.d", desc: "Updates and licence checks for Adobe apps.", risk: .safe, isKey: false),
        KnownService(labels: ["com.spotify.client.startuphelper"], nameKey: "soft.kb.spotify", name: "Spotify start helper",
                     descKey: "soft.kb.spotify.d", desc: "Opens Spotify when you log in. Spotify works normally without it.", risk: .safe, isKey: false),
        KnownService(labels: ["us.zoom.ZoomDaemon", "us.zoom.updater*"], nameKey: "soft.kb.zoom", name: "Zoom helper",
                     descKey: "soft.kb.zoom.d", desc: "Installs Zoom updates and audio drivers.", risk: .safe, isKey: false),
        KnownService(labels: ["com.docker.helper", "com.docker.socket", "com.docker.vmnetd"], nameKey: "soft.kb.docker", name: "Docker helper",
                     descKey: "soft.kb.docker.d", desc: "Networking and socket helpers for Docker Desktop. Docker needs them while you use it.", risk: .caution, isKey: false),
        KnownService(labels: ["com.teamviewer.*"], nameKey: "soft.kb.teamviewer", name: "TeamViewer",
                     descKey: "soft.kb.teamviewer.d", desc: "Lets someone connect to this Mac remotely with TeamViewer. If you do not use it, turn it off or uninstall it.", risk: .safe, isKey: false),
        KnownService(labels: ["com.microsoft.intune.*", "com.jamf.*", "com.jamfsoftware.*", "com.kandji.*", "com.crowdstrike.*", "com.sentinelone.*", "com.paloaltonetworks.*", "com.microsoft.wdav*", "com.microsoft.fresno*", "com.sophos.*", "com.cisco.*"], nameKey: "soft.kb.managed", name: "Device management / security agent",
                     descKey: "soft.kb.managed.d", desc: "Installed by your organisation to manage or protect this Mac. Do not change it; ask your IT department.", risk: .keep, isKey: false),
    ]

    /// Labels of jobs installed by MDM or security vendors. They are never stopped or disabled from the app.
    static let managedPrefixes = ["com.microsoft.intune.", "com.jamf.", "com.jamfsoftware.", "com.kandji.", "com.crowdstrike.",
                                  "com.sentinelone.", "com.paloaltonetworks.", "com.microsoft.wdav", "com.microsoft.fresno",
                                  "com.sophos.", "com.cisco.", "com.apple.ManagedClient", "com.apple.mdmclient"]

    static func matches(_ pattern: String, label: String) -> Bool {
        if pattern.hasSuffix("*") { return label.hasPrefix(String(pattern.dropLast())) }
        return pattern == label
    }

    /// Pure lookup by exact label (or prefix pattern).
    static func lookup(_ label: String) -> KnownService? {
        all.first { $0.labels.contains { matches($0, label: label) } }
    }

    static func isManaged(_ label: String) -> Bool {
        managedPrefixes.contains { label.hasPrefix($0) }
    }

    /// Risk of changing a job: curated value, else Apple = keep, else caution.
    static func risk(for item: LaunchItem) -> ServiceRisk {
        if isManaged(item.label) { return .keep }
        if let k = lookup(item.label) { return k.risk }
        return item.isApple ? .keep : .caution
    }

    /// Jobs that the service layer refuses to stop or disable regardless of UI input:
    /// everything under /System, every com.apple.* label not curated as safe, MDM/security agents.
    static func isProtected(_ item: LaunchItem) -> Bool {
        if item.domain.isSystem { return true }
        if isManaged(item.label) { return true }
        if item.label.hasPrefix("com.apple.") { return lookup(item.label)?.risk != .safe }
        return false
    }

    /// Friendly name: curated, else the owning app's name, else the label.
    static func friendlyName(for item: LaunchItem) -> String {
        if let k = lookup(item.label) { return k.friendlyName }
        if let app = item.owningApp { return ((app as NSString).lastPathComponent as NSString).deletingPathExtension }
        return item.label
    }

    static func description(for item: LaunchItem) -> String {
        if let k = lookup(item.label) { return k.description }
        if let app = item.owningApp {
            return L.s("soft.kb.fromApp", "Part of {0}. It runs in the background for that app.", ((app as NSString).lastPathComponent as NSString).deletingPathExtension)
        }
        return L.s("soft.kb.none", "No description provided.")
    }

    /// Vendor from the reverse-DNS label ("com.google.keystone.agent" -> "google").
    static func vendor(fromLabel label: String) -> String? {
        let parts = label.split(separator: ".")
        guard parts.count >= 2, ["com", "org", "net", "io", "us", "de", "co", "app"].contains(String(parts[0])) else { return nil }
        return String(parts[1])
    }
}
