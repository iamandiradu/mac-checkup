import Foundation
import CheckupCore

/// Health checks contributed by the dashboard-health module itself (security and system basics that no
/// other module owns). Every check is read-only, never prompts for a password and parses tool output in a
/// pure function (unit-tested with captured output).
enum OwnChecks {
    static let prefix = "dashboard-health."

    // MARK: - Parsers (pure)

    enum SIPState: Equatable { case enabled, disabled, custom }

    /// `csrutil status`: "System Integrity Protection status: enabled." / "disabled." / "unknown (Custom Configuration)."
    static func parseSIP(_ out: String) -> SIPState? {
        guard let line = out.split(separator: "\n").first(where: { $0.contains("System Integrity Protection status") }) else { return nil }
        let l = line.lowercased()
        if l.contains("custom") || l.contains("unknown") { return .custom }
        if l.contains("disabled") { return .disabled }
        if l.contains("enabled") { return .enabled }
        return nil
    }

    /// `fdesetup status`: "FileVault is On." / "FileVault is Off." / "Encryption in progress…"
    static func parseFileVault(_ out: String) -> Bool? {
        let l = out.lowercased()
        if l.contains("filevault is on") || l.contains("encryption in progress") { return true }
        if l.contains("filevault is off") || l.contains("decryption in progress") { return false }
        return nil
    }

    /// `spctl --status`: "assessments enabled" / "assessments disabled".
    static func parseGatekeeper(_ out: String) -> Bool? {
        let l = out.lowercased()
        if l.contains("assessments enabled") { return true }
        if l.contains("assessments disabled") { return false }
        return nil
    }

    enum FirewallState: Equatable { case off, on, blockAll }

    /// `socketfilterfw --getglobalstate`: "Firewall is enabled. (State = 1)", "Firewall is disabled. (State = 0)",
    /// "Firewall is blocking all non-essential incoming connections. (State = 2)".
    static func parseFirewall(_ out: String) -> FirewallState? {
        if let r = out.range(of: #"State = (\d)"#, options: .regularExpression) {
            switch out[r].last {
            case "0": return .off
            case "1": return .on
            case "2": return .blockAll
            default: break
            }
        }
        let l = out.lowercased()
        if l.contains("blocking all") { return .blockAll }
        if l.contains("is disabled") { return .off }
        if l.contains("is enabled") { return .on }
        return nil
    }

    struct UpdateStatus: Equatable {
        var pending: Int
        var names: [String]
        var automaticCheck: Bool?
        var lastCheck: Date?
        var hasSecurityUpdate: Bool { names.contains { $0.lowercased().contains("security") } }
    }

    /// /Library/Preferences/com.apple.SoftwareUpdate.plist → pending updates and settings.
    static func parseSoftwareUpdate(_ d: [String: Any]) -> UpdateStatus {
        let recommended = (d["RecommendedUpdates"] as? [[String: Any]]) ?? []
        let names = recommended.compactMap { u -> String? in
            let name = u["Display Name"] as? String
            let version = u["Display Version"] as? String
            guard let name else { return nil }; return version.map { "\(name) \($0)" } ?? name
        }
        let count = (d["LastRecommendedUpdatesAvailable"] as? NSNumber)?.intValue ?? recommended.count
        let auto = (d["AutomaticCheckEnabled"] as? Bool) ?? (d["AutomaticCheckEnabled"] as? NSNumber)?.boolValue
        let last = (d["LastFullSuccessfulDate"] as? Date) ?? (d["LastSuccessfulDate"] as? Date)
        return UpdateStatus(pending: max(count, names.count), names: names, automaticCheck: auto, lastCheck: last)
    }

    enum BackupState: Equatable { case notConfigured, needsFullDiskAccess, unreadable(String), last(Date) }

    /// `tmutil destinationinfo` + `tmutil latestbackup` → backup state.
    static func parseTimeMachine(destinationInfo: String, latest: String, latestError: String) -> BackupState {
        let all = (latest + "\n" + latestError).lowercased()
        if destinationInfo.lowercased().contains("no destinations configured") { return .notConfigured }
        if all.contains("full disk access") || all.contains("operation not permitted") { return .needsFullDiskAccess }
        for line in latest.split(separator: "\n") {
            if let d = parseBackupDate(String(line)) { return .last(d) }
        }
        if all.contains("no machine directory") || all.contains("unable to locate machine directory") { return .notConfigured }
        let reason = (latestError.isEmpty ? latest : latestError).trimmingCharacters(in: .whitespacesAndNewlines)
        return .unreadable(reason)
    }

