import SwiftUI
import CoreWLAN
import CheckupCore

/// MTU discovery with don't-fragment pings (pure search; the prober is injected so tests use a fake).
enum MTUSearch {
    static let header = 28            // IPv4 20 + ICMP 8
    static let minPayload = 548       // 576 - 28
    static let maxPayload = 1472      // 1500 - 28

    /// Largest payload in `low...high` for which `probe` succeeds, as MTU (payload + 28). nil when even `low` fails.
    static func search(low: Int = minPayload, high: Int = maxPayload, probe: (Int) -> Bool) -> Int? {
        if probe(high) { return high + header }
        guard probe(low) else { return nil }
        var lo = low, hi = high          // lo passes, hi fails
        while hi - lo > 1 {
            let mid = (lo + hi) / 2
            if probe(mid) { lo = mid } else { hi = mid }
        }
        return lo + header
    }

    /// Verdict wording as in SMD Win.
    static func quality(_ mtu: Int) -> (Severity, String) {
        if mtu >= 1500 { return (.ok, L.s("net.fix.mtu.excellent", "Excellent (standard)")) }
        if mtu >= 1400 { return (.info, L.s("net.fix.mtu.reduced", "Slightly reduced (VPN/tunnel?)")) }
        return (.warning, L.s("net.fix.mtu.low", "Low — may affect performance"))
    }
}

/// Pure helpers for the quick fixes (unit-tested).
enum QuickFixPlan {
    static let sysConfigFolder = "/Library/Preferences/SystemConfiguration"
    static let resetFiles = ["preferences.plist", "NetworkInterfaces.plist", "com.apple.wifi.message-tracer.plist", "com.apple.airport.preferences.plist"]

    static let flushCommands = [CommandRunner.shellCommand("/usr/bin/dscacheutil", ["-flushcache"]),
                                CommandRunner.shellCommand("/usr/bin/killall", ["-HUP", "mDNSResponder"])]

    static func renewCommand(interface: String) -> String {
        CommandRunner.shellCommand("/usr/sbin/ipconfig", ["set", interface, "DHCP"])
    }

    /// `ipconfig getpacket <if>` prints the DHCP packet when the interface got its address by DHCP.
    static func usesDHCP(getpacketOutput: String) -> Bool {
        getpacketOutput.contains("yiaddr") || getpacketOutput.contains("server_identifier")
    }

    /// Lease time in seconds from `ipconfig getpacket` ("lease_time (uint32): 0x15180").
    static func leaseSeconds(getpacketOutput: String) -> Int? {
        for l in getpacketOutput.split(separator: "\n") where l.hasPrefix("lease_time") {
            guard let v = l.split(separator: ":").last?.trimmingCharacters(in: .whitespaces) else { continue }
            if v.hasPrefix("0x") { return Int(v.dropFirst(2), radix: 16) }
            return Int(v)
        }
        return nil
    }

    static func backupFolder(date: Date) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyyMMdd-HHmmss"
        return "\(sysConfigFolder)/MacCheckup-Backup-\(f.string(from: date))"
    }

    /// Moves the network preference files into the backup folder (macOS rebuilds them at the next restart).
    static func resetScript(backup: String) -> String {
        var lines = [CommandRunner.shellCommand("/bin/mkdir", ["-p", backup])]
        for f in resetFiles {
            let src = "\(sysConfigFolder)/\(f)"
            lines.append("if [ -e \(CommandRunner.shellQuote(src)) ]; then \(CommandRunner.shellCommand("/bin/mv", [src, backup + "/"])); fi")
        }
        return lines.joined(separator: "; ")
    }

    /// Copies the saved files back (Revert).
    static func restoreScript(backup: String) -> String {
        resetFiles.map { f in
            let src = "\(backup)/\(f)"
            return "if [ -e \(CommandRunner.shellQuote(src)) ]; then \(CommandRunner.shellCommand("/bin/cp", ["-p", src, sysConfigFolder + "/"])); fi"
        }.joined(separator: "; ")
    }
}

@MainActor
final class QuickFixStore: ObservableObject {
    static let shared = QuickFixStore()
    static let resetKind = "network.netreset"

    @Published private(set) var status = ""
    @Published private(set) var statusSeverity: Severity = .info
    @Published private(set) var busy: String?
    @Published private(set) var mtuResult: (mtu: Int, severity: Severity, text: String)?
    @Published private(set) var configuredMTU: Int?

    private var tool: String { L.s("net.tab.fixes", "Quick fixes") }

