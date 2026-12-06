import Foundation
import CheckupCore

/// One row of the explained SMART table.
public struct SmartRow: Identifiable, Equatable {
    public var id: String
    public var code: String
    public var name: String
    public var value: String
    public var meaning: String
    public var limit: String?
    public var status: Severity
    public var threshold: String?
    public var raw: String?
}

/// Fields of the NVMe SMART / Health log, with plain-language explanations.
public enum NVMeField: String, CaseIterable {
    case criticalWarning, temperature, availableSpare, spareThreshold, percentageUsed, dataRead, dataWritten
    case hostReads, hostWrites, busyTime, powerCycles, powerOnHours, unsafeShutdowns, mediaErrors, errorLogEntries
    case warningTempTime, criticalTempTime, throttling

    var code: Int {
        switch self {
        case .criticalWarning: return 0x01
        case .temperature: return 0x02
        case .availableSpare: return 0x03
        case .spareThreshold: return 0x04
        case .percentageUsed: return 0x05
        case .dataRead: return 0x06
        case .dataWritten: return 0x07
        case .hostReads: return 0x08
        case .hostWrites: return 0x09
        case .busyTime: return 0x0A
        case .powerCycles: return 0x0B
        case .powerOnHours: return 0x0C
        case .unsafeShutdowns: return 0x0D
        case .mediaErrors: return 0x0E
        case .errorLogEntries: return 0x0F
        case .warningTempTime: return 0x10
        case .criticalTempTime: return 0x11
        case .throttling: return 0x12
        }
    }
}

public enum SmartExplain {

    public struct Explanation: Equatable {
        public var name: String
        public var meaning: String
        public var limit: String?
    }

