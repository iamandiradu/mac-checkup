import Foundation
import Security
import CheckupCore

/// A third-party system extension or kernel extension.
public struct ExtensionItem: Identifiable, Equatable, Sendable, Codable {
    public enum Kind: String, Sendable, Codable { case driverKit, network, endpointSecurity, systemOther, kext }
    public enum Status: String, Sendable, Codable { case active, waitingApproval, disabled, terminated, failed, notLoaded, intelOnly, unsigned }

    public var id: String { bundleID }
    public var bundleID: String
    public var name: String
    public var version: String
    public var teamID: String?
    public var signer: String?
    public var kind: Kind
    public var status: Status
    public var rawState: String?
    public var path: String?
    public var ownerApp: String?
    public var architectures: [String] = []

    public var isProblem: Bool { status != .active }

    public var kindLabel: String {
        switch kind {
        case .driverKit: return L.s("diag.ext.kind.driverKit", "Driver (DriverKit)")
        case .network: return L.s("diag.ext.kind.network", "Network extension")
        case .endpointSecurity: return L.s("diag.ext.kind.endpoint", "Security software (Endpoint Security)")
        case .systemOther: return L.s("diag.ext.kind.system", "System extension")
        case .kext: return L.s("diag.ext.kind.kext", "Kernel extension (legacy)")
        }
    }

    public var statusText: String {
        switch status {
        case .active: return L.s("diag.ext.status.active", "Active")
        case .waitingApproval: return L.s("diag.ext.status.waiting", "Waiting for your approval in System Settings")
        case .disabled: return L.s("diag.ext.status.disabled", "Turned off")
        case .terminated: return L.s("diag.ext.status.terminated", "Stopped, will be removed at the next restart")
        case .failed: return L.s("diag.ext.status.failed", "Failed to start")
        case .notLoaded: return L.s("diag.ext.status.notLoaded", "Installed but not loaded (blocked on Apple silicon unless security is reduced)")
        case .intelOnly: return L.s("diag.ext.status.intel", "Made for Intel Macs only, it can never load on this Mac")
        case .unsigned: return L.s("diag.ext.status.unsigned", "Signature missing or not valid")
        }
    }

    public var severity: Severity {
        switch status {
        case .active: return .ok
        case .waitingApproval, .disabled, .terminated, .notLoaded: return .warning
        case .failed, .intelOnly, .unsigned: return .critical
        }
    }
}

public struct ExtensionInventory: Sendable {
    public var extensions: [ExtensionItem]
    public var devices: [DeviceInfo]
    public var loadedThirdPartyKexts: [LoadedKext]
    public var sipEnabled: Bool?
    public var macOSVersion: String
    public var date = Date()

    public var problems: [ExtensionItem] { extensions.filter(\.isProblem) }
    public var deviceProblems: [DeviceInfo] { devices.filter { $0.problem != nil } }
}

