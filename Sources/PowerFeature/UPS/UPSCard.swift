import SwiftUI
import IOKit.ps
import CheckupCore

struct UPSInfo: Equatable, Sendable, Identifiable {
    var name: String
    var percent: Double?
    var onUPSBattery: Bool
    var minutesToEmpty: Int?
    var isCharging: Bool
    var id: String { name }
}

enum UPSReader {
    /// Pure: IOPS power source descriptions → UPS entries (type "UPS").
    static func parse(_ descriptions: [[String: Any]]) -> [UPSInfo] {
        descriptions.compactMap { d in
            guard (d[kIOPSTypeKey] as? String) == kIOPSUPSType else { return nil }
            let cur = (d[kIOPSCurrentCapacityKey] as? NSNumber)?.doubleValue
            let max = (d[kIOPSMaxCapacityKey] as? NSNumber)?.doubleValue ?? 100
            let state = d[kIOPSPowerSourceStateKey] as? String
            var tte = (d[kIOPSTimeToEmptyKey] as? NSNumber)?.intValue
            if let t = tte, t <= 0 { tte = nil }
            return UPSInfo(name: d[kIOPSNameKey] as? String ?? "UPS",
                           percent: cur.map { max > 0 ? $0 / max * 100 : $0 },
                           onUPSBattery: state == kIOPSBatteryPowerValue,
                           minutesToEmpty: tte,
                           isCharging: (d[kIOPSIsChargingKey] as? Bool) ?? false)
        }
    }

    /// pmset UPS threshold: positive number = active, -1 / 0 / unreadable = off (pure).
    static func threshold(_ value: String?) -> Int? {
        guard let v = value.flatMap({ Int($0) }), v > 0 else { return nil }
        return v
    }

    static func read() -> [UPSInfo] {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return [] }
        let ds = list.compactMap { IOPSGetPowerSourceDescription(info, $0)?.takeUnretainedValue() as? [String: Any] }
        return parse(ds)
    }
}

struct UPSCard: View {
    @ObservedObject private var store = PowerStore.shared
    @State private var ups: [UPSInfo] = []

    var body: some View {
        Group {
            if !ups.isEmpty {
                SectionCard(L.s("power.ups.title", "UPS (uninterruptible power supply)")) {
                    ForEach(ups) { u in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(u.name).font(.headline)
                                StatusPill(u.onUPSBattery ? L.s("power.ups.onBattery", "On UPS battery") : L.s("power.ups.onMains", "On mains power"),
                                           severity: u.onUPSBattery ? .warning : .ok)
                            }
                            FactRow(L.s("power.ups.charge", "Charge"), u.percent.map { Format.percent($0) })
                            FactRow(L.s("power.ups.left", "Time left on UPS battery"), u.minutesToEmpty.map { Format.duration(Double($0) * 60) })
                            // pmset reports a disabled threshold as -1 (or 0 for haltafter): hidden, not shown as a value.
                            if let v = UPSReader.threshold(store.value("haltlevel", .ups)) {
                                FactRow(L.s("power.ups.haltLevel", "Shut down when UPS charge falls to"), "\(v) %")
                            }
                            if let v = UPSReader.threshold(store.value("haltremain", .ups)) {
                                FactRow(L.s("power.ups.haltRemain", "Shut down when this many minutes remain"), "\(v)")
                            }
                            if let v = UPSReader.threshold(store.value("haltafter", .ups)) {
                                FactRow(L.s("power.ups.haltAfter", "Shut down after this many minutes on UPS"), "\(v)")
                            }
                        }
                    }
                }
            }
        }
        // Re-read with every page refresh (a UPS can be plugged in while the app runs).
        .task(id: store.lastRefresh) { ups = await Task.detached { UPSReader.read() }.value }
    }
}
