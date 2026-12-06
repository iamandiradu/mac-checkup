import SwiftUI
import CheckupCore

/// One component card: icon, name (click = search online), headline, state, facts, sub-items and a drawing.
struct ComponentCardView: View {
    let card: InfoCard
    let inventory: HardwareInventory
    let reveal: Bool
    let slowState: SlowStatus
    let retry: (String) -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        SectionCard(alert: (card.severity ?? .ok) >= .warning ? card.severity : nil) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 8) {
                    titleRow
                    if let h = card.headline { Text(h).font(.callout.weight(.medium)).textSelection(.enabled) }
                    if let s = card.status {
                        Text(s).font(.caption).foregroundStyle((card.severity ?? .ok) >= .warning ? Palette.current(scheme).color(for: card.severity!) : .secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
                if let key = card.drawing {
                    IllustrationView(Catalog.illustration(key, inventory: inventory)).frame(width: 96, height: 64)
                }
            }
            if card.id == "chip" { CoreBlocks(p: inventory.chip.performanceCores ?? 0, e: inventory.chip.efficiencyCores ?? 0) }
            if card.id == "protection" { ProtectionLabels(p: inventory.protection) }
            VStack(alignment: .leading, spacing: 3) {
                ForEach(card.facts) { FactLine(fact: $0, reveal: reveal) }
            }
            ForEach(card.items) { item in
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        if let sym = item.symbol { Image(systemName: sym).foregroundStyle(.secondary).frame(width: 18) }
                        Text(item.title).font(.callout.weight(.medium)).textSelection(.enabled)
                        if let sub = item.subtitle, !sub.isEmpty { Text(sub).font(.caption).foregroundStyle(.secondary) }
                        Spacer()
                        if let sev = item.severity, sev >= .warning { StatusDot(sev) }
                    }
                    ForEach(item.facts) { FactLine(fact: $0, reveal: reveal).padding(.leading, 24) }
                }
                .padding(.top, 2)
            }
            slowFooter
            ForEach(card.notes, id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
        }
    }

    private var titleRow: some View {
        HStack(spacing: 8) {
            Image(systemName: card.symbol).font(.title3).foregroundStyle(.tint).frame(width: 24)
            if let q = card.searchQuery, !q.isEmpty {
                Button { AppRouter.shared.searchOnline(q) } label: { Text(card.title).font(.headline) }
                    .buttonStyle(.plain)
                    .help(L.s("sysinfo.searchWeb", "Search the web for {0}", q))
            } else {
                Text(card.title).font(.headline)
            }
            if let sev = card.severity { StatusDot(sev) }
        }
    }

    @ViewBuilder private var slowFooter: some View {
        switch slowState {
        case .pending:
            HStack(spacing: 6) { ProgressView().controlSize(.mini); Text(L.s("sysinfo.slow.pending", "Reading more details…")).font(.caption).foregroundStyle(.secondary) }
        case .timedOut, .failed:
            HStack(spacing: 6) {
                Image(systemName: "clock.badge.exclamationmark").foregroundStyle(.orange)
                Text(slowState == .timedOut ? L.s("sysinfo.slow.timeout", "Some details took too long to read.") : L.s("sysinfo.slow.failed", "Some details could not be read."))
                    .font(.caption).foregroundStyle(.secondary)
                Button(L.s("sysinfo.retry", "Retry")) {
                    for t in card.slowTypes where inventory.slow[t] == .timedOut || inventory.slow[t] == .failed { retry(t) }
                }.controlSize(.small)
            }
        case .ok:
            EmptyView()
        }
    }
}

/// Performance and efficiency cores drawn as two block groups.
struct CoreBlocks: View {
    let p: Int
    let e: Int
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        HStack(spacing: 14) {
            group(p, color: Palette.current(scheme).chartBlue, label: L.s("sysinfo.chip.pShort", "Performance"))
            if e > 0 { group(e, color: Palette.current(scheme).ok, label: L.s("sysinfo.chip.eShort", "Efficiency")) }
        }
    }
    private func group(_ n: Int, color: Color, label: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 3) { ForEach(0..<max(n, 0), id: \.self) { _ in RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 11, height: 14) } }
            Text("\(n) · \(label)").font(.caption2).foregroundStyle(.secondary)
        }
    }
}

/// The five protections as on/off labels.
struct ProtectionLabels: View {
    let p: ProtectionInfo
    var body: some View {
        let items: [(String, Bool?)] = [("SIP", p.sip), ("Secure Boot", p.secureBootFull), ("FileVault", p.fileVault),
                                        (L.s("sysinfo.prot.firewall", "Firewall"), p.firewall), ("Gatekeeper", p.gatekeeper)]
        HStack(spacing: 6) {
            ForEach(items.filter { $0.1 != nil }, id: \.0) { name, on in
                StatusPill(name, severity: on == true ? .ok : .warning)
            }
        }
    }
}

/// Every drawing of the catalog (developer gallery; also checks that each key renders).
struct DrawingGallery: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading) {
            HStack {
                Text(L.s("sysinfo.gallery", "Drawing gallery")).font(.headline)
                Spacer()
                Button(L.s("core.ok", "OK")) { dismiss() }.keyboardShortcut(.defaultAction)
            }
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: 16)], spacing: 16) {
                    ForEach(Catalog.allKeys, id: \.self) { key in
                        VStack {
                            IllustrationView(Catalog.illustration(key, inventory: InventoryStore.shared.inventory)).frame(height: 100)
                            Text(key).font(.caption.monospaced()).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .padding(20)
        .frame(width: 640, height: 520)
    }
}
