import SwiftUI
import CheckupCore

struct BatteryHealthCard: View {
    @ObservedObject private var store = PowerStore.shared
    @State private var showDetails = false

    var body: some View {
        if let b = store.battery {
            let trusted = store.assessment?.healthTrusted ?? true
            let macOSPercent = store.profile?.maximumCapacityPercent
            let percent = macOSPercent ?? b.healthPercent
            let v = BatteryVerdict.health(maxCapacityPercent: percent, cycles: b.cycleCount, designCycles: b.designCycleCount,
                                          condition: store.profile?.condition, temperatureC: b.temperatureC)
            SectionCard(L.s("power.health.title", "Battery health"), alert: trusted && v.severity >= .warning ? v.severity : nil) {
                HStack(alignment: .top, spacing: 20) {
                    if trusted, let pc = percent {
                        DialGauge(fraction: pc / 100, label: Format.percent(pc), severity: v.severity)
                            .frame(width: 110, height: 110)
                    } else {
                        DialGauge(fraction: 0, label: "", severity: nil).frame(width: 110, height: 110)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        if trusted {
                            HStack { Text(v.headline).font(.title3.weight(.semibold)); StatusPill(v.headline, severity: v.severity) }
                        } else {
                            Text(L.s("power.health.notConfirmed", "Not confirmed: this figure is reported by the battery itself, which is not taking charge now."))
                                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                        if percent == nil {
                            Text(L.s("power.health.unknownText", "The battery does not report its design capacity, so its health cannot be worked out."))
                                .foregroundStyle(.secondary)
                        }
                        FactRow(L.s("power.health.holdsNow", "Holds now"), b.fullChargeWh.map { Format.number($0, decimals: 1) + " Wh" })
                        FactRow(L.s("power.health.whenNew", "When new"), b.designWh.map { Format.number($0, decimals: 1) + " Wh" })
                        FactRow(L.s("power.health.wear", "Wear"), percent.map { Format.percent(max(0, 100 - $0)) })
                        FactRow(L.s("power.health.condition", "macOS says"), store.profile?.condition.map { c in
                            macOSPercent.map { L.s("power.health.conditionMax", "{0}, maximum capacity {1}", c, Format.percent($0)) } ?? c
                        })
                        if let ours = b.healthPercent, let theirs = macOSPercent, abs(ours - theirs) >= 5 {
                            Text(L.s("power.health.differs", "The raw battery counters give {0}. macOS rounds and smooths this figure; both describe the same battery.", Format.percent(ours)))
                                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                        if let c = b.cycleCount {
                            Text(b.designCycleCount.map { L.s("power.health.cyclesLine", "{0} charge cycles of the {1} it is designed for.", c, $0) }
                                 ?? L.s("power.health.cyclesOnly", "{0} charge cycles.", c))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                if trusted { ProblemList(v.reasons, allGoodText: L.s("power.health.allGood", "The battery is in good condition.")) }
                DisclosureGroup(L.s("power.health.details", "Details"), isExpanded: $showDetails) {
                    VStack(alignment: .leading, spacing: 3) {
                        FactRow(L.s("power.health.maker", "Maker"), b.manufacturer)
                        FactRow(L.s("power.health.made", "Made"), b.manufactureDate.map { Format.date($0) })
                        FactRow(L.s("power.health.device", "Battery controller"), b.deviceName)
                        FactRow(L.s("power.health.serial", "Serial number"), b.serial)
                        FactRow(L.s("power.health.design", "Design capacity"), b.designCapacity.map { "\(Int($0)) mAh" })
                        FactRow(L.s("power.health.fullNow", "Full charge now"), b.fullChargeCapacity.map { "\(Int($0)) mAh" })
                    }
                    .padding(.top, 4)
                }
            }
        }
    }
}