public enum ExtensionCollector {
    public static func collect() async -> ExtensionInventory {
        async let sysext = CommandRunner.run("/usr/bin/systemextensionsctl", ["list"], timeout: 20)
        async let kmutil = CommandRunner.run("/usr/bin/kmutil", ["showloaded", "--list-only"], timeout: 30)
        async let sp = CommandRunner.run("/usr/sbin/system_profiler", ["-json", "SPUSBDataType", "SPUSBHostDataType", "SPThunderboltDataType", "SPBluetoothDataType"], timeout: 40)
        async let csr = CommandRunner.run("/usr/bin/csrutil", ["status"], timeout: 10)
        let (s, k, p, c) = await (sysext, kmutil, sp, csr)

        let rows = ExtensionParsers.systemExtensions(s.stdout)
        let loaded = ExtensionParsers.loadedKexts(k.stdout)
        let owners = ownerIndex()
        var items: [ExtensionItem] = rows.map { r in
            var it = ExtensionItem(bundleID: r.bundleID, name: r.name, version: r.version, teamID: r.teamID == "-" ? nil : r.teamID,
                                   kind: kind(category: r.category), status: status(r), rawState: r.state)
            it.ownerApp = owners[r.bundleID]
            return it
        }
        // Legacy kernel extensions on disk.
        let loadedIDs = Set(loaded.map(\.bundleID))
        for dir in ["/Library/Extensions", "/Library/StagedExtensions/Library/Extensions"] {
            for url in (try? FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: dir), includingPropertiesForKeys: nil)) ?? [] where url.pathExtension == "kext" {
                guard let info = NSDictionary(contentsOf: url.appendingPathComponent("Contents/Info.plist")) as? [String: Any],
                      let bid = info["CFBundleIdentifier"] as? String, !bid.hasPrefix("com.apple."),
                      !items.contains(where: { $0.bundleID == bid }) else { continue }
                var it = ExtensionItem(bundleID: bid, name: info["CFBundleName"] as? String ?? url.deletingPathExtension().lastPathComponent,
                                       version: info["CFBundleShortVersionString"] as? String ?? info["CFBundleVersion"] as? String ?? "",
                                       kind: .kext, status: loadedIDs.contains(bid) ? .active : .notLoaded)
                it.path = url.path
                if let exe = info["CFBundleExecutable"] as? String {
                    let exeURL = url.appendingPathComponent("Contents/MacOS/\(exe)")
                    if let h = try? FileHandle(forReadingFrom: exeURL) {
                        it.architectures = ExtensionParsers.architectures((try? h.read(upToCount: 4096)) ?? Data())
                        try? h.close()
                    }
                }
                if !it.architectures.isEmpty && !it.architectures.contains(where: { $0.hasPrefix("arm64") }) { it.status = .intelOnly }
                let sig = signature(url)
                it.teamID = sig.team; it.signer = sig.signer
                if !sig.valid && it.status == .active { it.status = .unsigned } else if !sig.valid && it.status == .notLoaded { it.status = .unsigned }
                items.append(it)
            }
        }
        // Loaded third-party kexts not found on disk (for example inside app bundles).
        for kx in loaded where kx.isThirdParty && !items.contains(where: { $0.bundleID == kx.bundleID }) {
            items.append(ExtensionItem(bundleID: kx.bundleID, name: kx.bundleID, version: kx.version, kind: .kext, status: .active))
        }
        var devices: [DeviceInfo] = []
        if let data = p.stdout.data(using: .utf8), let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            devices = ExtensionParsers.usbDevices(json) + ExtensionParsers.thunderbolt(json) + ExtensionParsers.bluetooth(json)
        }
        let sip: Bool? = c.stdout.contains("enabled") ? true : c.stdout.contains("disabled") ? false : nil
        let osv = ProcessInfo.processInfo.operatingSystemVersion
        let build = Sysctl.string("kern.osversion") ?? ""
        items.sort { ($0.isProblem ? 0 : 1, $0.name.lowercased()) < ($1.isProblem ? 0 : 1, $1.name.lowercased()) }
        return ExtensionInventory(extensions: items, devices: devices, loadedThirdPartyKexts: loaded.filter(\.isThirdParty),
                                  sipEnabled: sip, macOSVersion: "macOS \(osv.majorVersion).\(osv.minorVersion).\(osv.patchVersion) (\(build))")
    }

    static func kind(category: String) -> ExtensionItem.Kind {
        let c = category.lowercased()
        if c.contains("driver") { return .driverKit }
        if c.contains("network") { return .network }
        if c.contains("endpoint") { return .endpointSecurity }
        return .systemOther
    }

    static func status(_ r: SystemExtensionRow) -> ExtensionItem.Status {
        if r.needsApproval { return .waitingApproval }
        if r.isTerminated { return .terminated }
        if r.isFailed { return .failed }
        if !r.enabled { return .disabled }
        return .active
    }

    /// bundle id of an embedded system extension → owning app path.
    static func ownerIndex() -> [String: String] {
        var map: [String: String] = [:]
        let fm = FileManager.default
        for root in ["/Applications", "/Applications/Utilities", NSHomeDirectory() + "/Applications"] {
            for app in (try? fm.contentsOfDirectory(atPath: root)) ?? [] where app.hasSuffix(".app") {
                let dir = "\(root)/\(app)/Contents/Library/SystemExtensions"
                for ext in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] where ext.hasSuffix(".systemextension") {
                    let plist = "\(dir)/\(ext)/Contents/Info.plist"
                    let bid = (NSDictionary(contentsOfFile: plist)?["CFBundleIdentifier"] as? String) ?? String(ext.dropLast(".systemextension".count))
                    map[bid] = "\(root)/\(app)"
                }
            }
        }
        return map
    }

    /// Code signature check (team id, first authority, validity).
    static func signature(_ url: URL) -> (valid: Bool, team: String?, signer: String?) {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code else { return (false, nil, nil) }
        let valid = SecStaticCodeCheckValidity(code, [], nil) == errSecSuccess
        var info: CFDictionary?
        SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info)
        let d = info as? [String: Any] ?? [:]
        let team = d[kSecCodeInfoTeamIdentifier as String] as? String
        var signer: String?
        if let certs = d[kSecCodeInfoCertificates as String] as? [SecCertificate], let first = certs.first {
            signer = SecCertificateCopySubjectSummary(first) as String?
        }
        return (valid, team, signer)
    }
}

/// Keeps the inventory across navigation.
public final class ExtensionStore: ObservableObject {
    public static let shared = ExtensionStore()
    @Published public private(set) var state: LoadState<ExtensionInventory> = .loading
    @Published public private(set) var inventory: ExtensionInventory?
    private var loadedOnce = false
    private var task: Task<Void, Never>?

    public func loadIfNeeded() { if !loadedOnce { reload() } }

    public func reload() {
        loadedOnce = true
        task?.cancel()
        state = .loading
        task = Task {
            let inv = await ExtensionCollector.collect()
            await MainActor.run {
                self.inventory = inv
                self.state = .loaded(inv)
            }
        }
    }
}
