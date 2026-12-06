import Foundation
import CheckupCore

/// The one verdict of a disk, used by every screen, the health check, notifications and reports
/// (ported from SMD Win Services/DriveVerdict.cs: same thresholds and caps).
public struct DriveVerdictResult: Equatable {
    public enum Level: Int, Equatable, Comparable {
        case unknown, good, watch, failing
        public static func < (a: Level, b: Level) -> Bool { a.rawValue < b.rawValue }
    }
    public var severity: Severity
    public var headline: String
    public var reasons: [Problem]
    public var level: Level = .unknown
    /// Figure shown on the dial (nil = no health data).
    public var percent: Int?
    /// True when the figure is the life left the SSD reports.
    public var isLifeLeft: Bool = false
    public var lifeLeft: Int?
    public var score: Int?
    /// Out-of-range values that do not change the state (heat now or in the past).
    public var notes: [String] = []

    /// "Healthy" / "Needs attention" / "Failing" / "No health data".
    public var word: String { DriveVerdict.word(level) }
}

public enum DriveVerdict {

    public static func word(_ level: DriveVerdictResult.Level) -> String {
        switch level {
        case .good: return L.s("storage.verdict.good", "Healthy")
        case .watch: return L.s("storage.verdict.watch", "Needs attention")
        case .failing: return L.s("storage.verdict.failing", "Failing")
        case .unknown: return L.s("storage.verdict.unknown", "No health data")
        }
    }

    static func severity(_ level: DriveVerdictResult.Level) -> Severity {
        switch level {
        case .good: return .ok
        case .watch: return .warning
        case .failing: return .critical
        case .unknown: return .notTested
        }
    }

    /// Life left an SSD reports (100 − Percentage Used). Hard disks: none.
    public static func lifeLeft(_ disk: PhysicalDisk) -> Int? {
        guard !disk.isRotational, let used = disk.smart?.percentageUsed, used >= 0 else { return nil }
        return max(0, min(100, 100 - Int(used.rounded())))
    }

    /// SMART score for ATA attribute tables (SMD Win ComputeSmartHealthScores, condensed); nil for NVMe.
    static func ataScore(_ attrs: [SmartAttribute]) -> Int? {
        guard !attrs.isEmpty else { return nil }
        var score = 100
        let critical: Set<Int> = [0x05, 0x0A, 0xB8, 0xBB, 0xBC, 0xC4, 0xC5, 0xC6, 0xC9]
        for a in attrs where critical.contains(a.id) {
            guard let v = a.value, let t = a.threshold, t > 0 else { continue }
            let margin = v - t
            if margin <= 0 { score -= 40 } else if margin <= 5 { score -= 20 } else if margin <= 15 { score -= 8 }
        }
        for a in attrs where [0x05, 0xBB, 0xC5, 0xC6].contains(a.id) && a.raw > 0 {
            switch a.raw {
            case ...5: score -= 2
            case ...20: score -= 4
            case ...100: score -= 7
            case ...500: score -= 12
            default: score -= 18
            }
        }
        if attrs.contains(where: { [0xBB, 0xC6].contains($0.id) && $0.raw > 0 }) { score = min(score, 79) }
        return max(0, min(100, score))
    }

