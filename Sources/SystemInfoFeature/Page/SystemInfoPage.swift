import SwiftUI
import AppKit
import CheckupCore

/// Entry view of the "system-info" page (OV-08): the whole Mac on one screen.
public struct SystemInfoPage: View {
    @ObservedObject private var store = InventoryStore.shared
    @ObservedObject private var router = AppRouter.shared
    @State private var query = ""
    @State private var showBranding = false
    @State private var showGallery = false
    @State private var busy: String?
    @State private var exportError: String?

    public init() {}

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                PageHeader(L.s("core.page.system-info", "System Information"), subtitle: subtitle) { toolbar }
                content
            }
            .padding(20)
        }
        .task { await store.load() }
        .onChange(of: router.refreshToken) { _, _ in Task { await store.load(force: true) } }
        .onAppear { _ = router.consumeTarget(for: .systemInfo) }
        .onChange(of: router.targetToken) { _, _ in _ = router.consumeTarget(for: .systemInfo) }
        .sheet(isPresented: $showBranding) { BrandingEditor() }
        .sheet(isPresented: $showGallery) { DrawingGallery() }
        .alert(L.s("sysinfo.export.failed", "The report could not be saved."), isPresented: Binding(get: { exportError != nil }, set: { if !$0 { exportError = nil } })) {
            Button(L.s("core.ok", "OK")) { exportError = nil }
        } message: { Text(exportError ?? "") }
    }

    private var subtitle: String? {
        if store.readingSlow { return L.s("sysinfo.readingDetails", "Reading details…") }
        if let busy { return busy }
        return nil
    }

    @ViewBuilder private var content: some View {
        switch store.state {
        case .loaded(let inv):
            loaded(inv)
        default:
            store.state.view(loadingText: L.s("sysinfo.loading", "Reading this Mac…")) { _ in EmptyView() }
                .frame(maxWidth: .infinity, minHeight: 200)
            if case .failed = store.state {
                Button(L.s("sysinfo.retry", "Retry")) { Task { await store.load(force: true) } }
            }
        }
    }

    @ViewBuilder private func loaded(_ inv: HardwareInventory) -> some View {
        let now = Date()
        MachineHeader(inv: inv, reveal: store.revealSerials, now: now)
        let cards = InfoCards.filter(InfoCards.all(inv, now: now), query: query)
        HStack {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField(L.s("sysinfo.filter", "Filter components and values"), text: $query).textFieldStyle(.plain)
            if !query.isEmpty { Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain).foregroundStyle(.secondary) }
            Spacer()
            Toggle(L.s("sysinfo.showSerials", "Show serial numbers"), isOn: $store.revealSerials).toggleStyle(.switch).controlSize(.small)
        }
        .padding(8)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
        if cards.isEmpty {
            StateView(.empty(L.s("sysinfo.filterEmpty", "Nothing matches \"{0}\".", query))).frame(maxWidth: .infinity, minHeight: 120)
        } else {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 340), spacing: 14, alignment: .top)], alignment: .leading, spacing: 14) {
                ForEach(cards) { card in
                    ComponentCardView(card: card, inventory: inv, reveal: store.revealSerials,
                                      slowState: slowState(card, inv)) { type in Task { await store.retry(type) } }
                }
            }
        }
    }

    private func slowState(_ card: InfoCard, _ inv: HardwareInventory) -> SlowStatus {
        let states = card.slowTypes.compactMap { inv.slow[$0] }
        if states.contains(.pending) { return .pending }
        if states.contains(.timedOut) { return .timedOut }
        if states.contains(.failed) { return .failed }
        return .ok
    }

    // MARK: toolbar

    @ViewBuilder private var toolbar: some View {
        HStack(spacing: 8) {
            Button { Task { await store.load(force: true) } } label: { Label(L.s("core.app.refresh", "Refresh"), systemImage: "arrow.clockwise") }
                .disabled(store.readingSlow)
            Button { copyAll() } label: { Label(L.s("sysinfo.copyAll", "Copy all"), systemImage: "doc.on.doc") }
                .disabled(store.inventory == nil)
            Button { exportHardwarePDF() } label: { Label(L.s("sysinfo.hardwarePDF", "Hardware PDF"), systemImage: "doc.richtext") }
                .disabled(store.inventory == nil)
            Menu {
                Button(L.s("sysinfo.fullHTML", "Full report as HTML…")) { exportFull(.html) }
                Button(L.s("sysinfo.fullPDF", "Full report as PDF…")) { exportFull(.pdf) }
                Divider()
                Button(L.s("sysinfo.brand.menu", "Service details on reports…")) { showBranding = true }
            } label: { Label(L.s("sysinfo.fullReport", "Full report"), systemImage: "doc.text.magnifyingglass") }
            .fixedSize()
            Button { router.openWindow(id: "diagnostic-package") } label: { Label(L.s("sysinfo.diagPackage", "Diagnostic package"), systemImage: "shippingbox") }
            Menu {
                Button(L.s("sysinfo.gallery", "Drawing gallery")) { showGallery = true }
            } label: { Image(systemName: "ellipsis.circle") }
            .menuStyle(.borderlessButton).fixedSize()
        }
        .labelStyle(.titleAndIcon)
        .controlSize(.small)
    }

    private func copyAll() {
        guard let inv = store.inventory else { return }
        var text = HardwareReport.plainText(inv, branding: .current)
        if !store.revealSerials {
            for s in inv.serials { text = text.replacingOccurrences(of: s, with: InventoryStore.mask(s)) }
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func exportHardwarePDF() {
        guard let inv = store.inventory, let url = ReportExporter.askDestination(name: HardwareReport.fileName, kind: .pdf) else { return }
        busy = L.s("sysinfo.exporting", "Saving report…")
        Task {
            let full = await store.inventoryForReport()
            let branding = Branding.current
            do {
                // Drawing the pages is CPU work: keep it off the main thread.
                try await Task.detached(priority: .userInitiated) {
                    try HardwareReport.exportPDF(full.slow.isEmpty ? inv : full, to: url, branding: branding)
                }.value
                ActivityLog.shared.add(tool: L.s("sysinfo.report.hardwareTitle", "Hardware report"), note: url.lastPathComponent)
                await MainActor.run { busy = nil; NSWorkspace.shared.open(url) }
            } catch {
                await MainActor.run { busy = nil; exportError = error.localizedDescription }
            }
        }
    }

    private func exportFull(_ format: ReportFormat) {
        guard let url = ReportExporter.askDestination(name: FullReportComposer.fileName, kind: format == .html ? .html : .pdf) else { return }
        busy = L.s("sysinfo.exporting", "Saving report…")
        Task {
            do {
                try await FullReportComposer.export(format, to: url)
                await MainActor.run { busy = nil; NSWorkspace.shared.open(url) }
            } catch {
                await MainActor.run { busy = nil; exportError = error.localizedDescription }
            }
        }
    }
}