    /// Finds a backup time stamp "yyyy-MM-dd-HHmmss" in a backup path.
    static func parseBackupDate(_ path: String) -> Date? {
        guard let r = path.range(of: #"\d{4}-\d{2}-\d{2}-\d{6}"#, options: [.regularExpression, .backwards]) else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd-HHmmss"
        return f.date(from: String(path[r]))
    }

    struct InterfaceErrors: Equatable {
        var name: String
        var inPackets: UInt64, inErrors: UInt64, outPackets: UInt64, outErrors: UInt64
        var errors: UInt64 { inErrors + outErrors }
        var packets: UInt64 { inPackets + outPackets }
    }

    /// `netstat -i -n` → link-level counters of physical interfaces (lo, tunnels and virtual links are skipped).
    static func parseNetstat(_ out: String) -> [InterfaceErrors] {
        var result: [InterfaceErrors] = []
        for line in out.split(separator: "\n") where line.contains("<Link#") {
            let cols = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard cols.count >= 8 else { continue }
            let name = cols[0].trimmingCharacters(in: CharacterSet(charactersIn: "*"))
            if HostStats.isVirtualInterface(name) || ["lo", "gif", "stf", "utun", "awdl", "llw", "anpi", "ap", "bridge", "ipsec"].contains(where: { name.hasPrefix($0) }) { continue }
            // Name Mtu Network [Address] Ipkts Ierrs Opkts Oerrs Coll: count from the right (Address may be missing).
            let n = cols.count
            guard let coll = UInt64(cols[n - 1]), let oerr = UInt64(cols[n - 2]), let opkts = UInt64(cols[n - 3]),
                  let ierr = UInt64(cols[n - 4]), let ipkts = UInt64(cols[n - 5]) else { continue }
            _ = coll
            result.append(InterfaceErrors(name: name, inPackets: ipkts, inErrors: ierr, outPackets: opkts, outErrors: oerr))
        }
        return result
    }

    /// `sntp -t 2 time.apple.com`: "+0.000616 +/- 0.013497 time.apple.com 17.253.38.35" → offset in seconds.
    static func parseSntpOffset(_ out: String) -> Double? {
        for line in out.split(separator: "\n") {
            let first = line.split(separator: " ").first.map(String.init) ?? ""
            if (first.hasPrefix("+") || first.hasPrefix("-")), let v = Double(first) { return v }
        }
        return nil
    }

    /// `pmset -g therm`: "CPU_Speed_Limit = 100" → percent (nil when no limit has been recorded).
    static func parseSpeedLimit(_ out: String) -> Int? {
        for line in out.split(separator: "\n") where line.contains("CPU_Speed_Limit") {
            if let v = line.split(separator: "=").last.flatMap({ Int($0.trimmingCharacters(in: .whitespaces)) }) { return v }
        }
        return nil
    }

    /// `log show --style compact` lines → number of faults and the processes that log the most.
    static func parseLogFaults(_ out: String) -> (count: Int, top: [(name: String, count: Int)]) {
        var counts: [String: Int] = [:]
        var total = 0
        for line in out.split(separator: "\n") {
            // "2026-12-06 01:52:58.220 F  apsd[581:13ed] [subsystem] message"
            let cols = line.split(separator: " ", maxSplits: 4, omittingEmptySubsequences: true)
            guard cols.count >= 4, cols[0].count == 10, cols[0].first?.isNumber == true, cols[2] == "F" || cols[2] == "Fa" else { continue }
            total += 1
            let proc = cols[3].split(separator: "[").first.map(String.init) ?? String(cols[3])
            counts[proc, default: 0] += 1
        }
        let top = counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.prefix(3).map { ($0.key, $0.value) }
        return (total, Array(top))
    }

    /// File names of hardware-error reports (GPU restarts, machine checks) newer than `since`.
    static func hardwareErrorReports(_ names: [(name: String, date: Date)], since: Date) -> [String] {
        names.filter { item in
            let l = item.name.lowercased()
            return item.date >= since && (l.contains("gpurestart") || l.hasSuffix(".gpurestart") || l.contains("machinecheck") || l.contains("machine_check"))
        }.map(\.name)
    }

    /// `kmutil showloaded --list-only` → bundle ids of loaded kernel extensions that are not Apple's.
    static func parseThirdPartyKexts(_ out: String) -> [String] {
        var ids: [String] = []
        for line in out.split(separator: "\n") {
            let cols = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            // "Index Refs Address Size Wired Name (Version) UUID <Linked Against>": the name is followed by "(version)".
            guard let i = cols.firstIndex(where: { $0.hasPrefix("(") && $0.hasSuffix(")") }), i > 0 else { continue }
            let name = cols[i - 1]
            guard name.contains("."), !name.hasPrefix("com.apple.") else { continue }
            if !ids.contains(name) { ids.append(name) }
        }
        return ids
    }

    struct SystemExtension: Equatable {
        var bundleID: String
        var state: String
        var waitingForUser: Bool { state.contains("waiting for user") }
    }

    /// `systemextensionsctl list` → installed system extensions with their state ("[activated enabled]").
    static func parseSystemExtensions(_ out: String) -> [SystemExtension] {
        var list: [SystemExtension] = []
        for line in out.split(separator: "\n") {
            let cols = line.split(separator: "\t", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            guard cols.count >= 6, let stateCol = cols.last, stateCol.hasPrefix("["), cols[1] != "active" else { continue }
            let bundle = cols[3].split(separator: " ").first.map(String.init) ?? cols[3]
            guard bundle.contains(".") else { continue }
            list.append(SystemExtension(bundleID: bundle, state: String(stateCol.dropFirst().dropLast())))
        }
        return list
    }

    // MARK: - Verdicts (pure)

    static func sipResult(sip: SIPState?, secureBoot: String?) -> HealthCheckResult {
        let title = L.s("dash.health.sip.title", "System Integrity Protection")
        let id = prefix + "sip"
        guard let sip else {
            return HealthCheckResult(id: id, group: .security, title: title, severity: .notTested,
                                     summary: L.s("dash.health.notReadable", "Could not be read on this Mac."))
        }
        let sb = secureBoot?.lowercased() ?? ""
        let bootText = secureBoot.map { L.s("dash.health.sip.bootLevel", "Secure Boot: {0}.", $0) } ?? ""
        switch sip {
        case .disabled, .custom:
            return HealthCheckResult(id: id, group: .security, title: title, severity: .warning,
                                     summary: (sip == .disabled ? L.s("dash.health.sip.off", "System Integrity Protection is off, so malware could change system files.")
                                                                : L.s("dash.health.sip.custom", "System Integrity Protection is partly turned off (custom configuration).")) + " " + bootText,
                                     advice: L.s("dash.health.sip.advice", "Unless a tool you rely on needs it off, turn it back on: start in Recovery, open Terminal and run 'csrutil enable', then restart."))
        case .enabled:
            if sb.contains("permissive") {
                return HealthCheckResult(id: id, group: .security, title: title, severity: .warning,
                                         summary: L.s("dash.health.sip.permissive", "Secure Boot is set to Permissive Security, so the Mac starts any operating system."),
                                         advice: L.s("dash.health.sip.permissiveAdvice", "Set Full Security in Startup Security Utility (Recovery) unless you need another operating system."))
            }
            if sb.contains("reduced") {
                return HealthCheckResult(id: id, group: .security, title: title, severity: .info,
                                         summary: L.s("dash.health.sip.reduced", "Protection is on; Secure Boot is set to Reduced Security (often needed for kernel extensions)."))
            }
            return HealthCheckResult(id: id, group: .security, title: title, severity: .ok,
                                     summary: (L.s("dash.health.sip.on", "System files are protected.") + " " + bootText).trimmingCharacters(in: .whitespaces))
        }
    }

    static func fileVaultResult(on: Bool?, laptop: Bool) -> HealthCheckResult {
        let id = prefix + "filevault", title = L.s("dash.health.fv.title", "FileVault disk encryption")
        guard let on else {
            return HealthCheckResult(id: id, group: .security, title: title, severity: .notTested, summary: L.s("dash.health.notReadable", "Could not be read on this Mac."))
        }
        if on { return HealthCheckResult(id: id, group: .security, title: title, severity: .ok, summary: L.s("dash.health.fv.on", "The disk is encrypted. A lost or stolen Mac does not expose your files.")) }
        return HealthCheckResult(id: id, group: .security, title: title, severity: laptop ? .warning : .info,
                                 summary: L.s("dash.health.fv.off", "The disk is not encrypted: anyone with the Mac can read your files."),
                                 advice: L.s("dash.health.fv.advice", "Turn on FileVault in System Settings > Privacy & Security. Keep the recovery key somewhere safe."),
                                 actionTitle: L.s("dash.health.openSettings", "Open settings"), action: .url(SettingsPane.privacySecurity))
    }

    static func firewallResult(_ state: FirewallState?, laptop: Bool) -> HealthCheckResult {
        let id = prefix + "firewall", title = L.s("dash.health.fw.title", "Firewall")
        guard let state else {
            return HealthCheckResult(id: id, group: .security, title: title, severity: .notTested, summary: L.s("dash.health.notReadable", "Could not be read on this Mac."))
        }
        switch state {
        case .on: return HealthCheckResult(id: id, group: .security, title: title, severity: .ok, summary: L.s("dash.health.fw.on", "The firewall is on and filters incoming connections."))
        case .blockAll: return HealthCheckResult(id: id, group: .security, title: title, severity: .ok, summary: L.s("dash.health.fw.blockAll", "The firewall is on and blocks all incoming connections."))
        case .off:
            return HealthCheckResult(id: id, group: .security, title: title, severity: laptop ? .warning : .info,
                                     summary: L.s("dash.health.fw.off", "The firewall is off, so the Mac accepts incoming connections it could block."),
                                     advice: L.s("dash.health.fw.advice", "Turn it on in System Settings > Network > Firewall, especially on public Wi-Fi."),
                                     actionTitle: L.s("dash.health.fw.open", "Open firewall"), action: .url(SettingsPane.firewall))
        }
    }

    static func gatekeeperResult(enabled: Bool?, xprotectVersion: String?, xprotectDate: Date?, now: Date = Date()) -> HealthCheckResult {
        let id = prefix + "gatekeeper", title = L.s("dash.health.gk.title", "Malware protection")
        let xp = xprotectVersion.map { L.s("dash.health.gk.xprotect", "XProtect version {0}.", $0) } ?? ""
        if enabled == false {
            return HealthCheckResult(id: id, group: .security, title: title, severity: .warning,
                                     summary: L.s("dash.health.gk.off", "Gatekeeper is off: apps from anywhere open without a check."),
                                     advice: L.s("dash.health.gk.advice", "Run 'sudo spctl --global-enable' in Terminal, or allow only App Store and identified developers in Privacy & Security."),
                                     actionTitle: L.s("dash.health.openSettings", "Open settings"), action: .url(SettingsPane.privacySecurity))
        }
        if xprotectVersion == nil {
            return HealthCheckResult(id: id, group: .security, title: title, severity: enabled == nil ? .notTested : .warning,
                                     summary: L.s("dash.health.gk.noXprotect", "The built-in malware scanner (XProtect) was not found."),
                                     advice: L.s("dash.health.gk.noXprotectAdvice", "Install pending macOS updates; XProtect comes with them."),
                                     actionTitle: L.s("dash.health.su.open", "Open Software Update"), action: .url(SettingsPane.softwareUpdate))
        }
        if let d = xprotectDate, now.timeIntervalSince(d) > 90 * 86400 {
            return HealthCheckResult(id: id, group: .security, title: title, severity: .info,
                                     summary: L.s("dash.health.gk.old", "Gatekeeper is on, but the malware definitions are more than 90 days old.") + " " + xp,
                                     advice: L.s("dash.health.gk.oldAdvice", "Make sure 'Install Security Responses and system files' is on in Software Update."),
                                     actionTitle: L.s("dash.health.su.open", "Open Software Update"), action: .url(SettingsPane.softwareUpdate))
        }
        return HealthCheckResult(id: id, group: .security, title: title, severity: .ok,
                                 summary: (L.s("dash.health.gk.on", "Gatekeeper checks apps before they open and XProtect scans for known malware.") + " " + xp).trimmingCharacters(in: .whitespaces))
    }

    static func updateResult(_ u: UpdateStatus?, now: Date = Date()) -> HealthCheckResult {
        let id = prefix + "updates", title = L.s("dash.health.su.title", "macOS updates")
        let open = L.s("dash.health.su.open", "Open Software Update")
        guard let u else {
            return HealthCheckResult(id: id, group: .security, title: title, severity: .notTested, summary: L.s("dash.health.notReadable", "Could not be read on this Mac."))
        }
        if u.pending > 0 {
            let list = u.names.isEmpty ? "" : " (" + u.names.prefix(3).joined(separator: ", ") + ")"
            return HealthCheckResult(id: id, group: .security, title: title, severity: u.hasSecurityUpdate ? .critical : .warning,
                                     summary: L.s("dash.health.su.pending", "{0} update(s) waiting", u.pending) + list + ".",
                                     advice: L.s("dash.health.su.advice", "Updates are waiting. Install them and restart when convenient."),
                                     actionTitle: open, action: .url(SettingsPane.softwareUpdate))
        }
        if u.automaticCheck == false {
            return HealthCheckResult(id: id, group: .security, title: title, severity: .warning,
                                     summary: L.s("dash.health.su.autoOff", "Automatic update checks are off, so security fixes can be missed."),
                                     advice: L.s("dash.health.su.autoAdvice", "Turn on automatic updates in System Settings > General > Software Update."),
                                     actionTitle: open, action: .url(SettingsPane.softwareUpdate))
        }
        if let last = u.lastCheck, now.timeIntervalSince(last) > 30 * 86400 {
            return HealthCheckResult(id: id, group: .security, title: title, severity: .info,
                                     summary: L.s("dash.health.su.stale", "No pending updates known, but the last successful check was {0} days ago.", Int(now.timeIntervalSince(last) / 86400)),
                                     advice: L.s("dash.health.su.staleAdvice", "Open Software Update once to check for new updates."),
                                     actionTitle: open, action: .url(SettingsPane.softwareUpdate))
        }
        return HealthCheckResult(id: id, group: .security, title: title, severity: .ok, summary: L.s("dash.health.su.ok", "macOS is up to date."))
    }

    static func managementResult(activationLock: Bool?, mdm: Bool?) -> HealthCheckResult {
        let id = prefix + "management", title = L.s("dash.health.mgmt.title", "Activation Lock and management")
        var parts: [String] = []
        if let a = activationLock {
            parts.append(a ? L.s("dash.health.mgmt.lockOn", "Activation Lock is on (Find My): sign out of iCloud before selling the Mac.")
                           : L.s("dash.health.mgmt.lockOff", "Activation Lock is off."))
        }
        if let m = mdm {
            parts.append(m ? L.s("dash.health.mgmt.mdmOn", "This Mac is managed by an organization, which can set policies and install software.")
                           : L.s("dash.health.mgmt.mdmOff", "This Mac is not managed by an organization."))
        }
        if parts.isEmpty {
            return HealthCheckResult(id: id, group: .security, title: title, severity: .notTested, summary: L.s("dash.health.notReadable", "Could not be read on this Mac."))
        }
        return HealthCheckResult(id: id, group: .security, title: title, severity: .info, summary: parts.joined(separator: " "))
    }

    static func timeMachineResult(_ state: BackupState, now: Date = Date()) -> HealthCheckResult {
        let id = prefix + "timemachine", title = L.s("dash.health.tm.title", "Backups (Time Machine)")
        let open = L.s("dash.health.tm.open", "Open Time Machine")
        switch state {
        case .notConfigured:
            return HealthCheckResult(id: id, group: .storage, title: title, severity: .warning,
                                     summary: L.s("dash.health.tm.none", "No Time Machine backup disk is set up, so there is no way back after a lost file or a failed disk."),
                                     advice: L.s("dash.health.tm.noneAdvice", "Connect an external disk and choose it in System Settings > General > Time Machine, or use another backup tool."),
                                     actionTitle: open, action: .url(SettingsPane.timeMachine))
        case .needsFullDiskAccess:
            return HealthCheckResult(id: id, group: .storage, title: title, severity: .notTested,
                                     summary: L.s("dash.health.tm.fda", "Not readable: grant Full Disk Access to Mac Checkup to see the last backup."),
                                     actionTitle: L.s("dash.health.openSettings", "Open settings"), action: .url(SettingsPane.fullDiskAccess))
        case .unreadable(let reason):
            return HealthCheckResult(id: id, group: .storage, title: title, severity: .notTested,
                                     summary: L.s("dash.health.tm.unreadable", "The last backup could not be read ({0}).", reason.isEmpty ? "tmutil" : String(reason.prefix(120))),
                                     actionTitle: open, action: .url(SettingsPane.timeMachine))
        case .last(let d):
            let days = Int(now.timeIntervalSince(d) / 86400)
            if days > 14 {
                return HealthCheckResult(id: id, group: .storage, title: title, severity: .warning,
                                         summary: L.s("dash.health.tm.old", "The last backup is {0} days old.", days),
                                         advice: L.s("dash.health.tm.oldAdvice", "Connect the backup disk so Time Machine can catch up."),
                                         actionTitle: open, action: .url(SettingsPane.timeMachine))
            }
            return HealthCheckResult(id: id, group: .storage, title: title, severity: .ok,
                                     summary: L.s("dash.health.tm.ok", "Last backup: {0}.", Format.date(d, time: true)))
        }
    }

    static func throttlingResult(thermal: ThermalPressure, speedLimit: Int?) -> HealthCheckResult {
        let id = prefix + "throttling", title = L.s("dash.health.thr.title", "Processor slowdown")
        let action = JumpAction.page(PageID.thermal.rawValue, target: "sensors")
        let open = L.s("dash.health.openThermal", "Open Temp & Stress")
        if thermal == .critical || (speedLimit ?? 100) < 50 {
            return HealthCheckResult(id: id, group: .hardware, title: title, severity: .critical,
                                     summary: L.s("dash.health.thr.critical", "The Mac is strongly slowed down to cool off."),
                                     advice: L.s("dash.health.thr.advice", "The processor slows itself down, usually because of heat. Keep the vents free, avoid soft surfaces and close heavy apps."),
                                     actionTitle: open, action: action)
        }
        if thermal == .serious || (speedLimit ?? 100) < 100 {
            return HealthCheckResult(id: id, group: .hardware, title: title, severity: .warning,
                                     summary: speedLimit.map { L.s("dash.health.thr.limit", "The processor is limited to {0} % of its speed to cool off.", $0) }
                                        ?? L.s("dash.health.thr.serious", "The Mac is slowed down to cool off."),
                                     advice: L.s("dash.health.thr.advice", "The processor slows itself down, usually because of heat. Keep the vents free, avoid soft surfaces and close heavy apps."),
                                     actionTitle: open, action: action)
        }
        return HealthCheckResult(id: id, group: .hardware, title: title, severity: .ok,
                                 summary: thermal == .fair ? L.s("dash.health.thr.fair", "Warm, but running at full speed.") : L.s("dash.health.thr.ok", "Running at full speed; no heat slowdown."))
    }

    static func appleDiagnosticsResult() -> HealthCheckResult {
        HealthCheckResult(id: prefix + "apple-diagnostics", group: .hardware, title: L.s("dash.health.ad.title", "Apple Diagnostics"),
                          severity: .info,
                          summary: L.s("dash.health.ad.summary", "Not run from here. Apple Diagnostics tests the memory and the hardware at start-up."),
                          advice: L.s("dash.health.ad.advice", "Shut down, then press and hold the power button until 'Loading startup options' appears, then press Command-D."))
    }

    static func hardwareErrorsResult(reports: [String]?) -> HealthCheckResult {
        let id = prefix + "hardware-errors", title = L.s("dash.health.hw.title", "Hardware errors")
        guard let reports else {
            return HealthCheckResult(id: id, group: .hardware, title: title, severity: .notTested,
                                     summary: L.s("dash.health.hw.unreadable", "The diagnostic reports could not be read (an administrator account is needed)."))
        }
        if reports.isEmpty {
            return HealthCheckResult(id: id, group: .hardware, title: title, severity: .ok,
                                     summary: L.s("dash.health.hw.none", "No graphics restarts or machine-check reports in the last 30 days."))
        }
        return HealthCheckResult(id: id, group: .hardware, title: title, severity: .warning,
                                 summary: L.s("dash.health.hw.found", "{0} hardware error report(s) in the last 30 days (graphics restarts or machine checks).", reports.count),
                                 advice: L.s("dash.health.hw.advice", "Install macOS updates. If it keeps happening, run Apple Diagnostics and check the Crashes page."),
                                 actionTitle: L.s("dash.health.hw.open", "Open Crashes"), action: .page(PageID.crashes.rawValue, target: nil))
    }

    static func uptimeResult(uptime: TimeInterval) -> HealthCheckResult {
        let id = prefix + "uptime", title = L.s("dash.health.up.title", "Uptime")
        let days = Int(uptime / 86400)
        if days >= 14 {
            return HealthCheckResult(id: id, group: .system, title: title, severity: .info,
                                     summary: L.s("dash.health.up.long", "Running for {0} without a restart.", Format.duration(uptime)),
                                     advice: L.s("dash.health.up.advice", "The Mac hasn't restarted in a long time. A restart finishes updates and frees memory."))
        }
        return HealthCheckResult(id: id, group: .system, title: title, severity: .ok,
                                 summary: L.s("dash.health.up.ok", "Running for {0}.", Format.duration(uptime)))
    }

    static func logFaultsResult(admin: Bool, output: String?, timedOut: Bool) -> HealthCheckResult {
        let id = prefix + "log-faults", title = L.s("dash.health.log.title", "System log faults")
        let action = JumpAction.page(PageID.log.rawValue, target: nil)
        guard admin else {
            return HealthCheckResult(id: id, group: .system, title: title, severity: .notTested,
                                     summary: L.s("dash.health.log.noAdmin", "Reading the system log needs an administrator account."))
        }
        guard let output, !timedOut else {
            return HealthCheckResult(id: id, group: .system, title: title, severity: .notTested,
                                     summary: L.s("dash.health.log.timeout", "The system log did not answer in time."))
        }
        let parsed = parseLogFaults(output)
        if parsed.count == 0 {
            return HealthCheckResult(id: id, group: .system, title: title, severity: .ok, summary: L.s("dash.health.log.none", "No faults logged in the last hour."))
        }
        let top = parsed.top.map { "\($0.name) (\($0.count))" }.joined(separator: ", ")
        return HealthCheckResult(id: id, group: .system, title: title, severity: .info,
                                 summary: L.s("dash.health.log.some", "{0} faults logged in the last hour, mostly by {1}. Most are harmless internal messages.", parsed.count, top),
                                 advice: L.s("dash.health.log.advice", "Look at the Log page only if you notice a problem with one of these apps."),
                                 actionTitle: L.s("dash.health.log.open", "Open Log"), action: action)
    }

    static func networkErrorsResult(_ list: [InterfaceErrors]?) -> HealthCheckResult {
        let id = prefix + "network-errors", title = L.s("dash.health.net.title", "Network adapter errors")
        guard let list else {
            return HealthCheckResult(id: id, group: .system, title: title, severity: .notTested, summary: L.s("dash.health.notReadable", "Could not be read on this Mac."))
        }
        let bad = list.filter { $0.errors >= 50 && Double($0.errors) / Double(max(1, $0.packets)) > 0.005 }
        if let worst = bad.max(by: { $0.errors < $1.errors }) {
            return HealthCheckResult(id: id, group: .system, title: title, severity: .warning,
                                     summary: L.s("dash.health.net.errors", "{0} reported {1} errors since start-up.", worst.name, worst.errors),
                                     advice: L.s("dash.health.net.advice", "Try another cable, port or adapter; on Wi-Fi, move closer to the router."),
                                     actionTitle: L.s("dash.health.net.open", "Open Network"), action: .page(PageID.network.rawValue, target: "overview"))
        }
        return HealthCheckResult(id: id, group: .system, title: title, severity: .ok,
                                 summary: L.s("dash.health.net.ok", "No network adapter errors worth noting."))
    }

    static func timeSyncResult(offset: Double?) -> HealthCheckResult {
        let id = prefix + "time-sync", title = L.s("dash.health.time.title", "Time sync")
        let action = JumpAction.url("x-apple.systempreferences:com.apple.Date-Time-Settings.extension")
        guard let offset else {
            return HealthCheckResult(id: id, group: .system, title: title, severity: .notTested,
                                     summary: L.s("dash.health.time.unreachable", "The time server could not be reached (no internet connection?)."))
        }
        let a = abs(offset)
        let text = Format.number(a, decimals: a < 10 ? 2 : 0)
        if a > 60 {
            return HealthCheckResult(id: id, group: .system, title: title, severity: .critical,
                                     summary: L.s("dash.health.time.off", "The clock is {0} s off.", text),
                                     advice: L.s("dash.health.time.advice", "The clock is not synced, so websites and updates can fail. Turn on 'Set time and date automatically'."),
                                     actionTitle: L.s("dash.health.openSettings", "Open settings"), action: action)
        }
        if a > 2 {
            return HealthCheckResult(id: id, group: .system, title: title, severity: .warning,
                                     summary: L.s("dash.health.time.off", "The clock is {0} s off.", text),
                                     advice: L.s("dash.health.time.advice", "The clock is not synced, so websites and updates can fail. Turn on 'Set time and date automatically'."),
                                     actionTitle: L.s("dash.health.openSettings", "Open settings"), action: action)
        }
        return HealthCheckResult(id: id, group: .system, title: title, severity: .ok,
                                 summary: L.s("dash.health.time.ok", "The clock is correct (within {0} s).", text))
    }

    /// SMD Win "Processor/Graphics under load" from the last stress record (fallback when no other module checks it).
    static func stressResult(kind: String, record: TestRecord?, limits: ThermalLimits, now: Date = Date()) -> HealthCheckResult {
        let isGPU = kind == "gpu-stress"
        let id = prefix + (isGPU ? "gpu-load" : "cpu-load")
        let title = isGPU ? L.s("dash.health.stress.gpuTitle", "Graphics under load") : L.s("dash.health.stress.cpuTitle", "Processor under load")
        let action = JumpAction.page(PageID.thermal.rawValue, target: "stress")
        let open = L.s("dash.health.openThermal", "Open Temp & Stress")
        guard let r = record else {
            return HealthCheckResult(id: id, group: .hardware, title: title, severity: .notTested,
                                     summary: L.s("dash.health.stress.none", "No stress test has been run yet."),
                                     advice: L.s("dash.health.stress.run", "Run a short stress test on the Temp & Stress page."), actionTitle: open, action: action)
        }
        let tag = now.timeIntervalSince(r.date) > 30 * 86400 ? L.s("dash.health.oldTest", "OLD TEST") : nil
        if r.integrityErrors > 0 || (r.maxTemperature ?? 0) >= limits.critical {
            return HealthCheckResult(id: id, group: .hardware, title: title, severity: .critical,
                                     summary: r.integrityErrors > 0 ? L.s("dash.health.stress.errors", "The last test found {0} calculation errors.", r.integrityErrors)
                                                                   : L.s("dash.health.stress.hot", "The last test reached {0}.", Format.temperature(r.maxTemperature ?? 0)),
                                     advice: isGPU ? L.s("dash.health.stress.gpuAdvice", "The graphics got too hot or gave wrong results under load. Keep the vents free; if it repeats, contact Apple service.")
                                                   : L.s("dash.health.stress.cpuAdvice", "The processor got too hot or made errors under load. Keep the vents free; if it repeats, contact Apple service."),
                                     actionTitle: open, action: action, tag: tag)
        }
        if !r.passed || (r.maxTemperature ?? 0) >= limits.warning {
            return HealthCheckResult(id: id, group: .hardware, title: title, severity: .warning,
                                     summary: r.maxTemperature.map { L.s("dash.health.stress.warm", "The last test ran hot ({0}).", Format.temperature($0)) }
                                        ?? L.s("dash.health.stress.failed", "The last test did not finish normally."),
                                     advice: L.s("dash.health.stress.warmAdvice", "Keep the vents free and run the test again on a hard surface."),
                                     actionTitle: open, action: action, tag: tag)
        }
        return HealthCheckResult(id: id, group: .hardware, title: title, severity: .ok,
                                 summary: L.s("dash.health.stress.ok", "Passed on {0}.", Format.date(r.date)), tag: tag)
    }

    static func memoryTestResult(record: TestRecord?, now: Date = Date()) -> HealthCheckResult {
        let id = prefix + "memory-test", title = L.s("dash.health.mem.title", "Memory test")
        let action = JumpAction.page(PageID.memory.rawValue, target: "test")
        guard let r = record else {
            return HealthCheckResult(id: id, group: .hardware, title: title, severity: .notTested,
                                     summary: L.s("dash.health.mem.none", "No memory test has been run yet."),
                                     actionTitle: L.s("dash.health.mem.open", "Open Memory"), action: action)
        }
        let tag = now.timeIntervalSince(r.date) > 30 * 86400 ? L.s("dash.health.oldTest", "OLD TEST") : nil
        if r.integrityErrors > 0 || !r.passed {
            return HealthCheckResult(id: id, group: .hardware, title: title, severity: .critical,
                                     summary: L.s("dash.health.mem.errors", "The last memory test found errors."),
                                     advice: L.s("dash.health.mem.advice", "Run Apple Diagnostics to confirm; memory is soldered, so a repair needs Apple service."),
                                     actionTitle: L.s("dash.health.mem.open", "Open Memory"), action: action, tag: tag)
        }
        return HealthCheckResult(id: id, group: .hardware, title: title, severity: .ok,
                                 summary: L.s("dash.health.mem.ok", "Passed on {0}.", Format.date(r.date)), tag: tag)
    }

    static func memoryPressureResult(_ m: MemoryStats?) -> HealthCheckResult {
        let id = prefix + "memory-pressure", title = L.s("dash.health.press.title", "Memory pressure")
        guard let m, m.totalBytes > 0 else {
            return HealthCheckResult(id: id, group: .hardware, title: title, severity: .notTested, summary: L.s("dash.health.notReadable", "Could not be read on this Mac."))
        }
        switch m.pressure {
        case .normal: return HealthCheckResult(id: id, group: .hardware, title: title, severity: .ok, summary: L.s("dash.health.press.ok", "Enough memory for what is open."))
        case .warning, .critical:
            return HealthCheckResult(id: id, group: .hardware, title: title, severity: m.pressure == .critical ? .critical : .warning,
                                     summary: L.s("dash.health.press.high", "Memory is under pressure; the Mac swaps to disk and slows down."),
                                     advice: L.s("dash.health.press.advice", "Close apps or browser tabs you do not need."),
                                     actionTitle: L.s("dash.health.mem.open", "Open Memory"), action: .page(PageID.memory.rawValue, target: nil))
        }
    }

    /// Kernel panics in the last 30 days (fallback when the Crashes module does not check them). nil = unreadable.
    static func panicsResult(panics: Int?) -> HealthCheckResult {
        let id = prefix + "panics", title = L.s("dash.health.panic.title", "Kernel panics (unexpected restarts)")
        let action = JumpAction.page(PageID.crashes.rawValue, target: nil)
        let open = L.s("dash.health.hw.open", "Open Crashes")
        guard let panics else {
            return HealthCheckResult(id: id, group: .system, title: title, severity: .notTested,
                                     summary: L.s("dash.health.hw.unreadable", "The diagnostic reports could not be read (an administrator account is needed)."))
        }
        if panics == 0 {
            return HealthCheckResult(id: id, group: .system, title: title, severity: .ok,
                                     summary: L.s("dash.health.panic.none", "No kernel panics in the last 30 days."))
        }
        return HealthCheckResult(id: id, group: .system, title: title, severity: panics >= 2 ? .critical : .warning,
                                 summary: L.s("dash.health.panic.found", "{0} kernel panic(s) in the last 30 days: the Mac restarted because of a serious error.", panics),
                                 advice: L.s("dash.health.panic.advice", "Install macOS updates and remove old drivers or extensions. Open the Crashes page to see what caused it."),
                                 actionTitle: open, action: action)
    }

    /// App crash reports in the last 30 days (fallback). Crashes of single apps are information unless there are many.
    static func crashesResult(crashes: Int) -> HealthCheckResult {
        let id = prefix + "crashes", title = L.s("dash.health.crash.title", "App crashes")
        if crashes == 0 {
            return HealthCheckResult(id: id, group: .system, title: title, severity: .ok,
                                     summary: L.s("dash.health.crash.none", "No app crash reports in the last 30 days."))
        }
        return HealthCheckResult(id: id, group: .system, title: title, severity: crashes > 10 ? .warning : .info,
                                 summary: L.s("dash.health.crash.found", "{0} app crash report(s) in the last 30 days.", crashes),
                                 advice: L.s("dash.health.crash.advice", "If one app keeps crashing, update or reinstall it. The Crashes page shows which apps."),
                                 actionTitle: L.s("dash.health.hw.open", "Open Crashes"), action: .page(PageID.crashes.rawValue, target: nil))
    }

    /// Third-party kernel extensions and system extensions waiting for approval (fallback; SMD Win "Drivers").
    static func extensionsResult(kexts: [String]?, systemExtensions: [SystemExtension]?) -> HealthCheckResult {
        let id = prefix + "extensions", title = L.s("dash.health.ext.title", "Drivers and extensions")
        let action = JumpAction.page(PageID.extensions.rawValue, target: nil)
        let open = L.s("dash.health.ext.open", "Open Extensions")
        guard kexts != nil || systemExtensions != nil else {
            return HealthCheckResult(id: id, group: .hardware, title: title, severity: .notTested, summary: L.s("dash.health.notReadable", "Could not be read on this Mac."))
        }
        let waiting = (systemExtensions ?? []).filter(\.waitingForUser)
        if !waiting.isEmpty {
            return HealthCheckResult(id: id, group: .hardware, title: title, severity: .warning,
                                     summary: L.s("dash.health.ext.waiting", "{0} system extension(s) wait for your approval: {1}.", waiting.count,
                                                  waiting.prefix(3).map(\.bundleID).joined(separator: ", ")),
                                     advice: L.s("dash.health.ext.waitingAdvice", "Allow them in System Settings > General > Login Items & Extensions, or remove the app that installed them."),
                                     actionTitle: L.s("dash.health.openSettings", "Open settings"), action: .url(SettingsPane.loginItems))
        }
        let k = kexts ?? []
        if !k.isEmpty {
            return HealthCheckResult(id: id, group: .hardware, title: title, severity: .info,
                                     summary: L.s("dash.health.ext.kexts", "{0} third-party kernel extension(s) loaded: {1}. They run with full rights; keep them up to date.",
                                                  k.count, k.prefix(3).joined(separator: ", ")),
                                     actionTitle: open, action: action)
        }
        return HealthCheckResult(id: id, group: .hardware, title: title, severity: .ok,
                                 summary: L.s("dash.health.ext.ok", "No third-party kernel extensions; no extension waits for approval."))
    }

    // MARK: - Definitions (I/O)

    static var definitions: [HealthCheckDefinition] {
        [
            HealthCheckDefinition(id: prefix + "sip", group: .security, order: 10, title: { L.s("dash.health.sip.title", "System Integrity Protection") }, timeout: 20) {
                async let csr = CommandRunner.run("/usr/bin/csrutil", ["status"], timeout: 5)
                async let ib = CommandRunner.run("/usr/sbin/system_profiler", ["-json", "SPiBridgeDataType"], timeout: 15)
                var f = SystemFacts()
                let ibr = await ib
                if ibr.ok, let d = ibr.stdout.data(using: .utf8) { SystemFactsReader.applyProfiler(d, to: &f) }
                return sipResult(sip: parseSIP((await csr).stdout), secureBoot: f.secureBoot)
            },
            HealthCheckDefinition(id: prefix + "filevault", group: .security, order: 20, title: { L.s("dash.health.fv.title", "FileVault disk encryption") }, timeout: 8) {
                fileVaultResult(on: parseFileVault((await CommandRunner.run("/usr/bin/fdesetup", ["status"], timeout: 5)).stdout), laptop: MachineInfo.current.isLaptop)
            },
            HealthCheckDefinition(id: prefix + "firewall", group: .security, order: 30, title: { L.s("dash.health.fw.title", "Firewall") }, timeout: 8) {
                let r = await CommandRunner.run("/usr/libexec/ApplicationFirewall/socketfilterfw", ["--getglobalstate"], timeout: 5)
                return firewallResult(parseFirewall(r.stdout), laptop: MachineInfo.current.isLaptop)
            },
            HealthCheckDefinition(id: prefix + "gatekeeper", group: .security, order: 40, title: { L.s("dash.health.gk.title", "Malware protection") }, timeout: 8) {
                let r = await CommandRunner.run("/usr/sbin/spctl", ["--status"], timeout: 5)
                let xp = xprotectInfo()
                return gatekeeperResult(enabled: parseGatekeeper(r.stdout + r.stderr), xprotectVersion: xp.version, xprotectDate: xp.date)
            },
            HealthCheckDefinition(id: prefix + "updates", group: .security, order: 50, title: { L.s("dash.health.su.title", "macOS updates") }, timeout: 5) {
                let d = NSDictionary(contentsOfFile: "/Library/Preferences/com.apple.SoftwareUpdate.plist") as? [String: Any]
                return updateResult(d.map(parseSoftwareUpdate))
            },
            HealthCheckDefinition(id: prefix + "management", group: .security, order: 60, title: { L.s("dash.health.mgmt.title", "Activation Lock and management") }, timeout: 20) {
                async let hw = CommandRunner.run("/usr/sbin/system_profiler", ["-json", "SPHardwareDataType"], timeout: 15)
                async let mdm = CommandRunner.run("/usr/bin/profiles", ["status", "-type", "enrollment"], timeout: 5)
                var f = SystemFacts()
                let h = await hw
                if h.ok, let d = h.stdout.data(using: .utf8) { SystemFactsReader.applyProfiler(d, to: &f) }
                return managementResult(activationLock: f.activationLock, mdm: SystemFactsReader.parseMDM((await mdm).stdout))
            },
            HealthCheckDefinition(id: prefix + "timemachine", group: .storage, order: 50, title: { L.s("dash.health.tm.title", "Backups (Time Machine)") }, timeout: 15) {
                let dest = await CommandRunner.run("/usr/bin/tmutil", ["destinationinfo"], timeout: 8)
                if dest.stdout.lowercased().contains("no destinations configured") { return timeMachineResult(.notConfigured) }
                let latest = await CommandRunner.run("/usr/bin/tmutil", ["latestbackup"], timeout: 8)
                return timeMachineResult(parseTimeMachine(destinationInfo: dest.stdout + dest.stderr, latest: latest.stdout, latestError: latest.stderr))
            },
            HealthCheckDefinition(id: prefix + "throttling", group: .hardware, order: 30, title: { L.s("dash.health.thr.title", "Processor slowdown") }, timeout: 8) {
                let therm = await CommandRunner.run("/usr/bin/pmset", ["-g", "therm"], timeout: 5)
                return throttlingResult(thermal: currentThermalPressure(), speedLimit: parseSpeedLimit(therm.stdout))
            },
            HealthCheckDefinition(id: prefix + "hardware-errors", group: .hardware, order: 80, title: { L.s("dash.health.hw.title", "Hardware errors") }, timeout: 10) {
                hardwareErrorsResult(reports: scanHardwareReports())
            },
            HealthCheckDefinition(id: prefix + "apple-diagnostics", group: .hardware, order: 90, title: { L.s("dash.health.ad.title", "Apple Diagnostics") }, timeout: 2) {
                appleDiagnosticsResult()
            },
            HealthCheckDefinition(id: prefix + "uptime", group: .system, order: 20, title: { L.s("dash.health.up.title", "Uptime") }, timeout: 2) {
                uptimeResult(uptime: MachineInfo.current.uptime)
            },
            HealthCheckDefinition(id: prefix + "network-errors", group: .system, order: 60, title: { L.s("dash.health.net.title", "Network adapter errors") }, timeout: 8) {
                let r = await CommandRunner.run("/usr/sbin/netstat", ["-i", "-n"], timeout: 5)
                return networkErrorsResult(r.ok ? parseNetstat(r.stdout) : nil)
            },
            HealthCheckDefinition(id: prefix + "time-sync", group: .system, order: 70, title: { L.s("dash.health.time.title", "Time sync") }, timeout: 8) {
                let r = await CommandRunner.run("/usr/bin/sntp", ["-t", "2", "time.apple.com"], timeout: 6)
                return timeSyncResult(offset: parseSntpOffset(r.stdout))
            },
            // Slow: runs last (the runner starts checks with long timeouts after the others).
            HealthCheckDefinition(id: prefix + "log-faults", group: .system, order: 90, title: { L.s("dash.health.log.title", "System log faults") }, timeout: 40) {
                guard CommandRunner.isAdminUser else { return logFaultsResult(admin: false, output: nil, timedOut: false) }
                let r = await CommandRunner.run("/usr/bin/log", ["show", "--last", "1h", "--predicate", "messageType == fault", "--style", "compact"],
                                                timeout: 35, maxOutputBytes: 32 * 1024 * 1024)
                return logFaultsResult(admin: true, output: r.stdout, timedOut: r.timedOut)
            },
        ]
    }

    /// Checks used only when no other module contributes a check whose id contains `token`
    /// (thermal-stress and benchmark-memory normally own these).
    static var fallbackDefinitions: [(token: String, definition: HealthCheckDefinition)] {
        [
            ("stress", HealthCheckDefinition(id: prefix + "cpu-load", group: .hardware, order: 20, title: { L.s("dash.health.stress.cpuTitle", "Processor under load") }, timeout: 3) {
                stressResult(kind: "cpu-stress", record: TestResultStore.shared.latest(kind: "cpu-stress") ?? TestResultStore.shared.latest(kind: "system-stress"), limits: ThermalLimits.cpu)
            }),
            ("stress", HealthCheckDefinition(id: prefix + "gpu-load", group: .hardware, order: 25, title: { L.s("dash.health.stress.gpuTitle", "Graphics under load") }, timeout: 3) {
                stressResult(kind: "gpu-stress", record: TestResultStore.shared.latest(kind: "gpu-stress") ?? TestResultStore.shared.latest(kind: "system-stress"), limits: ThermalLimits.gpu)
            }),
            ("memory-test|benchmark-memory.lasttest", HealthCheckDefinition(id: prefix + "memory-test", group: .hardware, order: 40, title: { L.s("dash.health.mem.title", "Memory test") }, timeout: 3) {
                memoryTestResult(record: TestResultStore.shared.latest(kind: "memory-test"))
            }),
            ("pressure", HealthCheckDefinition(id: prefix + "memory-pressure", group: .hardware, order: 45, title: { L.s("dash.health.press.title", "Memory pressure") }, timeout: 3) {
                let m = await MainActor.run { SensorHub.shared.latest?.memory }
                return memoryPressureResult(m)
            }),
            ("panic", HealthCheckDefinition(id: prefix + "panics", group: .system, order: 40, title: { L.s("dash.health.panic.title", "Kernel panics (unexpected restarts)") }, timeout: 10) {
                panicsResult(panics: scanStability()?.panics)
            }),
            ("crash", HealthCheckDefinition(id: prefix + "crashes", group: .system, order: 45, title: { L.s("dash.health.crash.title", "App crashes") }, timeout: 10) {
                crashesResult(crashes: DashboardHealthScore.stabilityCounts(DashboardHealthScore.scanReports()).crashes)
            }),
            ("extension|kext", HealthCheckDefinition(id: prefix + "extensions", group: .hardware, order: 70, title: { L.s("dash.health.ext.title", "Drivers and extensions") }, timeout: 20) {
                async let km = CommandRunner.run("/usr/bin/kmutil", ["showloaded", "--list-only"], timeout: 15)
                async let se = CommandRunner.run("/usr/bin/systemextensionsctl", ["list"], timeout: 8)
                let k = await km, s = await se
                return extensionsResult(kexts: k.ok || !k.stdout.isEmpty ? parseThirdPartyKexts(k.stdout) : nil,
                                        systemExtensions: s.ok ? parseSystemExtensions(s.stdout) : nil)
            }),
        ]
    }

    // MARK: - I/O helpers

    static func currentThermalPressure() -> ThermalPressure {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return .nominal
        case .fair: return .fair
        case .serious: return .serious
        case .critical: return .critical
        @unknown default: return .nominal
        }
    }

    static func xprotectInfo() -> (version: String?, date: Date?) {
        let candidates = ["/Library/Apple/System/Library/CoreServices/XProtect.bundle/Contents/Info.plist",
                          "/Library/Apple/System/Library/CoreServices/XProtect.app/Contents/Info.plist"]
        for path in candidates {
            guard let d = NSDictionary(contentsOfFile: path) as? [String: Any] else { continue }
            let version = (d["CFBundleShortVersionString"] as? String) ?? (d["CFBundleVersion"] as? String)
            let date = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
            return (version, date)
        }
        return (nil, nil)
    }

    /// Panic and crash counts of the last 30 days; nil when the system DiagnosticReports folder (where panics are
    /// written) cannot be listed (non-admin users).
    static func scanStability() -> (panics: Int, crashes: Int)? {
        guard (try? FileManager.default.contentsOfDirectory(atPath: "/Library/Logs/DiagnosticReports")) != nil else { return nil }
        return DashboardHealthScore.stabilityCounts(DashboardHealthScore.scanReports())
    }

    /// Hardware-error reports of the last 30 days in the system and user DiagnosticReports folders.
    /// nil when the system folder cannot be listed (non-admin users).
    static func scanHardwareReports(now: Date = Date()) -> [String]? {
        let fm = FileManager.default
        let folders = [URL(fileURLWithPath: "/Library/Logs/DiagnosticReports"),
                       fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/DiagnosticReports")]
        var items: [(name: String, date: Date)] = []
        var readable = false
        for folder in folders {
            for sub in [folder, folder.appendingPathComponent("Retired")] {
                guard let list = try? fm.contentsOfDirectory(at: sub, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles]) else { continue }
                readable = true
                for url in list {
                    let d = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                    items.append((url.lastPathComponent, d))
                }
            }
        }
        return readable ? hardwareErrorReports(items, since: now.addingTimeInterval(-30 * 86400)) : nil
    }
}