    public static func nvme(_ f: NVMeField) -> Explanation {
        switch f {
        case .criticalWarning:
            return .init(name: L.s("storage.nvme.cw", "Critical warning"),
                         meaning: L.s("storage.nvme.cw.m", "Alarm flags the drive raises itself (spare used up, overheating, read-only mode). 0 means no alarm."),
                         limit: L.s("storage.nvme.cw.l", "Must be 0"))
        case .temperature:
            return .init(name: L.s("storage.nvme.temp", "Temperature"),
                         meaning: L.s("storage.nvme.temp.m", "Temperature of the drive now. SSDs are comfortable below 55 °C and slow themselves down when very hot."),
                         limit: L.s("storage.nvme.temp.l", "Warm from 70 °C, hot from 80 °C"))
        case .availableSpare:
            return .init(name: L.s("storage.nvme.spare", "Available spare"),
                         meaning: L.s("storage.nvme.spare.m", "Reserve blocks left to replace worn-out flash. 100 % on a new drive."),
                         limit: L.s("storage.nvme.spare.l", "Above the drive's own threshold"))
        case .spareThreshold:
            return .init(name: L.s("storage.nvme.spare-thr", "Spare threshold"),
                         meaning: L.s("storage.nvme.spare-thr.m", "Spare level below which the drive raises a critical warning. Apple drives set it high, so a small drop already shows."),
                         limit: nil)
        case .percentageUsed:
            return .init(name: L.s("storage.nvme.used", "Percentage used"),
                         meaning: L.s("storage.nvme.used.m", "Share of the rated write endurance already used (the maker's estimate). 0 % is new; the drive can keep working past 100 %."),
                         limit: L.s("storage.nvme.used.l", "Plan a replacement near 100 %"))
        case .dataRead:
            return .init(name: L.s("storage.nvme.read", "Data read"),
                         meaning: L.s("storage.nvme.read.m", "Total data read over the drive's life. Reading does not wear flash."), limit: nil)
        case .dataWritten:
            return .init(name: L.s("storage.nvme.written", "Data written"),
                         meaning: L.s("storage.nvme.written.m", "Total data written over the drive's life. Writing is what wears flash; heavy swap use raises it."), limit: nil)
        case .hostReads:
            return .init(name: L.s("storage.nvme.host-reads", "Read commands"),
                         meaning: L.s("storage.nvme.host-reads.m", "Read commands completed over the drive's life."), limit: nil)
        case .hostWrites:
            return .init(name: L.s("storage.nvme.host-writes", "Write commands"),
                         meaning: L.s("storage.nvme.host-writes.m", "Write commands completed over the drive's life."), limit: nil)
        case .busyTime:
            return .init(name: L.s("storage.nvme.busy", "Controller busy time"),
                         meaning: L.s("storage.nvme.busy.m", "Minutes the controller spent working on requests."), limit: nil)
        case .powerCycles:
            return .init(name: L.s("storage.nvme.cycles", "Times turned on"),
                         meaning: L.s("storage.nvme.cycles.m", "How often the drive was powered on."), limit: nil)
        case .powerOnHours:
            return .init(name: L.s("storage.nvme.hours", "Powered-on time"),
                         meaning: L.s("storage.nvme.hours.m", "Hours the drive has been powered on. Sleep does not count on most Macs."), limit: nil)
        case .unsafeShutdowns:
            return .init(name: L.s("storage.nvme.unsafe", "Unsafe shutdowns"),
                         meaning: L.s("storage.nvme.unsafe.m", "Power lost without a clean shutdown (forced restarts, kernel panics, empty battery). Not a fault by itself."), limit: nil)
        case .mediaErrors:
            return .init(name: L.s("storage.nvme.media", "Unrecovered read errors"),
                         meaning: L.s("storage.nvme.media.m", "Data the drive could not read back correctly (media and data integrity errors). The most reliable sign of a failing SSD."),
                         limit: L.s("storage.nvme.media.l", "Must be 0"))
        case .errorLogEntries:
            return .init(name: L.s("storage.nvme.errlog", "Error log entries"),
                         meaning: L.s("storage.nvme.errlog.m", "Entries in the drive's error log. Often harmless (commands the drive did not support); unrecovered read errors are the reliable signal."), limit: nil)
        case .warningTempTime:
            return .init(name: L.s("storage.nvme.warn-time", "Time above warning temperature"),
                         meaning: L.s("storage.nvme.warn-time.m", "Minutes the drive spent above its warning temperature. About the past heat, not the health of the flash."), limit: nil)
        case .criticalTempTime:
            return .init(name: L.s("storage.nvme.crit-time", "Time above critical temperature"),
                         meaning: L.s("storage.nvme.crit-time.m", "Minutes spent above the critical temperature. Check cooling if this grows."), limit: nil)
        case .throttling:
            return .init(name: L.s("storage.nvme.throttle", "Slowed down by heat"),
                         meaning: L.s("storage.nvme.throttle.m", "How often the drive reduced its speed to cool down. Normal now and then under long heavy use."), limit: nil)
        }
    }