    /// Pure: the verdict of one disk from its SMART data, its SMART history and the free share of its main volume.
    public static func evaluate(disk: PhysicalDisk, history: [SmartSample], freeFraction: Double?) -> DriveVerdictResult {
        var red: [Problem] = []
        var amber: [Problem] = []
        var notes: [String] = []
        let jump = JumpAction.page(PageID.storage.rawValue, target: "smart")
        let open = L.s("storage.action.open-smart", "Open SMART details")

        guard let s = disk.smart, s.hasDetail || s.overallOK != nil else {
            var r = DriveVerdictResult(severity: .notTested, headline: word(.unknown), reasons: [])
            r.level = .unknown
            if let f = freeFraction { appendSpace(f, to: &amber, notes: &notes) }
            r.reasons = amber
            if !amber.isEmpty { r.severity = .warning }
            return r
        }

        // SMART predict-failure flag
        if s.overallOK == false {
            red.append(Problem(id: "storage.smart-failing.\(disk.id)", severity: .critical,
                               title: L.s("storage.reason.predict", "The drive itself predicts a failure"),
                               explanation: L.s("storage.reason.predict.x", "The SMART status reads Failing. Copy your data to another drive now and plan a replacement."),
                               actionTitle: open, action: jump))
        }
        if let cw = s.criticalWarning, cw != 0 {
            let bits = criticalWarningBits(cw)
            let heatOnly = cw == 0x02
            let p = Problem(id: "storage.critical-warning.\(disk.id)", severity: heatOnly ? .warning : .critical,
                            title: L.s("storage.reason.cw", "The drive raised a critical warning"),
                            explanation: bits.joined(separator: "; "), actionTitle: open, action: jump)
            if heatOnly { notes.append(p.title) } else { red.append(p) }
        }
        if let spare = s.availableSparePercent {
            let thr = s.spareThresholdPercent ?? 10
            if spare <= thr && spare < 100 {
                red.append(Problem(id: "storage.spare.\(disk.id)", severity: .critical,
                                   title: L.s("storage.reason.spare", "Spare blocks at the drive's own limit ({0})", Format.percent(spare)),
                                   explanation: L.s("storage.reason.spare.x", "The drive has used up its reserve of replacement blocks. Back up now; further worn blocks can no longer be replaced."),
                                   actionTitle: open, action: jump))
            } else if spare < 50 {
                amber.append(Problem(id: "storage.spare.\(disk.id)", severity: .warning,
                                     title: L.s("storage.reason.spare-low", "Spare blocks running low ({0})", Format.percent(spare)),
                                     explanation: L.s("storage.reason.spare-low.x", "Less than half of the replacement blocks are left. Keep backups current."),
                                     actionTitle: open, action: jump))
            }
        }
        if let m = s.mediaErrors, m > 0 {
            red.append(Problem(id: "storage.media-errors.\(disk.id)", severity: .critical,
                               title: L.s("storage.reason.media", "{0} unrecovered read errors", Format.number(m, decimals: 0)),
                               explanation: L.s("storage.reason.media.x", "The drive could not read back some data correctly. Back up and check the drive; a growing count means it is failing."),
                               actionTitle: open, action: jump))
        }
        if let c = s.criticalTempMinutes, c > 0 { notes.append(L.s("storage.note.crit-temp", "Time above the critical temperature")) }
        if let w = s.warningTempMinutes, w > 0 { notes.append(L.s("storage.note.warn-temp", "Time above the warning temperature")) }
        if let t = s.temperatureC, t >= 70 { notes.append(L.s("storage.note.hot", "Running hot right now")) }
        if (s.throttleHeavyCount ?? 0) > 0 { notes.append(L.s("storage.note.throttle", "Slowed down by heat")) }

        // ATA attributes
        for a in s.attributes {
            if [0xC2, 0xBE].contains(a.id) { continue }   // temperature now
            let atLimit = (a.threshold ?? 0) > 0 && (a.value ?? 255) <= (a.threshold ?? 0)
            let name = SmartExplain.ata(a.id, fallbackName: a.name).name
            if [0xC6, 0xBB].contains(a.id) && a.raw > 0 || atLimit {
                red.append(Problem(id: "storage.ata.\(a.id).\(disk.id)", severity: .critical,
                                   title: L.s("storage.reason.ata-red", "{0}: {1}", name, a.rawString ?? String(a.raw)),
                                   explanation: SmartExplain.ata(a.id, fallbackName: a.name).meaning, actionTitle: open, action: jump))
            } else if [0x05, 0xC5, 0xC4, 0xB8, 0xBC].contains(a.id) && a.raw > 0 {
                amber.append(Problem(id: "storage.ata.\(a.id).\(disk.id)", severity: .warning,
                                     title: L.s("storage.reason.ata-red", "{0}: {1}", name, a.rawString ?? String(a.raw)),
                                     explanation: SmartExplain.ata(a.id, fallbackName: a.name).meaning, actionTitle: open, action: jump))
            }
        }

        // SMART history: a counter that grew is a problem in its own right
        for p in SmartHistory.alerts(history) {
            if p.severity == .critical { red.append(p) } else { amber.append(p) }
        }

        if let f = freeFraction { appendSpace(f, to: &amber, notes: &notes) }

        let score: Int = ataScore(s.attributes) ?? (red.isEmpty ? 100 : 0)
        let life = lifeLeft(disk)
        var percent = life.map { min(score, $0) } ?? score
        let isLife = life.map { $0 <= score } ?? false

        var level: DriveVerdictResult.Level
        if !red.isEmpty || score < 60 || (life ?? 100) <= 10 { level = .failing }
        else if !amber.isEmpty || score < 90 || (life ?? 100) <= 30 { level = .watch }
        else { level = .good }
        if level == .watch { percent = min(percent, 80) } else if level == .failing { percent = min(percent, 40) }

        if let life, life <= 30, red.isEmpty {
            let p = Problem(id: "storage.wear.\(disk.id)", severity: life <= 10 ? .critical : .warning,
                            title: L.s("storage.reason.wear", "{0} of the rated life left", Format.percent(Double(life))),
                            explanation: L.s("storage.reason.wear.x", "The drive is close to the write endurance its maker rates it for. It can keep working, but keep backups current and plan a replacement."),
                            actionTitle: open, action: jump)
            if life <= 10 { red.append(p) } else { amber.append(p) }
        }

        let reasons = red + amber
        let headline: String
        switch level {
        case .good: headline = L.s("storage.verdict.headline-good", "Healthy · {0} {1}", "\(percent)%", isLife ? L.s("storage.verdict.life-left", "life left") : L.s("storage.verdict.health", "health"))
        case .unknown: headline = word(.unknown)
        default: headline = reasons.first.map { "\(word(level)) · \($0.title)" } ?? "\(word(level)) · \(percent)%"
        }
        var r = DriveVerdictResult(severity: severity(level), headline: headline, reasons: reasons)
        r.level = level
        r.percent = s.hasDetail ? percent : nil
        r.isLifeLeft = isLife
        r.lifeLeft = life
        r.score = score
        var seen = Set<String>()
        r.notes = notes.filter { seen.insert($0).inserted }
        return r
    }

