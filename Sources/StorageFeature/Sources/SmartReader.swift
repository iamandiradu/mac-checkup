import Foundation
import CheckupCore

/// Chooses the best SMART source per disk: the NVMe SMART plug-in, the ATA SMART plug-in, then smartctl (when
/// installed), then the SMART dictionary `diskutil info` exposes, then the pass/fail status only.
public enum SmartReader {
    public static let smartctlCandidates = ["/opt/homebrew/bin/smartctl", "/usr/local/bin/smartctl",
                                            "/opt/homebrew/sbin/smartctl", "/usr/local/sbin/smartctl"]

    /// Installed smartctl, if any (checked each call: the user may install it while the app runs).
    public static var smartctlPath: String? {
        smartctlCandidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Device types tried for USB bridges, only after the normal form failed (SMD Win SmartctlService order).
    static let bridgeTypes = ["sat", "sntjmicron", "sntasmedia", "sntrealtek"]

    /// Runs smartctl for one whole disk. Returns the data or smartctl's own reason.
    public static func smartctl(bsd: String, usb: Bool) -> (data: SmartData?, reason: String?) {
        guard DiskutilParser.isWholeDiskName(bsd), let tool = smartctlPath else { return (nil, nil) }
        var lastReason: String?
        let forms: [[String]] = [["-a", "-j", "/dev/" + bsd]] + (usb ? bridgeTypes.map { ["-a", "-j", "-d", $0, "/dev/" + bsd] } : [])
        for args in forms {
            let r = CommandRunner.runSync(tool, args, timeout: 20)
            let data = Data(r.stdout.utf8)
            if let s = SmartctlParser.parse(data), s.hasDetail || s.overallOK != nil { return (s, nil) }
            lastReason = SmartctlParser.failureMessage(data) ?? (r.stderr.isEmpty ? nil : r.stderr)
        }
        return (nil, lastReason)
    }

    /// Fills `smart` for every disk (blocking; call off the main thread).
    public static func enrich(_ disks: inout [PhysicalDisk]) {
        let nvme = NVMeSMARTReader.readAll()
        let ata = ATASMARTReader.readAll()
        let hasSmartctl = smartctlPath != nil
        for i in disks.indices {
            let id = disks[i].id
            let diskutilSmart = disks[i].smart
            if let r = nvme[id] {
                var s = r.smart
                s.overallOK = diskutilSmart?.overallOK
                if let ident = r.identify {
                    if disks[i].serial == nil, !ident.serial.isEmpty { disks[i].serial = ident.serial }
                    if disks[i].firmware == nil, !ident.firmware.isEmpty { disks[i].firmware = ident.firmware }
                    s.selfTest = SelfTestInfo(supported: ident.supportsSelfTest && hasSmartctl)
                }
                disks[i].smart = s
            } else if var s = ata[id] {
                if s.overallOK == nil { s.overallOK = diskutilSmart?.overallOK }
                if disks[i].serial == nil { disks[i].serial = s.serial }
                if disks[i].firmware == nil { disks[i].firmware = s.firmware }
                disks[i].smart = s
            }
            if disks[i].smart?.source == .ataInterface { continue }   // complete data and self-tests without smartctl
            // smartctl: external drives without NVMe data, or any drive for self-test support
            let needsSmartctl = disks[i].smart?.hasDetail != true || !disks[i].isInternal
            if hasSmartctl && needsSmartctl {
                let usb = disks[i].busProtocol.lowercased().contains("usb")
                let (s, reason) = smartctl(bsd: id, usb: usb)
                if var s {
                    if s.overallOK == nil { s.overallOK = diskutilSmart?.overallOK }
                    disks[i].smart = s
                    if disks[i].serial == nil { disks[i].serial = s.serial }
                    if disks[i].firmware == nil { disks[i].firmware = s.firmware }
                } else if disks[i].smart == nil, let reason {
                    var none = SmartData(source: .none)
                    none.limitation = reason
                    disks[i].smart = none
                }
            }
        }
    }

    /// Fresh reading of one disk from the same source as `current` (surface-scan watchdog). Blocking.
    public static func readFresh(bsd: String, current: SmartData?, usb: Bool) -> SmartData? {
        guard DiskutilParser.isWholeDiskName(bsd) else { return nil }
        switch current?.source {
        case .nvmeInterface?: return NVMeSMARTReader.read(bsd: bsd)
        case .ataInterface?: return ATASMARTReader.read(bsd: bsd)
        case .smartctl?: return smartctl(bsd: bsd, usb: usb).data
        case .diskutil?:
            let r = CommandRunner.runSync("/usr/sbin/diskutil", ["info", "-plist", bsd], timeout: 10)
            return r.ok ? DiskutilParser.wholeDisk(Data(r.stdout.utf8))?.smart : nil
        default: return nil
        }
    }

    // MARK: Self-tests (ATA plug-in, else smartctl)

    /// True when the self-test runs through the ATA SMART plug-in (no smartctl needed).
    public static func usesPlugInSelfTest(_ s: SmartData?) -> Bool {
        s?.source == .ataInterface && s?.selfTest?.supported == true
    }

    /// Starts a self-test through the ATA SMART plug-in.
    public static func startPlugInSelfTest(bsd: String, kind: SelfTestKind) async -> Bool {
        guard DiskutilParser.isWholeDiskName(bsd) else { return false }
        return await Task.detached(priority: .utility) { ATASMARTReader.startSelfTest(bsd: bsd, extended: kind == .long) }.value
    }

    /// Self-test status through the ATA SMART plug-in.
    public static func plugInSelfTestStatus(bsd: String) async -> SelfTestInfo? {
        guard DiskutilParser.isWholeDiskName(bsd) else { return nil }
        return await Task.detached(priority: .utility) { ATASMARTReader.read(bsd: bsd)?.selfTest }.value
    }

    public enum SelfTestKind: String, Sendable { case short, long }

    /// Starts a self-test. Unprivileged first; on a permission error the caller may retry through runAdmin.
    public static func startSelfTest(bsd: String, kind: SelfTestKind) async -> CommandResult {
        guard DiskutilParser.isWholeDiskName(bsd), let tool = smartctlPath else { return CommandResult(exitCode: 1, launchFailed: true) }
        return await CommandRunner.run(tool, ["-t", kind.rawValue, "/dev/" + bsd], timeout: 30)
    }

    public static func abortSelfTest(bsd: String) async -> CommandResult {
        guard DiskutilParser.isWholeDiskName(bsd), let tool = smartctlPath else { return CommandResult(exitCode: 1, launchFailed: true) }
        return await CommandRunner.run(tool, ["-X", "/dev/" + bsd], timeout: 30)
    }

    public static func selfTestStatus(bsd: String) async -> SelfTestInfo? {
        guard DiskutilParser.isWholeDiskName(bsd), let tool = smartctlPath else { return nil }
        let r = await CommandRunner.run(tool, ["-a", "-j", "/dev/" + bsd], timeout: 20)
        return SmartctlParser.parse(Data(r.stdout.utf8))?.selfTest
    }
}
