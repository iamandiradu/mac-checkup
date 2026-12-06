import SwiftUI
import AppKit
import CheckupCore

enum WakeFacts {
    /// kern.waketime / kern.sleeptime / kern.boottime (struct timeval).
    static func sysctlTime(_ name: String) -> Date? {
        var tv = Darwin.timeval()
        var size = MemoryLayout<Darwin.timeval>.size
        guard sysctlbyname(name, &tv, &size, nil, 0) == 0, tv.tv_sec > 0 else { return nil }
        return Date(timeIntervalSince1970: Double(tv.tv_sec) + Double(tv.tv_usec) / 1e6)
    }
    static var lastWake: Date? { sysctlTime("kern.waketime") }
    static var lastSleep: Date? { sysctlTime("kern.sleeptime") }
    static var wakeReason: String? { Sysctl.string("kern.wakereason").flatMap { $0.isEmpty ? nil : $0 } }

    /// "Allow Bluetooth devices to wake this computer".
    static func bluetoothWake() async -> Bool? {
        let r = await PowerEnvironment.shell.run("/usr/bin/defaults", ["-currentHost", "read", "com.apple.Bluetooth", "RemoteWakeEnabled"], timeout: 5)
        guard r.ok else { return nil }
        return r.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "1"
    }

    /// Plain name for a kernel assertion owner ("IOSkywalkNetworkBSDClient" en0 → network card).
    static func deviceText(_ k: KernelAssertion) -> String {
        let o = k.owner.lowercased(), d = k.description
        if o.contains("network") || d.hasPrefix("en") { return L.s("power.awake.devNetwork", "Network connection {0}", d) }
        if o.contains("usb") { return L.s("power.awake.devUSB", "USB device {0}", d) }
        if o.contains("audio") { return L.s("power.awake.devAudio", "Audio device {0}", d) }
        if o.contains("thunderbolt") { return L.s("power.awake.devTB", "Thunderbolt device {0}", d) }
        return [d, k.owner].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

struct AwakeCard: View {
    @ObservedObject private var store = PowerStore.shared
    @State private var bluetoothWake: Bool?
    @State private var showHidden = false

    var body: some View {
        let blockers = store.visibleAssertions
        let wakes = store.schedule
        let count = blockers.filter { $0.category != .background }.count + wakes.filter { !$0.repeating }.count
        SectionCard(L.s("power.awake.cardTitle", "What keeps the Mac awake"),
                    subtitle: count == 0 ? L.s("power.awake.nothing", "Nothing keeps the Mac awake") : L.s("power.awake.count", "{0} things keep the Mac awake or wake it", count),
                    accessory: {
                        Button(L.s("power.action.sleepNow", "Sleep now")) { Task { await PowerActions.sleepNow() } }
                    }) {
            if store.phase == .loading && store.assertions.processes.isEmpty {
                StateView(.loading(nil))
            } else if !store.assertionsReadable {
                StateView(.failed(L.s("power.awake.unreadable", "The list of sleep requests could not be read (pmset -g assertions did not answer).")))
            } else {
                stopSleep(blockers)
                Divider()
                wakeList(wakes)
                Divider()
                canWake
            }
        }
        .task { bluetoothWake = await WakeFacts.bluetoothWake() }
    }

    // MARK: Stop sleep

    @ViewBuilder
    private func stopSleep(_ list: [PowerAssertion]) -> some View {
        Text(L.s("power.awake.stopSleep", "Stop sleep")).font(.subheadline.weight(.semibold))
        let groups: [(PowerAssertion.Category, String)] = [
            (.screen, L.s("power.awake.catScreen", "Keep the screen on")),
            (.sleep, L.s("power.awake.catSleep", "Block sleep")),
            (.background, L.s("power.awake.catBackground", "Background work (short, ends by itself)")),
        ]
        if list.isEmpty {
            Text(L.s("power.awake.noBlockers", "No app is stopping sleep right now.")).foregroundStyle(.secondary)
        }
        ForEach(groups, id: \.0.rawValue) { cat, title in
            let items = list.filter { $0.category == cat }
            if !items.isEmpty {
                Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                ForEach(items) { a in assertionRow(a) }
            }
        }
        if !store.assertions.kernel.isEmpty {
            Text(L.s("power.awake.devices", "Devices and drivers")).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            ForEach(store.assertions.kernel, id: \.description) { k in
                Label(WakeFacts.deviceText(k), systemImage: "cpu").foregroundStyle(.secondary).help("\(k.type) · \(k.owner)")
            }
        }
        if !store.hiddenAssertions.isEmpty {
            DisclosureGroup(L.s("power.awake.hiddenCount", "{0} hidden from this list", store.hiddenAssertions.count), isExpanded: $showHidden) {
                ForEach(store.hiddenAssertions) { a in
                    HStack {
                        Text("\(AppNaming.friendly(a.process)) — \(a.name)").foregroundStyle(.secondary)
                        Text(L.s("power.awake.ignoredNote", "hidden — still stops sleep")).font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button(L.s("power.undo.confirm", "Undo")) { store.unhide(a) }.buttonStyle(.accentLink)
                    }
                }
            }
        }
    }

    private func assertionRow(_ a: PowerAssertion) -> some View {
        let app = NSRunningApplication(processIdentifier: a.pid)
        let behalf = a.createdForPID.flatMap { NSRunningApplication(processIdentifier: $0)?.localizedName }
        let name = app?.localizedName ?? AppNaming.friendly(a.process)
        return HStack(spacing: 8) {
            if let icon = app?.icon { Image(nsImage: icon).resizable().frame(width: 18, height: 18) }
            else { Image(systemName: "gearshape").frame(width: 18, height: 18).foregroundStyle(.secondary) }
            VStack(alignment: .leading, spacing: 1) {
                Text(behalf.map { L.s("power.awake.onBehalf", "{0} (for {1})", name, $0) } ?? name)
                Text([a.name, a.ageSeconds.map { L.s("power.awake.since", "for {0}", Format.duration($0)) }].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            .help("\(a.type) · pid \(a.pid)")
            Spacer()
            if let app, app.activationPolicy == .regular {
                Button(L.s("power.action.open", "Open")) { PowerActions.open(pid: a.pid) }.buttonStyle(.accentLink)
                Button(L.s("power.action.quit", "Quit app")) { Task { await PowerActions.quit(pid: a.pid, name: name) } }.buttonStyle(.accentLink)
            }
            Button(L.s("power.awake.hide", "Hide")) { store.hide(a) }.buttonStyle(.accentLink)
                .help(L.s("power.awake.hideHelp", "Only hides it from this list. macOS still lets it stop sleep; there is no system setting to ignore a request."))
        }
    }

    // MARK: Wake the Mac

    @ViewBuilder
    private func wakeList(_ events: [ScheduledEvent]) -> some View {
        Text(L.s("power.awake.wakeTitle", "Wake the Mac")).font(.subheadline.weight(.semibold))
        if let w = WakeFacts.lastWake {
            HStack {
                Text(L.s("power.awake.lastWake", "Last wake: {0} ago", Format.duration(Date().timeIntervalSince(w))))
                if let r = WakeFacts.wakeReason {
                    Text("— " + WakeCause.describe(r)).foregroundStyle(.secondary).help(r)
                }
            }
        }
        let single = events.filter { !$0.repeating }
        if single.isEmpty && !events.contains(where: \.repeating) {
            Text(L.s("power.awake.noScheduled", "No scheduled wake-ups.")).foregroundStyle(.secondary)
        }
        ForEach(single) { e in
            HStack {
                Image(systemName: "alarm").foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(e.date.map { Format.date($0, time: true) } ?? e.text)
                    Text(e.isSystem ? L.s("power.awake.systemWake", "macOS maintenance ({0})", e.owner ?? "") : (e.owner ?? e.type))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                if !e.isSystem, e.date != nil {
                    Button(L.s("power.action.cancelWake", "Cancel")) { Task { await PowerActions.cancel(e) } }.buttonStyle(.accentLink)
                }
            }
        }
        ForEach(events.filter(\.repeating)) { e in
            Label(L.s("power.awake.repeating", "Repeating: {0}", e.text), systemImage: "repeat").foregroundStyle(.secondary)
        }
    }

    // MARK: Can wake it

    @ViewBuilder
    private var canWake: some View {
        Text(L.s("power.awake.canWake", "Can wake it")).font(.subheadline.weight(.semibold))
        let src: PowerSource = store.hasBattery && SensorHub.isOnBattery() ? .battery : .ac
        VStack(alignment: .leading, spacing: 4) {
            Label(L.s("power.awake.keyboard", "Keyboard, trackpad or mouse"), systemImage: "keyboard")
            if store.hasBattery { Label(L.s("power.awake.lidOpen", "Opening the lid"), systemImage: "laptopcomputer") }
            ForEach(["womp", "powernap", "tcpkeepalive", "proximitywake"], id: \.self) { key in
                if let v = store.value(key, src) {
                    HStack {
                        Label(PowerKeys.label(key), systemImage: key == "womp" ? "network" : key == "powernap" ? "moon.zzz" : "dot.radiowaves.left.and.right")
                        Spacer()
                        if key == "womp" || key == "powernap" {
                            Toggle("", isOn: Binding(get: { v == "1" }, set: { on in
                                Task { await PowerActions.confirmAndApply([PmsetChange(source: src, key: key, value: on ? "1" : "0")],
                                                                          title: "\(PowerKeys.label(key)) (\(src.title.lowercased())): \(PowerKeys.valueText(key, on ? "1" : "0"))",
                                                                          message: key == "womp" ? L.s("power.womp.text", "With this on, network traffic (for example someone opening a shared folder) can wake the Mac.")
                                                                                                 : L.s("power.powernap.text", "Power Nap lets the Mac check mail, update iCloud and make backups while asleep.")) }
                            })).labelsHidden().toggleStyle(.switch).controlSize(.small)
                        } else {
                            Text(PowerKeys.valueText(key, v)).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            if let bt = bluetoothWake {
                HStack {
                    Label(L.s("power.awake.bluetooth", "Bluetooth keyboards and mice"), systemImage: "wave.3.right")
                    Spacer()
                    Text(bt ? L.s("power.value.on", "On") : L.s("power.value.off", "Off")).foregroundStyle(.secondary)
                }
            }
            Text(L.s("power.awake.noPerDevice", "macOS has no per-device switch for waking; the settings above are what can be changed."))
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