    static func appendSpace(_ f: Double, to amber: inout [Problem], notes: inout [String]) {
        if f < 0.05 {
            amber.append(Problem(id: "storage.nearly-full", severity: .warning,
                                 title: L.s("storage.reason.full", "Nearly full: {0} free", Format.percent(f * 100)),
                                 explanation: L.s("storage.reason.full.x", "macOS needs free space for updates, swap and snapshots. A nearly full drive gets slow. Free up space."),
                                 actionTitle: L.s("storage.action.free-space", "Free up space"),
                                 action: .page(PageID.storage.rawValue, target: "space")))
        } else if f < 0.10 {
            notes.append(L.s("storage.note.low-space", "Less than 10 % free"))
        }
    }

    /// Plain-language meaning of the NVMe critical warning bits.
    public static func criticalWarningBits(_ cw: Int) -> [String] {
        var bits: [String] = []
        if cw & 0x01 != 0 { bits.append(L.s("storage.cw.spare", "spare capacity below the threshold")) }
        if cw & 0x02 != 0 { bits.append(L.s("storage.cw.temp", "temperature outside the safe range")) }
        if cw & 0x04 != 0 { bits.append(L.s("storage.cw.reliability", "reliability degraded by media errors")) }
        if cw & 0x08 != 0 { bits.append(L.s("storage.cw.readonly", "the drive switched to read-only mode")) }
        if cw & 0x10 != 0 { bits.append(L.s("storage.cw.backup", "volatile memory backup failed")) }
        if cw & 0x20 != 0 { bits.append(L.s("storage.cw.pmr", "persistent memory region unreliable")) }
        if bits.isEmpty { bits.append("0x" + String(cw, radix: 16)) }
        return bits
    }
}