    /// Plain-language name and meaning of ATA attributes (external SATA drives).
    public static func ata(_ id: Int, fallbackName: String) -> Explanation {
        func e(_ k: String, _ n: String, _ m: String) -> Explanation {
            Explanation(name: L.s("storage.ata.\(k)", n), meaning: L.s("storage.ata.\(k).m", m), limit: nil)
        }
        switch id {
        case 0x01: return e("01", "Read error rate", "Errors while reading the surface. Raw values on many drives are not a count; judge by value vs threshold.")
        case 0x05: return e("05", "Replaced sectors", "Sectors the drive found bad and replaced with spares. A few is not alarming; a growing count is.")
        case 0x09: return e("09", "Powered-on hours", "Hours the drive has been powered on.")
        case 0x0A: return e("0a", "Spin-up retries", "Times the platters needed more than one try to spin up. Points at power or motor problems.")
        case 0x0C: return e("0c", "Times turned on", "How often the drive was powered on.")
        case 0xAD, 0xB1, 0xE7: return e("wear", "Life left", "The life left an SSD reports (100 = new).")
        case 0xB8: return e("b8", "End-to-end errors", "Data corrupted between the drive's cache and the host. Should be 0.")
        case 0xBB: return e("bb", "Uncorrectable errors", "Reads the drive could not correct. Data was lost. Should be 0.")
        case 0xBC: return e("bc", "Command timeouts", "Commands that timed out. Often a cable, enclosure or power issue.")
        case 0xBE, 0xC2: return e("c2", "Temperature", "Drive temperature now.")
        case 0xC4: return e("c4", "Reallocation events", "Times the drive moved data away from a bad sector.")
        case 0xC5: return e("c5", "Unstable sectors", "Sectors waiting to be checked. They are rewritten or replaced on the next write. Should be 0.")
        case 0xC6: return e("c6", "Unreadable sectors", "Sectors that could not be read in the offline scan. Data in them is lost. Should be 0.")
        case 0xC7: return e("c7", "Interface CRC errors", "Transfer errors on the cable or enclosure, not the disk surface.")
        case 0xF1: return e("f1", "Data written", "Total data written over the drive's life.")
        case 0xF2: return e("f2", "Data read", "Total data read over the drive's life.")
        default:
            return Explanation(name: fallbackName.replacingOccurrences(of: "_", with: " "),
                               meaning: L.s("storage.ata.generic.m", "Maker-specific value. Watch the value against its threshold."), limit: nil)
        }
    }

    /// Rows for every NVMe field present in `s` (hidden when unread) and every ATA attribute.
    public static func rows(for s: SmartData) -> [SmartRow] {
        var rows: [SmartRow] = []
        func add(_ f: NVMeField, _ value: String?, _ status: Severity = .ok, threshold: String? = nil) {
            guard let value else { return }
            let e = nvme(f)
            rows.append(SmartRow(id: f.rawValue, code: String(format: "0x%02X", f.code), name: e.name, value: value,
                                 meaning: e.meaning, limit: e.limit, status: status, threshold: threshold))
        }
        let n0 = { (v: Double) in Format.number(v, decimals: 0) }
        if let cw = s.criticalWarning {
            add(.criticalWarning, cw == 0 ? L.s("storage.value.none", "None") : DriveVerdict.criticalWarningBits(cw).joined(separator: "; "),
                cw == 0 ? .ok : (cw == 0x02 ? .warning : .critical))
        }
        if let t = s.temperatureC { add(.temperature, Format.temperature(t), t >= 80 ? .critical : t >= 70 ? .warning : .ok) }
        if let sp = s.availableSparePercent {
            let thr = s.spareThresholdPercent
            let below = thr.map { sp <= $0 && sp < 100 } ?? false
            add(.availableSpare, Format.percent(sp), below ? .critical : sp < 50 ? .warning : .ok, threshold: thr.map { Format.percent($0) })
        }
        if let thr = s.spareThresholdPercent { add(.spareThreshold, Format.percent(thr), .ok) }
        if let u = s.percentageUsed { add(.percentageUsed, Format.percent(u), u >= 100 ? .critical : u >= 80 ? .warning : .ok) }
        add(.dataRead, s.dataReadBytes.map { Format.bytes($0) })
        add(.dataWritten, s.dataWrittenBytes.map { Format.bytes($0) })
        add(.hostReads, s.hostReadCommands.map(n0))
        add(.hostWrites, s.hostWriteCommands.map(n0))
        add(.busyTime, s.controllerBusyMinutes.map { Format.duration($0 * 60) })
        add(.powerCycles, s.powerCycles.map(n0))
        add(.powerOnHours, s.powerOnHours.map { Format.duration($0 * 3600) })
        add(.unsafeShutdowns, s.unsafeShutdowns.map(n0))
        if let m = s.mediaErrors { add(.mediaErrors, n0(m), m > 0 ? .critical : .ok) }
        add(.errorLogEntries, s.errorLogEntries.map(n0))
        if let w = s.warningTempMinutes { add(.warningTempTime, Format.duration(w * 60), w > 0 ? .warning : .ok) }
        if let c = s.criticalTempMinutes { add(.criticalTempTime, Format.duration(c * 60), c > 0 ? .critical : .ok) }
        if s.throttleLightCount != nil || s.throttleHeavyCount != nil {
            let l = s.throttleLightCount ?? 0, h = s.throttleHeavyCount ?? 0
            add(.throttling, n0(l + h) + "×", h > 0 ? .warning : l > 0 ? .info : .ok)
        }
        for a in s.attributes {
            let e = ata(a.id, fallbackName: a.name)
            let atLimit = (a.threshold ?? 0) > 0 && (a.value ?? 255) <= (a.threshold ?? 0)
            var st: Severity = .ok
            if atLimit || ([0xC6, 0xBB].contains(a.id) && a.raw > 0) { st = .critical }
            else if [0x05, 0xC5, 0xC4, 0xB8, 0xBC, 0xC7].contains(a.id) && a.raw > 0 { st = .warning }
            rows.append(SmartRow(id: "ata\(a.id)", code: String(format: "0x%02X", a.id), name: e.name,
                                 value: a.value.map(String.init) ?? "", meaning: e.meaning, limit: e.limit, status: st,
                                 threshold: a.threshold.map(String.init), raw: a.rawString ?? String(a.raw)))
        }
        return rows
    }

