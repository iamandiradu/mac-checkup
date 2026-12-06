import SwiftUI
import CheckupCore

/// System card: OS version (large) and build, security state, machine facts; plus the Hardware row.
/// Clicking opens System Information.
struct SystemCard: View {
    let facts: SystemFacts?
    let loading: Bool
    let snapshot: SensorSnapshot?
    let gpu: GPUFacts?
    let bootVolume: VolumeUsage?
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        SectionCard(L.s("dash.sys.title", "System"),
                    accessory: {
                        Button(L.s("dash.sys.more", "System Information")) { AppRouter.shared.navigate(to: .systemInfo) }
                            .buttonStyle(.accentLink).font(.caption)
                    }) {
            if let facts {
                content(facts)
            } else if loading {
                StateView(.loading(L.s("dash.sys.loading", "Reading system facts…"))).frame(height: 80)
            } else {
                StateView(.failed(L.s("dash.sys.failed", "System facts could not be read."))).frame(height: 80)
            }
        }
    }

    @ViewBuilder
    private func content(_ f: SystemFacts) -> some View {
        HStack(alignment: .top, spacing: 20 * theme.scale) {
            VStack(alignment: .leading, spacing: 2) {
                Text(f.osName).font(.caption).foregroundStyle(.secondary)
                Text(f.osVersion ?? "—").font(.system(size: 30 * theme.scale, weight: .semibold, design: .rounded))
                if let b = f.osBuild { Text(L.s("dash.sys.build", "Build {0}", b)).font(.caption).foregroundStyle(.secondary) }
                Text(f.architecture + " · " + L.s("dash.sys.appleSilicon", "Apple silicon")).font(.caption).foregroundStyle(.secondary)
            }
            .frame(minWidth: 140, alignment: .leading)
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 4) {
                let cells = factCells(f)
                ForEach(0..<Int((Double(cells.count) / 3).rounded(.up)), id: \.self) { r in
                    GridRow {
                        ForEach(0..<3, id: \.self) { c in
                            let i = r * 3 + c
                            if i < cells.count { cell(cells[i]) } else { Color.clear.frame(height: 1) }
                        }
                    }
                }
            }
        }
        Divider()
        hardwareRow(f)
    }

    private struct Cell: Identifiable { var label: String; var value: String; var severity: Severity?; var id: String { label } }

    private func factCells(_ f: SystemFacts) -> [Cell] {
        var c: [Cell] = []
        func add(_ l: String, _ v: String?, _ s: Severity? = nil) { if let v, !v.isEmpty { c.append(Cell(label: l, value: v, severity: s)) } }
        if let d = f.lastUpdate {
            let days = f.daysSinceUpdate() ?? 0
            add(L.s("dash.sys.lastUpdate", "Last update"),
                days > SystemFacts.oldUpdateDays ? L.s("dash.sys.updateOld", "{0} · check ({1} days)", Format.date(d), days) : Format.date(d),
                days > SystemFacts.oldUpdateDays ? .warning : nil)
        }
        add(L.s("dash.sys.installed", "Installed"), f.installDate.map { Format.date($0) })
        add(L.s("dash.sys.sip", "System Integrity Protection"), f.sipEnabled.map { $0 ? L.s("dash.on", "On") : L.s("dash.off", "Off") }, f.sipEnabled == false ? .warning : nil)
        add(L.s("dash.sys.secureBoot", "Secure Boot"), f.secureBoot, f.secureBoot?.lowercased().contains("permissive") == true ? .warning : nil)
        add(L.s("dash.sys.fileVault", "FileVault"), f.fileVaultOn.map { $0 ? L.s("dash.on", "On") : L.s("dash.off", "Off") }, f.fileVaultOn == false ? .warning : nil)
        add(L.s("dash.sys.secureEnclave", "Secure Enclave"), L.s("dash.sys.builtIn", "Built in"))
        add(L.s("dash.sys.firmware", "Firmware (iBoot)"), f.firmware)
        add(L.s("dash.sys.model", "Model"), [f.modelName, f.modelIdentifier].compactMap { $0 }.joined(separator: " · "))
        add(L.s("dash.sys.modelNumber", "Model number"), f.modelNumber)
        add(L.s("dash.sys.computerName", "Computer name"), f.computerName)
        add(L.s("dash.sys.hostName", "Local host name"), f.localHostName)
        add(L.s("dash.sys.serial", "Serial number"), f.serialNumber)
        add(L.s("dash.sys.uptime", "Uptime"), Format.duration(MachineInfo.current.uptime))
        add(L.s("dash.sys.energy", "Energy mode"), f.energyMode?.title)
        add(L.s("dash.sys.powerSource", "Power source"), powerSource)
        add(L.s("dash.sys.display", "Display"), gpu?.resolution.map { r in gpu?.displayName.map { "\($0) · \(r)" } ?? r })
        add(L.s("dash.sys.bluetooth", "Bluetooth"), f.bluetooth.map { $0 ? L.s("dash.sys.present", "Present") : L.s("dash.sys.absent", "Not found") })
        add(L.s("dash.sys.activationLock", "Activation Lock"), f.activationLock.map { $0 ? L.s("dash.on", "On") : L.s("dash.off", "Off") })
        add(L.s("dash.sys.mdm", "Managed (MDM)"), f.mdmEnrolled.map { $0 ? L.s("dash.yes", "Yes") : L.s("dash.no", "No") })
        if f.bootMode == "safe_boot" { add(L.s("dash.sys.bootMode", "Start-up mode"), L.s("dash.sys.safeBoot", "Safe mode"), .warning) }
        return c
    }

    private var powerSource: String? {
        guard let s = snapshot else { return nil }
        if s.battery == nil && !MachineInfo.current.hasBattery { return L.s("dash.sys.ac", "Power adapter") }
        if s.onBattery { return L.s("dash.sys.battery", "Battery") }
        if let w = s.battery?.adapterWatts, w > 0 { return L.s("dash.sys.acWatts", "Power adapter ({0} W)", w) }
        return L.s("dash.sys.ac", "Power adapter")
    }

    private func cell(_ c: Cell) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(c.label).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            Text(c.value).font(.caption.weight(.medium)).lineLimit(1).truncationMode(.middle)
                .foregroundStyle(c.severity.map { Palette.current(scheme).color(for: $0) } ?? Color.primary)
                .textSelection(.enabled)
        }
    }

    private func hardwareRow(_ f: SystemFacts) -> some View {
        let items: [(String, String, String?)] = [
            ("cpu", L.s("dash.hw.chip", "Chip"), [f.chip, f.cores].compactMap { $0 }.joined(separator: " · ")),
            ("memorychip", L.s("dash.hw.memory", "Memory"), f.memoryBytes.map { Format.bytes($0) + " " + L.s("dash.hw.unified", "unified") }),
            ("internaldrive", L.s("dash.hw.storage", "Storage"), bootVolume.map { Format.bytes($0.totalBytes) + " SSD" }),
            ("display", L.s("dash.hw.display", "Display"), gpu?.resolution),
            ("square.stack.3d.up", L.s("dash.hw.graphics", "Graphics"), gpu?.coreCount.map { L.s("dash.hw.gpuCores", "{0} GPU cores", $0) } ?? gpu?.deviceName),
        ]
        return HStack(spacing: 14) {
            Text(L.s("dash.hw.title", "Hardware")).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            ForEach(items.filter { ($0.2 ?? "").isEmpty == false }, id: \.1) { item in
                Label { Text(item.2 ?? "").font(.caption).lineLimit(1) } icon: { Image(systemName: item.0).foregroundStyle(.secondary) }
                    .help(item.1)
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
        .onTapGesture { AppRouter.shared.navigate(to: .systemInfo, target: "hardware") }
    }
}
