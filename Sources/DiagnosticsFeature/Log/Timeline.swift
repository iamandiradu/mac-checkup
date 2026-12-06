import Foundation
import CheckupCore

/// Bar chart calculation ported from SMD Win's EventTimeline: 10-minute bars up to 2 h, hourly up to
/// 2 days, else daily; at most 62 bars (newest kept). Bar height = distinct problem groups in the bar,
/// because raw unified-log volume would saturate every bar.
public enum Timeline {
    public enum BucketKind: Equatable, Sendable { case tenMinutes, hour, day }
    public static let maxBuckets = 62

    public struct Bucket: Equatable, Sendable, Identifiable {
        public var start: Date
        public var end: Date
        public var serious: Int
        public var other: Int
        public var label: String
        public var showLabel: Bool
        public var newDay: Bool
        public var id: Date { start }
        public var total: Int { serious + other }
    }

    public struct Stamp: Sendable {
        public var date: Date
        public var groupKey: String
        public var serious: Bool
        public init(date: Date, groupKey: String, serious: Bool) { self.date = date; self.groupKey = groupKey; self.serious = serious }
    }

    public static func kind(from: Date, to: Date) -> BucketKind {
        let hours = to.timeIntervalSince(from) / 3600
        return hours <= 2 ? .tenMinutes : hours <= 48 ? .hour : .day
    }

    static func floor(_ t: Date, _ k: BucketKind, cal: Calendar) -> Date {
        switch k {
        case .day: return cal.startOfDay(for: t)
        case .hour:
            let c = cal.dateComponents([.year, .month, .day, .hour], from: t)
            return cal.date(from: c) ?? t
        case .tenMinutes:
            var c = cal.dateComponents([.year, .month, .day, .hour, .minute], from: t)
            c.minute = (c.minute ?? 0) / 10 * 10
            return cal.date(from: c) ?? t
        }
    }

    static func next(_ s: Date, _ k: BucketKind, cal: Calendar) -> Date {
        switch k {
        case .day: return cal.date(byAdding: .day, value: 1, to: s) ?? s.addingTimeInterval(86400)
        case .hour: return s.addingTimeInterval(3600)
        case .tenMinutes: return s.addingTimeInterval(600)
        }
    }

    /// Pure: builds buckets for [from, to]. `maxLabels` thins labels counted back from the newest bar.
    public static func build(from: Date, to: Date, stamps: [Stamp], locale: Locale = Locale(identifier: "en"),
                             calendar: Calendar = .current, maxLabels: Int = 12) -> [Bucket] {
        guard to > from else { return [] }
        let k = kind(from: from, to: to)
        var starts: [Date] = []
        var s = floor(from, k, cal: calendar)
        while s <= to { starts.append(s); s = next(s, k, cal: calendar) }
        if starts.count > maxBuckets { starts.removeFirst(starts.count - maxBuckets) }
        guard let firstStart = starts.first else { return [] }
        var serious = Array(repeating: Set<String>(), count: starts.count)
        var other = Array(repeating: Set<String>(), count: starts.count)
        for st in stamps where st.date >= firstStart && st.date <= to {
            // binary search
            var lo = 0, hi = starts.count - 1
            while lo < hi { let mid = (lo + hi + 1) / 2; if starts[mid] <= st.date { lo = mid } else { hi = mid - 1 } }
            if st.serious { serious[lo].insert(st.groupKey) } else { other[lo].insert(st.groupKey) }
        }
        let step = max(1, Int((Double(starts.count) / Double(maxLabels)).rounded(.up)))
        let dayFmt = DateFormatter(); dayFmt.locale = locale; dayFmt.timeZone = calendar.timeZone; dayFmt.setLocalizedDateFormatFromTemplate("EEEd")
        let hourFmt = DateFormatter(); hourFmt.locale = Locale(identifier: "en_GB"); hourFmt.timeZone = calendar.timeZone; hourFmt.dateFormat = "HH:mm"
        var out: [Bucket] = []
        for (i, st) in starts.enumerated() {
            let newDay = i > 0 && !calendar.isDate(st, inSameDayAs: starts[i - 1])
            let label: String
            switch k {
            case .day: label = dayFmt.string(from: st)
            case .hour: label = calendar.component(.hour, from: st) == 0 ? dayFmt.string(from: st) : hourFmt.string(from: st)
            case .tenMinutes: label = hourFmt.string(from: st)
            }
            let fromNewest = starts.count - 1 - i
            out.append(Bucket(start: st, end: next(st, k, cal: calendar), serious: serious[i].count, other: other[i].count,
                              label: label, showLabel: fromNewest % step == 0, newDay: newDay))
        }
        return out
    }

    /// Stamps from a scan result (harmless groups excluded when `hideHarmless`).
    static func stamps(_ r: LogScanResult, hideHarmless: Bool) -> [Stamp] {
        let info = Dictionary(r.groups.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return r.events.compactMap { e in
            let k = Grouping.key(e)
            guard let g = info[k] else { return nil }
            if hideHarmless && KnowledgeBase.isHarmless(g) { return nil }
            let serious = e.level == .fault || KnowledgeBase.severity(of: g) == .critical
            return Stamp(date: e.date, groupKey: k, serious: serious)
        }
    }
}

/// GitHub-style year calendar (weeks as columns, Monday..Sunday rows).
public enum HeatMap {
    public enum Level: Int, Comparable, Sendable {
        case noData = 0, none, minor, serious, panic
        public static func < (a: Level, b: Level) -> Bool { a.rawValue < b.rawValue }
    }

    public struct Day: Equatable, Sendable, Identifiable {
        public var date: Date
        public var level: Level
        public var counts: DayCounts
        /// Column (week index, 0 = oldest) and row (0 = Monday).
        public var column: Int
        public var row: Int
        public var id: Date { date }
    }

    /// Pure: level for one day's counts. `covered` = some source (reports, log or stored summary) covers the day.
    public static func level(_ c: DayCounts?, covered: Bool) -> Level {
        guard let c else { return covered ? .none : .noData }
        if c.panics > 0 { return .panic }
        if c.shutdowns > 0 || c.seriousLog > 0 { return .serious }
        if c.crashes + c.hangs + c.systemEvents + c.watchLog > 0 { return .minor }
        return .none
    }

    /// Pure: builds 53 weeks ending with the week of `now`. `coveredFrom` = first day any source covers.
    public static func build(now: Date, counts: [String: DayCounts], coveredFrom: Date?, calendar: Calendar = .current) -> [Day] {
        var cal = calendar; cal.firstWeekday = 2
        let today = cal.startOfDay(for: now)
        // Monday of the current week
        let weekday = cal.component(.weekday, from: today) // 1 = Sunday
        let mondayOffset = (weekday + 5) % 7
        guard let thisMonday = cal.date(byAdding: .day, value: -mondayOffset, to: today),
              let start = cal.date(byAdding: .day, value: -52 * 7, to: thisMonday) else { return [] }
        let coverStart = coveredFrom.map { cal.startOfDay(for: $0) }
        var out: [Day] = []
        var d = start
        var i = 0
        while d <= today {
            let key = DailyHistory.key(d)
            let covered = coverStart.map { d >= $0 } ?? false
            out.append(Day(date: d, level: level(counts[key], covered: covered || counts[key] != nil), counts: counts[key] ?? DayCounts(),
                           column: i / 7, row: i % 7))
            i += 1
            guard let n = cal.date(byAdding: .day, value: 1, to: d) else { break }
            d = n
        }
        return out
    }
}