    /// Plain meaning of one NVMe error-log entry (status code type / status code from the NVMe base specification).
    public static func errorEntry(_ e: NVMeErrorEntry) -> String {
        switch (e.statusCodeType, e.statusCode) {
        case (0, 0x01): return L.s("storage.errlog.opcode", "The drive did not know a command it was sent (harmless).")
        case (0, 0x02): return L.s("storage.errlog.field", "A command asked for something the drive does not support (harmless).")
        case (0, 0x04): return L.s("storage.errlog.transfer", "A data transfer between Mac and drive failed.")
        case (0, 0x06): return L.s("storage.errlog.internal", "The drive reported an internal error.")
        case (0, 0x07), (0, 0x08): return L.s("storage.errlog.aborted", "A command was cancelled before it finished.")
        case (0, 0x80): return L.s("storage.errlog.range", "A command pointed outside the drive's capacity.")
        case (1, _): return L.s("storage.errlog.cmd-specific", "A command was turned down for a command-specific reason (usually harmless).")
        case (2, 0x80): return L.s("storage.errlog.write-fault", "Write fault: data could not be written to the flash.")
        case (2, 0x81): return L.s("storage.errlog.unrecovered", "Unrecovered read error: data could not be read back.")
        case (2, 0x82), (2, 0x83), (2, 0x84): return L.s("storage.errlog.integrity", "Data failed its integrity check inside the drive.")
        case (2, 0x86): return L.s("storage.errlog.denied", "Access to a protected area was refused.")
        case (2, _): return L.s("storage.errlog.media-other", "Media or data integrity error.")
        case (3, _): return L.s("storage.errlog.path", "A transfer path error (cable, enclosure or controller).")
        default: return L.s("storage.errlog.other", "Other error reported by the drive.")
        }
    }

    /// Technical line of an error-log entry (secondary text).
    public static func errorEntryDetail(_ e: NVMeErrorEntry) -> String {
        var parts = ["#\(e.errorCount)", String(format: "SCT %d SC 0x%02X", e.statusCodeType, e.statusCode), "SQ \(e.submissionQueue) CID \(e.commandID)"]
        if let lba = e.lba { parts.append("LBA \(lba)") }
        return parts.joined(separator: " · ")
    }

    /// "All 14 values within limits" / "2 of 14 values need attention".
    public static func summary(_ rows: [SmartRow]) -> String {
        let bad = rows.filter { $0.status >= .warning }.count
        if bad == 0 { return L.s("storage.smart.all-ok", "All {0} health values are within limits", rows.count) }
        return L.s("storage.smart.some-bad", "{0} of {1} health values need attention", bad, rows.count)
    }
}
