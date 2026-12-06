import SwiftUI
import CheckupCore

/// "Over time" bar chart: distinct problem groups per bar, serious part stacked on top. Click a bar to zoom.
struct OverTimeChart: View {
    var result: LogScanResult
    var hideHarmless: Bool
    var zoom: (Date, Date) -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let buckets = Timeline.build(from: result.interval.start, to: result.interval.end,
                                     stamps: Timeline.stamps(result, hideHarmless: hideHarmless),
                                     locale: LanguageStore.shared.locale)
        let maxV = max(1, buckets.map(\.total).max() ?? 1)
        let p = Palette.current(scheme)
        SectionCard(L.s("diag.log.overTime", "Over time"), subtitle: L.s("diag.log.overTimeX", "Different problems per bar. Click a bar to look closer.")) {
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(buckets) { b in
                    VStack(spacing: 2) {
                        VStack(spacing: 0) {
                            Spacer(minLength: 0)
                            if b.serious > 0 { Rectangle().fill(p.critical).frame(height: 80 * CGFloat(b.serious) / CGFloat(maxV)) }
                            Rectangle().fill(b.other > 0 ? p.warning.opacity(0.8) : p.muted.opacity(0.2))
                                .frame(height: b.other > 0 ? 80 * CGFloat(b.other) / CGFloat(maxV) : 2)
                        }
                        .frame(height: 80)
                        Text(b.showLabel ? b.label : " ").font(.system(size: 9)).foregroundStyle(.secondary).lineLimit(1).fixedSize()
                            .frame(maxWidth: .infinity)
                    }
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                    .help(Format.date(b.start, time: true) + ": " + L.s("diag.log.barHelp", "{0} serious, {1} other", b.serious, b.other))
                    .onTapGesture { if b.total > 0 { zoom(b.start, b.end) } }
                }
            }
        }
    }
}
