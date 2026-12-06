import SwiftUI
import CheckupCore

enum StartupFacts {
    /// Plain words for hibernatemode (pure).
    static func hibernationText(_ mode: Int?) -> String? {
        switch mode {
        case 0?: return L.s("power.boot.hib0", "Off: memory stays powered during sleep only")
        case 3?: return L.s("power.boot.hib3", "Safe sleep: memory is also saved to disk, so nothing is lost if power runs out")
        case 25?: return L.s("power.boot.hib25", "Hibernate: memory is saved to disk and powered off (slower wake)")
        case let m?: return L.s("power.boot.hibOther", "Custom mode {0}", m)
        case nil: return nil
        }
    }

    /// AutoBoot nvram value: %03 = start when the lid opens or power is connected, %00 = do not.
    static func autoBootEnabled(_ value: String?) -> Bool? {
        guard let v = value?.lowercased() else { return nil }
        if v == "%00" || v == "false" { return false }
        if v.hasPrefix("%0") || v == "true" { return true }
        return nil
    }

    static func sleepImageSize() -> UInt64? {
        (try? FileManager.default.attributesOfItem(atPath: "/var/vm/sleepimage")[.size] as? NSNumber)?.uint64Value
    }
}

struct StartupCard: View {
    @ObservedObject private var store = PowerStore.shared

    var body: some View {
        SectionCard(L.s("power.boot.title", "Start-up and shut-down")) {
            restartTile
            Divider()
            sleepTile
            Divider()
            startOptions
            HStack {
                Spacer()
                Button(L.s("power.boot.restoreDefaults", "Restore default energy settings")) { Task { await EnergyDefaults.confirmAndRestore() } }
            }
        }
    }

    private var restartTile: some View {
        let days = Int(MachineInfo.current.uptime / 86400)
        let old = days >= PowerCheck.restartDays
        return HStack(alignment: .top) {
            Image(systemName: "arrow.clockwise.circle").font(.title2).foregroundStyle(old ? Color.orange : .secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(days == 0 ? L.s("power.boot.restartToday", "Last restart: today") : L.s("power.boot.restartDays", "Last restart: {0} days ago", days)).font(.headline)
                if let b = MachineInfo.current.bootTime { Text(Format.date(b, time: true)).font(.caption).foregroundStyle(.secondary) }
                Text(old ? L.s("power.boot.restartAdvice", "A restart now and then installs pending updates and frees memory.")
                         : L.s("power.boot.noFastStartup", "macOS has no Fast Startup: Shut Down always turns the Mac fully off."))
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Button(L.s("power.action.restart", "Restart now")) { Task { await PowerActions.restart() } }
        }
    }

    private var sleepTile: some View {
        let src: PowerSource = store.hasBattery ? .battery : .ac
        return VStack(alignment: .leading, spacing: 4) {
            Text(L.s("power.boot.sleepType", "Sleep type")).font(.headline)
            Text(L.s("power.boot.sleepTypeText", "Apple silicon uses an always-ready low-power sleep. While asleep the Mac wakes briefly without turning on the screen (dark wakes) for Power Nap, push notifications and maintenance."))
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            FactRow(PowerKeys.label("hibernatemode"), StartupFacts.hibernationText(store.int("hibernatemode", src)))
            FactRow(PowerKeys.label("standby"), store.value("standby", src).map { PowerKeys.valueText("standby", $0) })
            FactRow(L.s("power.boot.sleepImage", "Sleep image on disk"), StartupFacts.sleepImageSize().map { Format.bytes($0) })
            if let sc = store.stats["Sleep Count"] {
                FactRow(L.s("power.boot.stats", "Since start-up"),
                        L.s("power.boot.statsValue", "{0} sleeps, {1} dark wakes, {2} wakes by you", sc, store.stats["Dark Wake Count"] ?? 0, store.stats["User Wake Count"] ?? 0))
            }
            Text(L.s("power.boot.hibernateNote", "Apple advises against changing the hibernation mode, so it is shown here but not offered as a switch."))
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var startOptions: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let v = store.value("autorestart", .ac) {
                Toggle(PowerKeys.label("autorestart"), isOn: Binding(get: { v == "1" }, set: { on in
                    Task { await PowerActions.confirmAndApply([PmsetChange(source: .ac, key: "autorestart", value: on ? "1" : "0")],
                                                              title: "\(PowerKeys.label("autorestart")): \(PowerKeys.valueText("autorestart", on ? "1" : "0"))",
                                                              message: L.s("power.boot.autorestartText", "After a power cut the Mac starts again by itself when power returns.")) }
                }))
            }
            if store.hasBattery, let enabled = StartupFacts.autoBootEnabled(store.nvram["AutoBoot"]) {
                Toggle(L.s("power.autoboot.title", "Start up when the lid opens or power is connected"), isOn: Binding(get: { enabled }, set: { on in
                    Task { await setAutoBoot(on) }
                }))
            }
            let starts = store.schedule.filter { $0.repeating && ($0.type.contains("poweron") || $0.type.contains("wake")) }
            ForEach(starts) { e in Label(L.s("power.boot.scheduledStart", "Scheduled start-up: {0}", e.text), systemImage: "calendar.badge.clock") }
            if store.value("autorestart", .ac) == nil && starts.isEmpty && !store.hasBattery {
                Text(L.s("power.boot.noOptions", "This Mac reports no start-up options.")).foregroundStyle(.secondary)
            }
            UndoLink(prefixes: ["power.pmset.ac.autorestart", "power.nvram.AutoBoot"])
        }
    }

    @MainActor
    private func setAutoBoot(_ on: Bool) async {
        let value = on ? "%03" : "%00"
        guard Confirm.ask(title: L.s("power.autoboot.title", "Start up when the lid opens or power is connected"),
                          message: on ? L.s("power.autoboot.onText", "The Mac will start by itself when you open the lid or connect power.")
                                      : L.s("power.autoboot.offText", "The Mac will only start when you press the power button."),
                          details: [CommandRunner.shellCommand("/usr/sbin/nvram", ["AutoBoot=\(value)"])],
                          confirmTitle: L.s("power.confirm.change", "Change")) else { return }
        let r = await PowerJournal.setAutoBoot(value, original: store.nvram["AutoBoot"])
        if case .failed(let m) = r { Confirm.inform(title: L.s("power.apply.failed", "The setting was not changed"), message: m) }
        await store.refresh()
    }
}