    private func say(_ text: String, _ sev: Severity = .ok) { status = text; statusSeverity = sev }

    func flushDNS() {
        guard Confirm.ask(title: L.s("net.fix.flush.title", "Flush DNS"),
                          message: L.s("net.fix.flush.confirm", "Clear the saved names? Websites may take a moment longer to open the first time afterwards. macOS asks for an administrator password."),
                          details: QuickFixPlan.flushCommands, confirmTitle: L.s("net.fix.flush.button", "Flush DNS")) else { return }
        busy = "flush"
        Task {
            let r = await CommandRunner.runAdmin(script: QuickFixPlan.flushCommands.joined(separator: "; "),
                                                 prompt: L.s("net.fix.prompt", "Mac Checkup wants to repair the network connection."))
            busy = nil
            if r.cancelledByUser { return }
            if r.ok {
                say(L.s("net.fix.flush.done", "DNS flushed"))
                ActivityLog.shared.add(tool: tool, note: L.s("net.fix.flush.done", "DNS flushed"))
            } else {
                say(L.s("net.fix.failed", "The repair did not run: {0}", r.stderr.isEmpty ? "exit \(r.exitCode)" : r.stderr), .warning)
                ActivityLog.shared.add(tool: tool, note: L.s("net.fix.flush.title", "Flush DNS"), kind: .warn)
            }
        }
    }

    func renewDHCP() {
        guard let iface = SystemNetwork.globalIPv4().interface else {
            say(L.s("net.fix.noInterface", "No active network interface — connect to a network first."), .warning); return
        }
        busy = "renew"
        Task {
            let packet = await CommandRunner.run("/usr/sbin/ipconfig", ["getpacket", iface], timeout: 5)
            busy = nil
            guard QuickFixPlan.usesDHCP(getpacketOutput: packet.stdout) else {
                say(L.s("net.fix.renew.manual", "{0} uses a manually set address (no DHCP), so there is no lease to renew. Change it in Network settings if needed.", iface), .info)
                return
            }
            let cmd = QuickFixPlan.renewCommand(interface: iface)
            guard Confirm.ask(title: L.s("net.fix.renew.title", "Renew DHCP lease"),
                              message: L.s("net.fix.renew.confirm", "Asks the router for a new address for {0}. The connection drops for a few seconds. macOS asks for an administrator password.", iface),
                              details: [cmd], confirmTitle: L.s("net.fix.renew.button", "Renew")) else { return }
            busy = "renew"
            let r = await CommandRunner.runAdmin(script: cmd, prompt: L.s("net.fix.prompt", "Mac Checkup wants to repair the network connection."))
            busy = nil
            if r.cancelledByUser { return }
            if r.ok {
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                let ip = await InterfaceCollector.collectAsync(includeMedia: false).first { $0.id == iface }?.ipv4.first
                say(L.s("net.fix.renew.done", "Lease renewed — {0} now has {1}.", iface, ip ?? "—"), ip == nil ? .warning : .ok)
                ActivityLog.shared.add(tool: tool, note: L.s("net.fix.renew.title", "Renew DHCP lease") + " (\(iface))")
            } else {
                say(L.s("net.fix.failed", "The repair did not run: {0}", r.stderr.isEmpty ? "exit \(r.exitCode)" : r.stderr), .warning)
                ActivityLog.shared.add(tool: tool, note: L.s("net.fix.renew.title", "Renew DHCP lease"), kind: .warn)
            }
        }
    }

    /// Level 1 reset: turn Wi-Fi off and on (no admin).
    func cycleWiFi() {
        guard let wifi = CWWiFiClient.shared().interface(), wifi.powerOn() else {
            say(L.s("net.fix.cycle.noWifi", "Wi-Fi is off or missing — for a cable connection, unplug the cable for 10 seconds and plug it in again."), .info); return
        }
        guard Confirm.ask(title: L.s("net.fix.cycle.title", "Turn Wi-Fi off and on"),
                          message: L.s("net.fix.cycle.confirm", "The Wi-Fi connection drops for about 10 seconds and reconnects to the same network."),
                          details: ["CWInterface.setPower(false) → setPower(true)"], confirmTitle: L.s("net.fix.cycle.button", "Restart Wi-Fi")) else { return }
        busy = "cycle"
        Task {
            let ok = await Task.detached { () -> Bool in
                do { try wifi.setPower(false); usleep(2_000_000); try wifi.setPower(true); return true } catch { return false }
            }.value
            if ok { try? await Task.sleep(nanoseconds: 6_000_000_000) }
            busy = nil
            if ok {
                say(L.s("net.fix.cycle.done", "Wi-Fi restarted."))
                ActivityLog.shared.add(tool: tool, note: L.s("net.fix.cycle.title", "Turn Wi-Fi off and on"))
            } else {
                // make sure Wi-Fi is not left off
                try? wifi.setPower(true)
                say(L.s("net.fix.cycle.failed", "macOS did not allow switching Wi-Fi from here — use the Wi-Fi menu in the menu bar."), .warning)
            }
        }
    }

