import Foundation
import CheckupCore

/// SMART readings over time (one JSON file per disk in AppPaths.smartHistory), degradation alerts and the
/// endurance forecast. Ported from SMD Win Services/SmartHistoryService.cs.
public enum SmartHistory {
    public static let minInterval: TimeInterval = 3600
    public static let maxSamples = 365

    public static func url(forKey key: String) -> URL {
        AppPaths.smartHistory.appendingPathComponent((key.isEmpty ? "unknown" : key) + ".json")
    }

    public static func load(from store: URL) -> [SmartSample] {
        AppPaths.readJSON([SmartSample].self, from: store) ?? []
    }

    /// Appends a sample. Plain SMART readings are capped at one per hour (also across restarts);
    /// surface-scan results are always kept.
    public static func append(_ sample: SmartSample, to store: URL) {
        var all = load(from: store)
        if sample.surfaceScanBadBlocks == nil,
           let last = all.last(where: { $0.surfaceScanBadBlocks == nil }),
           sample.date.timeIntervalSince(last.date) < minInterval { return }
        all.append(sample)
        all = trimmed(all)
        do { try AppPaths.writeJSON(all, to: store) } catch { AppLog.swallowed(error) }
    }

    /// Pure: keeps scan samples and at most `maxSamples` entries (oldest plain readings dropped first).
    public static func trimmed(_ samples: [SmartSample]) -> [SmartSample] {
        var all = samples.sorted { $0.date < $1.date }
        while all.count > maxSamples {
            if let i = all.firstIndex(where: { $0.surfaceScanBadBlocks == nil }) { all.remove(at: i) } else { all.removeFirst() }
        }
        return all
    }

    /// Pure: degradation found by comparing the newest reading with an earlier one (the first reading of the last 30 days
    /// that is older than one hour, else the very first).
    public static func alerts(_ samples: [SmartSample]) -> [Problem] {
        let sorted = samples.sorted { $0.date < $1.date }
        var out: [Problem] = []
        let jump = JumpAction.page(PageID.storage.rawValue, target: "smart")
        let open = L.s("storage.action.open-smart", "Open SMART details")

        // Surface scan: unreadable blocks grew between the last two scans
        let scans = sorted.filter { $0.surfaceScanBadBlocks != nil }
        if scans.count >= 2, let a = scans[scans.count - 2].surfaceScanBadBlocks, let b = scans.last?.surfaceScanBadBlocks, b > a {
            let delta = b - a
            out.append(Problem(id: "storage.history.scan", severity: delta >= 5 || b >= 20 ? .critical : .warning,
                               title: L.s("storage.history.scan", "Unreadable blocks grew from {0} to {1} since the previous scan", a, b),
                               explanation: L.s("storage.history.scan.x", "A repeat finding, not a one-off. Copy important data off this drive."),
                               actionTitle: open, action: jump))
        }

        let plain = sorted.filter { $0.surfaceScanBadBlocks == nil }
        guard plain.count >= 2, let latest = plain.last else { return out }
        let windowStart = latest.date.addingTimeInterval(-30 * 86400)
        let reference = plain.first { $0.date >= windowStart && $0.date < latest.date.addingTimeInterval(-3600) } ?? plain[0]
        guard reference.date < latest.date else { return out }
        let since = Format.date(reference.date)

        if let n = latest.mediaErrors, let o = reference.mediaErrors, n > o {
            let d = n - o
            out.append(Problem(id: "storage.history.media", severity: d >= 5 ? .critical : .warning,
                               title: L.s("storage.history.media", "{0} new unrecovered read errors since {1}", Format.number(d, decimals: 0), since),
                               explanation: L.s("storage.history.media.x", "The count is growing: the drive may be failing. Back up now."),
                               actionTitle: open, action: jump))
        }
        if let n = latest.reallocated, let o = reference.reallocated, n > o {
            let d = n - o
            out.append(Problem(id: "storage.history.realloc", severity: d >= 5 ? .critical : .warning,
                               title: L.s("storage.history.realloc", "{0} more replaced sectors since {1}", Format.number(d, decimals: 0), since),
                               explanation: L.s("storage.history.realloc.x", "The drive keeps finding bad sectors. Back up and plan a replacement."),
                               actionTitle: open, action: jump))
        }
        if let n = latest.pending, let o = reference.pending, n > o {
            out.append(Problem(id: "storage.history.pending", severity: .warning,
                               title: L.s("storage.history.pending", "{0} new unstable sectors since {1}", Format.number(n - o, decimals: 0), since),
                               explanation: L.s("storage.history.pending.x", "Sectors the drive could not read reliably. Run a surface scan."),
                               actionTitle: open, action: jump))
        }
        if let n = latest.availableSpare, let o = reference.availableSpare, n < o {
            let d = o - n
            out.append(Problem(id: "storage.history.spare", severity: d >= 10 ? .critical : .warning,
                               title: L.s("storage.history.spare", "Spare blocks dropped from {0} to {1}", Format.percent(o), Format.percent(n)),
                               explanation: L.s("storage.history.spare.x", "The drive has started replacing worn flash. Keep backups current and watch this value."),
                               actionTitle: open, action: jump))
        }
        if let n = latest.criticalWarning, n != 0, (reference.criticalWarning ?? 0) == 0 {
            out.append(Problem(id: "storage.history.cw", severity: .critical,
                               title: L.s("storage.history.cw", "A critical warning appeared since {0}", since),
                               explanation: DriveVerdict.criticalWarningBits(n).joined(separator: "; "), actionTitle: open, action: jump))
        }
        if let n = latest.percentageUsed, let o = reference.percentageUsed, n - o >= 10 {
            out.append(Problem(id: "storage.history.wear", severity: n >= 80 ? .critical : .warning,
                               title: L.s("storage.history.wear", "Wear jumped by {0} since {1} (now {2} used)", Format.percent(n - o), since, Format.percent(n)),
                               explanation: L.s("storage.history.wear.x", "Very heavy writing (often swap from too little memory). Find what writes so much."),
                               actionTitle: open, action: jump))
        }
        return out
    }

    /// Pure: "about N GB written per day; at this pace about Y years left". Needs two readings at least 3 days apart,
    /// more than 1 % worn and a reported life value. Never a made-up figure.
    public static func forecast(_ samples: [SmartSample]) -> EnduranceForecast? {
        let pts = samples.filter { ($0.dataWrittenBytes ?? 0) > 0 }.sorted { $0.date < $1.date }
        guard pts.count >= 2, let first = pts.first, let last = pts.last,
              let w0 = first.dataWrittenBytes, let w1 = last.dataWrittenBytes else { return nil }
        let days = last.date.timeIntervalSince(first.date) / 86400
        guard days >= 3, w1 > w0, let usedPct = last.percentageUsed else { return nil }
        let left = 100 - usedPct
        guard usedPct >= 1, left >= 0, left <= 99 else { return nil }
        let perDay = (w1 - w0) / days
        let perPercent = w1 / usedPct
        guard perDay > 0, perPercent.isFinite else { return nil }
        let years = min(99, max(0, perPercent * left / perDay / 365.25))
        return EnduranceForecast(bytesPerDay: perDay, yearsLeft: years)
    }

    public static func forecastText(_ f: EnduranceForecast) -> String {
        L.s("storage.forecast.text", "About {0} written per day. At this pace about {1} years of rated life left.",
            Format.bytes(f.bytesPerDay), Format.number(f.yearsLeft, decimals: f.yearsLeft < 3 ? 1 : 0))
    }
}
