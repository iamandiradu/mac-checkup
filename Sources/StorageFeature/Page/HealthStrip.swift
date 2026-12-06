import SwiftUI
import CheckupCore

/// Four always-available cells under each disk card: health dial, temperature, SMART in short, usage.
struct HealthStrip: View {
    let disk: PhysicalDisk
    let verdict: DriveVerdictResult
    var forecast: EnduranceForecast?
    @Environment(\.colorScheme) private var scheme
    @ObservedObject private var hub = SensorHub.shared

    var body: some View {
        let p = Palette.current(scheme)
        if let s = disk.smart, s.hasDetail {
            HStack(alignment: .top, spacing: 14) {
                // 1. Dial
                VStack(spacing: 4) {
                    DialGauge(fraction: Double(verdict.percent ?? 0) / 100,
                              label: verdict.isLifeLeft ? L.s("storage.verdict.life-left", "life left") : L.s("storage.verdict.health", "health"),
                              severity: verdict.severity)
                        .frame(width: 84, height: 84)
                    StatusPill(verdict.word, severity: verdict.severity)
                }
                .help(helpText)
                Divider()
                // 2. Temperature
                VStack(alignment: .leading, spacing: 6) {
                    Text(L.s("storage.strip.temp", "Temperature")).font(.caption).foregroundStyle(.secondary)
                    if let t = temperature {
                        Text(Format.temperature(t)).font(.title3.weight(.semibold))
                        Text(zoneText(t)).font(.caption).foregroundStyle(p.color(for: zone(t)))
                        BlockBar(fraction: min(1, max(0, (t - 20) / 60)), blocks: 12, color: p.color(for: zone(t)))
                            .frame(width: 110, height: 6)
                    } else {
                        Text(L.s("storage.strip.temp-none", "Not reported by the drive")).font(.callout).foregroundStyle(.secondary)
                    }
                }
                .frame(minWidth: 120, alignment: .leading)
                Divider()
                // 3. SMART in short
                VStack(alignment: .leading, spacing: 4) {
                    Text(L.s("storage.strip.smart", "Health in short")).font(.caption).foregroundStyle(.secondary)
                    if let m = s.mediaErrors {
                        FactRow(L.s("storage.nvme.media", "Unrecovered read errors"), Format.number(m, decimals: 0), severity: m > 0 ? .critical : .ok)
                    }
                    if let r = s.attribute(5) {
                        FactRow(L.s("storage.ata.05", "Replaced sectors"), String(r.raw), severity: r.raw > 0 ? .warning : .ok)
                    }
                    if let u = s.attribute(0xC5) {
                        FactRow(L.s("storage.ata.c5", "Unstable sectors"), String(u.raw), severity: u.raw > 0 ? .warning : .ok)
                    }
                    if let sp = s.availableSparePercent {
                        FactRow(L.s("storage.nvme.spare", "Available spare"), Format.percent(sp))
                    }
                    if let u = s.unsafeShutdowns {
                        FactRow(L.s("storage.nvme.unsafe", "Unsafe shutdowns"), Format.number(u, decimals: 0))
                    }
                    Button(L.s("storage.strip.all-values", "All {0} values ›", SmartExplain.rows(for: s).count)) {
                        StorageStore.shared.selectedDiskID = disk.id
                        StorageStore.shared.tab = .smart
                    }
                    .buttonStyle(.accentLink).font(.caption)
                }
                .frame(minWidth: 200, alignment: .leading)
                Divider()
                // 4. Usage
                VStack(alignment: .leading, spacing: 4) {
                    Text(L.s("storage.strip.usage", "Usage")).font(.caption).foregroundStyle(.secondary)
                    FactRow(L.s("storage.nvme.written", "Data written"), s.dataWrittenBytes.map { Format.bytes($0) })
                    FactRow(L.s("storage.nvme.read", "Data read"), s.dataReadBytes.map { Format.bytes($0) })
                    FactRow(L.s("storage.nvme.hours", "Powered-on time"), s.powerOnHours.map { Format.duration($0 * 3600) })
                    FactRow(L.s("storage.nvme.cycles", "Times turned on"), s.powerCycles.map { Format.number($0, decimals: 0) })
                    if let f = forecast, f.yearsLeft <= 1 {
                        Text(SmartHistory.forecastText(f)).font(.caption).foregroundStyle(p.critical)
                    }
                }
                .frame(minWidth: 180, alignment: .leading)
            }
        } else {
            HStack(spacing: 8) {
                Image(systemName: "info.circle").foregroundStyle(.secondary)
                Text(noSmartText).font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    var temperature: Double? {
        if disk.kind == .appleInternal, let t = hub.latest?.ssdTemp { return t }
        return disk.smart?.temperatureC
    }

    /// SSD normal < 55 °C, too hot ≥ 70; HDD normal < 46, too hot ≥ 55.
    func zone(_ t: Double) -> Severity {
        let (warm, hot) = disk.isRotational ? (46.0, 55.0) : (55.0, 70.0)
        return t >= hot ? .critical : t >= warm ? .info : .ok
    }
    func zoneText(_ t: Double) -> String {
        switch zone(t) {
        case .critical: return L.s("storage.temp.hot", "Too hot")
        case .info: return L.s("storage.temp.warm", "Warm")
        default: return L.s("storage.temp.normal", "Normal")
        }
    }

    var helpText: String {
        var lines = [verdict.headline]
        lines += verdict.reasons.map { "• " + $0.title }
        if let f = forecast { lines.append(SmartHistory.forecastText(f)) }
        if !verdict.notes.isEmpty { lines.append(verdict.notes.joined(separator: ", ")) }
        return lines.joined(separator: "\n")
    }

    var noSmartText: String {
        if disk.smart?.overallOK == true {
            return L.s("storage.strip.basic", "macOS reports the SMART status as Verified. Detailed health values are not available for this drive.")
        }
        switch disk.kind {
        case .usbStick, .sdCard:
            return L.s("storage.strip.no-smart-stick", "USB sticks and memory cards do not report health data. A surface scan is the way to check them.")
        default:
            return L.s("storage.strip.no-smart", "This drive does not report health data to macOS (USB enclosures usually hide it). A surface scan still checks it.")
        }
    }
}