    /// Level 2 reset (advanced, admin): move the network preference files aside; macOS rebuilds them at restart.
    func advancedReset() {
        let backup = QuickFixPlan.backupFolder(date: Date())
        let script = QuickFixPlan.resetScript(backup: backup)
        let files = QuickFixPlan.resetFiles.map { "\(QuickFixPlan.sysConfigFolder)/\($0)" }
        guard Confirm.ask(title: L.s("net.fix.reset.title", "Reset network settings"),
                          message: L.s("net.fix.reset.confirm", "Moves these files to a backup folder. macOS rebuilds them at the next restart: saved network locations, manual addresses, the service order and the list of known Wi-Fi networks are reset; you may need to re-enter Wi-Fi passwords. Needs a restart afterwards. You can undo it from Tools > History."),
                          details: files + [L.s("net.fix.reset.backup", "Backup: {0}", backup)],
                          confirmTitle: L.s("net.fix.reset.button", "Reset"), destructive: true) else { return }
        let key = "network.netreset"
        _ = ChangeJournal.shared.record(ChangeRecord(key: key, module: NetworkModule.id, kind: Self.resetKind,
                                                     title: L.s("net.fix.reset.title", "Reset network settings"), detail: backup,
                                                     original: .object(["backup": .string(backup)]), applied: .string("reset"), needsAdmin: true))
        busy = "reset"
        Task {
            let r = await CommandRunner.runAdmin(script: script, prompt: L.s("net.fix.prompt", "Mac Checkup wants to repair the network connection."))
            busy = nil
            if r.cancelledByUser { ChangeJournal.shared.forget(key: key); return }
            let moved = !FileManager.default.fileExists(atPath: "\(QuickFixPlan.sysConfigFolder)/preferences.plist")
            if r.ok && moved {
                say(L.s("net.fix.reset.done", "Network settings reset. Restart the Mac to finish."), .warning)
                ActivityLog.shared.add(tool: tool, note: L.s("net.fix.reset.title", "Reset network settings"), kind: .warn)
            } else {
                if !moved { ChangeJournal.shared.forget(key: key) }
                say(L.s("net.fix.failed", "The repair did not run: {0}", r.stderr.isEmpty ? "exit \(r.exitCode)" : r.stderr), .warning)
            }
        }
    }

    nonisolated static func revertReset(_ record: ChangeRecord) async -> Bool {
        guard let backup = record.original["backup"]?.stringValue, backup.hasPrefix(QuickFixPlan.sysConfigFolder + "/MacCheckup-Backup-") else { return false }
        let r = await CommandRunner.runAdmin(script: QuickFixPlan.restoreScript(backup: backup),
                                             prompt: L.s("net.fix.prompt", "Mac Checkup wants to repair the network connection."))
        if r.ok {
            await MainActor.run {
                ActivityLog.shared.add(tool: L.s("net.tab.fixes", "Quick fixes"), note: L.s("net.fix.reset.reverted", "Network settings restored — restart the Mac to use them."))
            }
        }
        return r.ok
    }

    func testMTU() {
        busy = "mtu"; mtuResult = nil
        say(L.s("net.fix.mtu.testing", "Testing MTU…"), .info)
        let iface = SystemNetwork.globalIPv4().interface
        Task {
            if let iface {
                let r = await CommandRunner.run("/usr/sbin/networksetup", ["-getMTU", iface], timeout: 5)
                if let m = NetworksetupParser.mtu(r.stdout) { configuredMTU = m } else { configuredMTU = await InterfaceCollector.collectAsync(includeMedia: false).first { $0.id == iface }?.mtu }
            }
            let mtu = await Task.detached { () -> Int? in
                MTUSearch.search { size in
                    for _ in 0..<2 { if case .reply = ICMPPinger.ping("8.8.8.8", timeout: 1.5, payloadSize: size, dontFragment: true) { return true } }
                    return false
                }
            }.value
            busy = nil
            if let mtu {
                let q = MTUSearch.quality(mtu)
                mtuResult = (mtu, q.0, q.1)
                say(L.s("net.fix.mtu.result", "Optimal MTU: {0} bytes — {1}", mtu, q.1), q.0)
                ActivityLog.shared.add(tool: tool, note: L.s("net.fix.mtu.result", "Optimal MTU: {0} bytes — {1}", mtu, q.1), kind: .info)
            } else {
                say(L.s("net.fix.mtu.failed", "Test failed — 8.8.8.8 did not answer. Check the internet connection."), .warning)
            }
        }
    }
}

