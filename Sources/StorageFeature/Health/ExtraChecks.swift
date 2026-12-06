import Foundation
import CheckupCore

/// "Why is the drive slow though SMART is fine" checks (SMD Win Services/StorageChecks.cs, mapped to macOS).
/// Read-only notes on the disk card.
public enum ExtraChecks {

    public struct Input: Equatable {
        public var localSnapshots: Int = 0
        public var spotlightBusy: Bool = false
        /// Kernel log lines about I/O errors for this disk in the last days (nil = log not read).
        public var logErrors: Int?
        public var counters: DiskCounters?
        public init() {}
    }

    /// Known problem models / firmware (SMR hard disks, firmware with serious bugs). Pure table.
    static let smrModels = ["WD20EFAX", "WD30EFAX", "WD40EFAX", "WD60EFAX", "ST2000DM008", "ST4000DM004", "ST8000DM004",
                            "ST2000LM015", "ST1000LM048", "HDWD240", "HDWD260", "MQ04ABF100"]
    static let badFirmware: [(model: String, firmware: String, note: String)] = [
        ("Samsung SSD 980 PRO", "3B2QGXA7", "wear bug"),
        ("Samsung SSD 990 PRO", "0B2QJXD7", "fast wear"),
        ("Samsung SSD 990 PRO", "1B2QJXD7", "fast wear"),
    ]

    public static func isSMR(model: String) -> Bool {
        let m = model.uppercased().replacingOccurrences(of: " ", with: "")
        return smrModels.contains { m.contains($0) }
    }
    public static func hasBadFirmware(model: String, firmware: String?) -> Bool {
        guard let fw = firmware else { return false }
        return badFirmware.contains { model.localizedCaseInsensitiveContains($0.model) && fw.uppercased().hasPrefix($0.firmware) }
    }

    /// Pure evaluation.
    public static func evaluate(disk: PhysicalDisk, input: Input) -> [Problem] {
        var out: [Problem] = []
        let space = JumpAction.page(PageID.storage.rawValue, target: "space")
        // Nearly full
        if let main = StorageStore.mainVolume(of: disk), let f = main.freeFraction, f < 0.10 {
            out.append(Problem(id: "storage.extra.full.\(disk.id)", severity: f < 0.05 ? .warning : .info,
                               title: L.s("storage.extra.full", "{0} is nearly full ({1} free)", main.name, Format.bytes(main.freeBytes ?? 0)),
                               explanation: L.s("storage.extra.full.x", "SSDs slow down when almost full, and macOS needs room for swap and updates. Keep at least 10 % free."),
                               actionTitle: L.s("storage.action.free-space", "Free up space"), action: space))
        }
        if input.localSnapshots >= 3 {
            out.append(Problem(id: "storage.extra.snapshots.\(disk.id)", severity: .info,
                               title: L.s("storage.extra.snapshots", "{0} local Time Machine snapshots", input.localSnapshots),
                               explanation: L.s("storage.extra.snapshots.x", "Snapshots keep deleted data until macOS removes them, so freed space may not show at once. macOS thins them when space runs low."),
                               actionTitle: L.s("storage.action.free-space", "Free up space"), action: space))
        }
        if let s = disk.smart, (s.throttleHeavyCount ?? 0) > 0 || (s.temperatureC ?? 0) >= 70 {
            out.append(Problem(id: "storage.extra.heat.\(disk.id)", severity: .info,
                               title: L.s("storage.extra.heat", "The drive slows itself down when hot"),
                               explanation: L.s("storage.extra.heat.x", "It reduced its speed to cool down. For external drives, improve airflow; for the internal SSD this happens under long heavy work.")))
        }
        if disk.linkSlow {
            out.append(Problem(id: "storage.extra.link.\(disk.id)", severity: .warning,
                               title: L.s("storage.extra.link", "Connected at a slow speed ({0})", disk.linkSpeed ?? ""),
                               explanation: (disk.linkSpeed ?? "").hasPrefix("Thunderbolt")
                                   ? L.s("storage.extra.link.tb", "The Thunderbolt link runs slower than the port allows (fewer lanes or a lower speed). Try another cable (a passive USB-C cable limits the speed), port or dock.")
                                   : L.s("storage.extra.link.x", "This USB 3 drive runs at USB 2 speed. Try another port or cable, and avoid hubs.")))
        }
        if disk.volumes.contains(where: { $0.encryptionInProgress }) {
            out.append(Problem(id: "storage.extra.filevault.\(disk.id)", severity: .info,
                               title: L.s("storage.extra.filevault", "FileVault is encrypting or decrypting the disk"),
                               explanation: L.s("storage.extra.filevault.x", "The conversion runs in the background and keeps the drive busy until it finishes.")))
        }
        if input.spotlightBusy {
            out.append(Problem(id: "storage.extra.spotlight.\(disk.id)", severity: .info,
                               title: L.s("storage.extra.spotlight", "Spotlight is indexing"),
                               explanation: L.s("storage.extra.spotlight.x", "After an update or a large copy, Spotlight rebuilds its index for a while and keeps the drive busy.")))
        }
        if !disk.isInternal, disk.isSolidState, disk.trimSupported == false {
            out.append(Problem(id: "storage.extra.trim.\(disk.id)", severity: .info,
                               title: L.s("storage.extra.trim", "TRIM is off for this external SSD"),
                               explanation: L.s("storage.extra.trim.x", "Without TRIM some SSDs slow down over time. macOS enables TRIM for third-party SSDs only with the trimforce command, which you run yourself.")))
        }
        if let n = input.logErrors, n > 0 {
            let soft = !disk.isInternal
            out.append(Problem(id: "storage.extra.log.\(disk.id)", severity: n >= 5 ? .warning : .info,
                               title: L.s("storage.extra.log", "{0} disk errors in the system log (last 7 days)", n),
                               explanation: soft ? L.s("storage.extra.log.ext", "On external drives this is often the cable, enclosure or port rather than the drive. Disk numbers change between connections.")
                                                 : L.s("storage.extra.log.x", "macOS logged read or write errors for this disk. Back up and run a surface scan."),
                               actionTitle: L.s("storage.action.open-log", "Show in Log"), action: .page(PageID.log.rawValue, target: "search:I/O error")))
        }
        if let c = input.counters, c.errorsRead + c.errorsWrite > 0 {
            out.append(Problem(id: "storage.extra.ioerr.\(disk.id)", severity: .warning,
                               title: L.s("storage.extra.ioerr", "{0} read/write errors since startup", Int(c.errorsRead + c.errorsWrite)),
                               explanation: L.s("storage.extra.ioerr.x", "The storage driver counted failed transfers. On external drives check the cable; otherwise back up and run a surface scan.")))
        }
        if isSMR(model: disk.model) {
            out.append(Problem(id: "storage.extra.smr.\(disk.id)", severity: .info,
                               title: L.s("storage.extra.smr", "Shingled (SMR) hard disk"),
                               explanation: L.s("storage.extra.smr.x", "SMR disks get very slow during long writes. That is how they work, not a fault.")))
        }
        if hasBadFirmware(model: disk.model, firmware: disk.firmware) {
            out.append(Problem(id: "storage.extra.firmware.\(disk.id)", severity: .warning,
                               title: L.s("storage.extra.firmware", "Firmware {0} has a known serious bug", disk.firmware ?? ""),
                               explanation: L.s("storage.extra.firmware.x", "The maker released a fix. Update the firmware with the maker's tool (it needs a PC or a bootable stick).")))
        }
        return out
    }

