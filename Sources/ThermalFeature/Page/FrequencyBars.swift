import SwiftUI
import CheckupCore

/// Per-core frequency bars, efficiency cores then performance cores. Idle cores show as idle, not 0 GHz.
struct FrequencyBars: View {
    var cores: [CoreFrequency]
    var clusters: [ClusterFrequency]
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var scheme

    static func ordered(_ cores: [CoreFrequency]) -> [CoreFrequency] {
        cores.sorted { a, b in
            if a.kind != b.kind { return a.kind == .efficiency }
            return a.channel.localizedStandardCompare(b.channel) == .orderedAscending
        }
    }

    /// Bar height share for one core (pure).
    static func fraction(core: CoreFrequency, clusterMax: Double?) -> Double? {
        guard core.activeRatio > 0, core.mhz > 0, let m = clusterMax, m > 0 else { return nil }
        return min(1, core.mhz / m)
    }

    var body: some View {
        if !cores.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .bottom, spacing: 3) {
                    ForEach(Self.ordered(cores), id: \.channel) { c in
                        let maxMHz = clusters.first { $0.kind == c.kind }?.maxMHz
                        let f = Self.fraction(core: c, clusterMax: maxMHz)
                        VStack(spacing: 2) {
                            ZStack(alignment: .bottom) {
                                RoundedRectangle(cornerRadius: 2).fill(Color.secondary.opacity(0.15))
                                RoundedRectangle(cornerRadius: 2)
                                    .fill(c.kind == .performance ? theme.chart : Palette.current(scheme).chartLightBlue)
                                    .frame(height: 40 * (f ?? 0))
                            }
                            .frame(width: 12, height: 40)
                            Text(c.channel.replacingOccurrences(of: "CPU", with: "")).font(.system(size: 8)).foregroundStyle(.secondary)
                        }
                        .help(f == nil ? L.s("thermal.freq.idle", "{0}: idle", c.channel)
                                       : L.s("thermal.freq.core", "{0}: {1}, active {2} of the time", c.channel, Format.frequency(mhz: c.mhz), Format.percent(c.activeRatio * 100)))
                    }
                }
                Text(L.s("thermal.freq.note", "Average speed while active; E = efficiency, P = performance cores")).font(.caption2).foregroundStyle(.tertiary)
            }
            .padding(.vertical, 4)
        }
    }
}
