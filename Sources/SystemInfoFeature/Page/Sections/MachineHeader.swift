import SwiftUI
import AppKit
import CheckupCore

/// Header: drawing of this Mac, its name and key facts, the macOS box with the update timeline, and the
/// "To check" list (hidden when nothing needs attention).
struct MachineHeader: View {
    let inv: HardwareInventory
    let reveal: Bool
    let now: Date
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let attention = Attention.items(inv, now: now)
        SectionCard(alert: attention.isEmpty ? nil : Severity.worst(attention.map(\.severity))) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 20) { machine; Divider(); osBox }
                VStack(alignment: .leading, spacing: 14) { machine; Divider(); osBox }
            }
            if !attention.isEmpty {
                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    Text(L.s("sysinfo.attn.title", "To check · {0}", attention.count)).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    ProblemList(attention, allGoodText: L.s("sysinfo.attn.none", "Nothing needs attention"))
                }
            }
        }
    }

    private var machine: some View {
        HStack(alignment: .top, spacing: 16) {
            IllustrationView(Catalog.illustration(Catalog.machineKey(formFactor: inv.machine.formFactor), inventory: inv))
                .frame(width: 150, height: 96)
            VStack(alignment: .leading, spacing: 4) {
                Text(inv.machine.marketingName ?? inv.machine.machineName ?? "Mac").font(.title3.weight(.semibold)).textSelection(.enabled)
                Text([inv.chip.name, inv.memory.totalBytes.map { Format.bytes($0) }].compactMap { $0 }.joined(separator: " · "))
                    .foregroundStyle(.secondary)
                ForEach(InfoCards.machineFacts(inv, now: now).filter { ![L.s("sysinfo.machine.model", "Model"), L.s("sysinfo.machine.chip", "Chip"), L.s("sysinfo.machine.memory", "Memory")].contains($0.label) }) { f in
                    FactLine(fact: f, reveal: reveal)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var osBox: some View {
        let os = inv.os
        let name = os.major.flatMap { MacOSSupport.marketingName(major: $0) }
        return VStack(alignment: .leading, spacing: 6) {
            Text(["macOS", name, os.productVersion].compactMap { $0 }.joined(separator: " ")).font(.headline)
            if let b = os.build { Text(L.s("sysinfo.os.build", "Build {0}", b)).font(.caption).foregroundStyle(.secondary) }
            UpdateTimeline(points: InfoCards.timeline(os, now: now)).frame(height: 40)
            if let mode = inv.power.flatMap(InfoCards.energyMode) { FactLine(fact: InfoFact(L.s("sysinfo.power.mode", "Energy mode"), mode), reveal: true) }
            if let disk = os.bootVolume { FactLine(fact: InfoFact(L.s("sysinfo.os.startupDisk", "Start-up disk"), disk), reveal: true) }
            if let major = os.major {
                switch MacOSSupport.status(major: major) {
                case .unsupported: StatusPill(L.s("sysinfo.os.noUpdates", "No security updates"), severity: .critical)
                case .current, .newer: StatusPill(L.s("sysinfo.os.current", "Current version"), severity: .ok)
                case .supported: StatusPill(L.s("sysinfo.os.supported", "Receives security updates"), severity: .ok)
                }
            }
        }
        .frame(minWidth: 240, alignment: .leading)
    }
}

/// Installed -> last update -> today on one line.
struct UpdateTimeline: View {
    let points: [(label: String, date: Date, fraction: Double)]
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width - 12
            ZStack(alignment: .topLeading) {
                Capsule().fill(Color.secondary.opacity(0.25)).frame(width: w, height: 3).offset(x: 6, y: 8)
                ForEach(Array(points.enumerated()), id: \.offset) { idx, p in
                    let x = 6 + w * p.fraction
                    Circle().fill(idx == points.count - 1 ? Color.accentColor : Palette.current(scheme).muted)
                        .frame(width: 9, height: 9).offset(x: x - 4.5, y: 5)
                    VStack(spacing: 0) {
                        Text(p.label).font(.caption2.weight(.medium))
                        Text(Format.date(p.date)).font(.caption2).foregroundStyle(.secondary)
                    }
                    .fixedSize()
                    .frame(width: 90, alignment: idx == 0 ? .leading : (idx == points.count - 1 ? .trailing : .center))
                    .offset(x: idx == 0 ? max(0, x - 6) : (idx == points.count - 1 ? x - 84 : x - 45), y: 15)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Label/value line with copy-to-clipboard (context menu and hover button) and serial masking.
struct FactLine: View {
    let fact: InfoFact
    let reveal: Bool
    @State private var hover = false
    @State private var copied = false
    @Environment(\.colorScheme) private var scheme

    var shown: String { fact.sensitive && !reveal ? InventoryStore.mask(fact.value) : fact.value }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(fact.label).foregroundStyle(.secondary).frame(minWidth: 120, alignment: .leading)
            Text(shown)
                .foregroundStyle(fact.severity.map { $0 >= .warning ? Palette.current(scheme).color(for: $0) : Color.primary } ?? .primary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button { copy() } label: { Image(systemName: copied ? "checkmark" : "doc.on.doc").font(.caption2) }
                .buttonStyle(.plain).foregroundStyle(.secondary)
                .opacity(hover || copied ? 1 : 0)
                .help(L.s("sysinfo.copy", "Copy"))
        }
        .font(.callout)
        .onHover { hover = $0 }
        .contextMenu { Button(L.s("sysinfo.copy", "Copy")) { copy() } }
    }

    private func copy() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(fact.value, forType: .string)
        copied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
    }
}