    /// Pure: counts kernel log lines mentioning I/O errors per whole-disk BSD name.
    public static func logErrorCounts(_ text: String) -> [String: Int] {
        var out: [String: Int] = [:]
        let rx = try? NSRegularExpression(pattern: "\\bdisk(\\d+)", options: [])
        for line in text.split(separator: "\n") {
            let l = String(line)
            let lower = l.lowercased()
            guard lower.contains("error"), lower.contains("i/o") || lower.contains("disk") else { continue }
            guard let rx, let m = rx.firstMatch(in: l, range: NSRange(l.startIndex..., in: l)),
                  let r = Range(m.range(at: 1), in: l) else { continue }
            out["disk" + l[r], default: 0] += 1
        }
        return out
    }

    /// Pure: number of snapshots in `tmutil listlocalsnapshots /` output.
    public static func snapshotCount(_ text: String) -> Int {
        text.split(separator: "\n").filter { $0.contains("com.apple.TimeMachine") }.count
    }

    /// Reads the unified log (slow; 7 days). Needs an admin account; nil when the log could not be read.
    public static func readLogErrors() async -> [String: Int]? {
        let r = await CommandRunner.run("/usr/bin/log", ["show", "--last", "7d", "--style", "compact", "--predicate",
                                                         "process == \"kernel\" AND (eventMessage CONTAINS[c] \"I/O error\" OR (eventMessage CONTAINS[c] \"disk\" AND eventMessage CONTAINS[c] \"error\"))"],
                                        timeout: 180, maxOutputBytes: 4 * 1024 * 1024)
        guard r.ok || !r.stdout.isEmpty else { return nil }
        return logErrorCounts(r.stdout)
    }

    public static func readSnapshotCount() async -> Int {
        let r = await CommandRunner.run("/usr/bin/tmutil", ["listlocalsnapshots", "/"], timeout: 15)
        return snapshotCount(r.stdout)
    }

    /// Spotlight helpers using noticeable CPU right now.
    public static func spotlightBusy() async -> Bool {
        await Task.detached(priority: .utility) { () -> Bool in
            let sampler = ProcessSampler()
            _ = sampler.sample()
            usleep(1_000_000)
            let s = sampler.sample()
            let cpu = s.filter { ["mds_stores", "mdworker_shared", "mds"].contains($0.name) }.compactMap(\.cpuPercent).reduce(0, +)
            return cpu > 30
        }.value
    }
}
