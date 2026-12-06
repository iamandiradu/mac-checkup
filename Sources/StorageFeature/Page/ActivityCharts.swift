import SwiftUI
import CheckupCore

enum ActivityWindow: Int, CaseIterable, Identifiable {
    case m1 = 60, m5 = 300, m15 = 900, h1 = 3600
    var id: Int { rawValue }
    var title: String {
        switch self {
        case .m1: return "60 s"
        case .m5: return "5 min"
        case .m15: return "15 min"
        case .h1: return "1 h"
        }
    }
}

/// Shared "Disk activity" card: read + write of all drives (SensorHub), up to one hour.
struct AllDrivesActivityCard: View {
    @ObservedObject private var hub = SensorHub.shared
    @State private var window: ActivityWindow = .m1
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let p = Palette.current(scheme)
        let r = ChartScale.bucketMax(hub.history(.diskReadBps, last: window.rawValue), maxPoints: 300)
        let w = ChartScale.bucketMax(hub.history(.diskWriteBps, last: window.rawValue), maxPoints: 300)
        SectionCard(L.s("storage.activity.title", "Disk activity"), subtitle: L.s("storage.activity.all", "All drives")) {
            Picker("", selection: $window) { ForEach(ActivityWindow.allCases) { Text($0.title).tag($0) } }
                .pickerStyle(.segmented).labelsHidden().frame(width: 220)
        } content: {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Legend(items: [(L.s("storage.activity.read", "Read") + " " + Format.rate(hub.latest?.diskReadBps ?? 0), p.chartBlue),
                                   (L.s("storage.activity.write", "Write") + " " + Format.rate(hub.latest?.diskWriteBps ?? 0), p.warning)])
                    Spacer()
                }
                DualSparkline(a: r, b: w, colorA: p.chartBlue, colorB: p.warning, format: { Format.rate($0) })
                    .frame(height: 90)
            }
        }
    }
}

/// Per-disk chart: read/write rate, response time, busy %.
struct DiskActivityView: View {
    let diskID: String
    @ObservedObject private var mon = ActivityMonitor.shared
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let p = Palette.current(scheme)
        let pts = mon.history(diskID, last: 120)
        if pts.isEmpty && !mon.hasCounters(diskID) {
            EmptyView()   // disk with no counter keeps the card without an empty chart
        } else {
            let last = mon.latest(diskID)
            let peakR = pts.compactMap { $0?.readBps }.max() ?? 0, peakW = pts.compactMap { $0?.writeBps }.max() ?? 0
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 14) {
                    Legend(items: [(L.s("storage.activity.read", "Read") + " " + Format.rate(last?.readBps ?? 0), p.chartBlue),
                                   (L.s("storage.activity.write", "Write") + " " + Format.rate(last?.writeBps ?? 0), p.warning)])
                    if let ms = last?.responseMs {
                        Text(L.s("storage.activity.response", "Response {0} ms", Format.number(ms, decimals: 1))).font(.caption).foregroundStyle(.secondary)
                    }
                    Text(L.s("storage.activity.busy", "Busy {0}", Format.percent(last?.busyPercent ?? 0))).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                }
                DualSparkline(a: pts.map { $0?.readBps ?? 0 }, b: pts.map { $0?.writeBps ?? 0 }, colorA: p.chartBlue, colorB: p.warning,
                              format: { Format.rate($0) })
                    .frame(height: 50)
                    .help(L.s("storage.activity.peak", "Peak: read {0}, write {1}", Format.rate(peakR), Format.rate(peakW)))
            }
        }
    }
}