struct QuickFixesTool: View {
    @ObservedObject private var store = QuickFixStore.shared
    @ObservedObject private var journal = ChangeJournal.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ToolIntro(title: L.s("net.fix.title", "Quick fixes"), text: L.s("net.fix.intro", "Common repairs for a connection that misbehaves. Each one asks first and says what happens.")) {
                Button(L.s("net.action.networkSettings", "Network Settings")) { SettingsPane.open(SettingsPane.network) }
            }
            if !store.status.isEmpty { VerdictLine(severity: store.statusSeverity, text: store.status) }
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                card(L.s("net.fix.flush.title", "Flush DNS"),
                     L.s("net.fix.flush.text", "Clears the saved names. Helps when a site opens on one device but not on this one."),
                     admin: true, id: "flush", button: L.s("net.fix.flush.button", "Flush DNS")) { store.flushDNS() }
                card(L.s("net.fix.renew.title", "Renew DHCP lease"),
                     L.s("net.fix.renew.text", "Asks the router for a new address. The connection drops for a few seconds."),
                     admin: true, id: "renew", button: L.s("net.fix.renew.button", "Renew")) { store.renewDHCP() }
                card(L.s("net.fix.cycle.title", "Turn Wi-Fi off and on"),
                     L.s("net.fix.cycle.text", "The Mac analog of resetting the network stack: reconnects Wi-Fi from scratch. No password needed."),
                     admin: false, id: "cycle", button: L.s("net.fix.cycle.button", "Restart Wi-Fi")) { store.cycleWiFi() }
                mtuCard
            }
            SectionCard(L.s("net.fix.reset.title", "Reset network settings"), subtitle: L.s("net.fix.reset.sub", "Advanced — only when nothing else helps"), alert: .warning) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(L.s("net.fix.reset.text", "macOS has no Winsock reset. The closest repair moves the network preference files aside so macOS rebuilds them at the next restart. Saved locations and manual settings are lost; a backup is kept so you can undo it."))
                        .font(.callout)
                    HStack {
                        Button(L.s("net.fix.reset.button", "Reset")) { store.advancedReset() }.disabled(store.busy != nil)
                        if let rec = journal.record(forKey: "network.netreset") {
                            Button(L.s("net.undo", "Undo")) { Task { _ = await ChangeJournal.shared.revert(rec.id) } }
                        }
                        if store.busy == "reset" { ProgressView().controlSize(.small) }
                        Spacer()
                        Label(L.s("net.fix.admin", "Administrator password"), systemImage: "lock").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func card(_ title: String, _ text: String, admin: Bool, id: String, button: String, action: @escaping () -> Void) -> some View {
        SectionCard(title) {
            VStack(alignment: .leading, spacing: 8) {
                Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button(button, action: action).disabled(store.busy != nil)
                    if store.busy == id { ProgressView().controlSize(.small) }
                    Spacer()
                    if admin { Label(L.s("net.fix.admin", "Administrator password"), systemImage: "lock").font(.caption).foregroundStyle(.secondary) }
                }
            }
        }
    }

    private var mtuCard: some View {
        SectionCard(L.s("net.fix.mtu.title", "MTU test")) {
            VStack(alignment: .leading, spacing: 8) {
                Text(L.s("net.fix.mtu.text", "Finds the largest packet size the connection carries without splitting it.")).font(.callout)
                if let r = store.mtuResult {
                    Text(L.s("net.fix.mtu.result", "Optimal MTU: {0} bytes — {1}", r.mtu, r.text)).fontWeight(.semibold)
                }
                if let c = store.configuredMTU {
                    Text(L.s("net.fix.mtu.configured", "Configured on the interface: {0} bytes", c)).font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    Button(L.s("net.fix.mtu.button", "Test MTU")) { store.testMTU() }.disabled(store.busy != nil)
                    if store.busy == "mtu" { ProgressView().controlSize(.small) }
                }
            }
        }
    }
}
