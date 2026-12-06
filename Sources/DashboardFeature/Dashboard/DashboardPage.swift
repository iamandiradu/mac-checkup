import SwiftUI
import CheckupCore

/// Entry view of the "dashboard" page: one live row per component, System card, extras (ping, activity, health).
public struct DashboardPage: View {
    @ObservedObject private var store = DashboardStore.shared
    @ObservedObject private var router = AppRouter.shared
    @ObservedObject private var settings = SettingsStore.shared
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.theme) private var theme
    @State private var exportMessage: String?

    public init() {}

    /// Below this width the DETAILS column hides (SMD Win: ~1100 px).
    static let detailsMinWidth: CGFloat = 1100
    static let minRowHeight: CGFloat = 210
    static let twoColumnWidth: CGFloat = 1600

    public var body: some View {
        GeometryReader { geo in
            let twoColumns = geo.size.width >= Self.twoColumnWidth
            let columnWidth = twoColumns ? geo.size.width / 2 : geo.size.width
            let showDetails = columnWidth >= Self.detailsMinWidth || (twoColumns && columnWidth >= 760)
            ScrollView {
                VStack(alignment: .leading, spacing: 12 * theme.scale) {
                    header
                    if store.rows.isEmpty {
                        StateView(.loading(L.s("core.app.readingSensors", "Reading sensors…"))).frame(height: 240)
                    } else {
                        rowsGrid(twoColumns: twoColumns, showDetails: showDetails, available: geo.size.height)
                    }
                    SystemCard(facts: store.systemFacts, loading: store.systemFactsLoading, snapshot: store.snapshot,
                               gpu: store.gpuFacts, bootVolume: store.volumes.first { $0.isBoot })
                    extras(narrow: geo.size.width < 900)
                }
                .padding(18 * theme.scale)
            }
        }
        .background(tint)
        .onAppear {
            store.pageAppeared()
            _ = router.consumeTarget(for: .dashboard)
        }
        .onDisappear { store.pageDisappeared() }
        .onChange(of: router.refreshToken) { _, _ in store.refreshAll() }
        .onChange(of: router.targetToken) { _, _ in _ = router.consumeTarget(for: .dashboard) }
    }

    // MARK: Header

    private var header: some View {
        PageHeader(L.s("core.page.dashboard", "Dashboard"), subtitle: HealthReport.machineLine()) {
            HStack(spacing: 12) {
                live
                Picker(L.s("dash.window.picker", "Time window"), selection: $store.window) {
                    ForEach(DashboardWindow.allCases, id: \.self) { Text($0.short).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                .help(L.s("dash.window.help", "Time shown by the charts (Dashboard only)"))
                Button {
                    switch DashboardExport.exportNow(store: store) {
                    case .success: exportMessage = nil
                    case .failure(let e): exportMessage = e.localizedDescription
                    }
                } label: { Label(L.s("dash.export", "Export"), systemImage: "square.and.arrow.up") }
                .help(L.s("dash.export.help", "Export current state as JSON (Reports folder)"))
                .popover(isPresented: Binding(get: { exportMessage != nil }, set: { if !$0 { exportMessage = nil } })) {
                    Text(exportMessage ?? "").padding()
                }
            }
        }
    }

    private var live: some View {
        let fresh = store.snapshot.map { !$0.isStale(maxAge: 5) } ?? false
        return HStack(spacing: 5) {
            Circle().fill(fresh ? Palette.current(scheme).critical : Color.secondary).frame(width: 7, height: 7)
            Text(fresh ? L.s("dash.live", "LIVE") : L.s("dash.paused", "PAUSED")).font(.caption2.weight(.bold)).foregroundStyle(.secondary)
        }
        .help(fresh ? L.s("dash.liveHelp", "Values update every second") : L.s("dash.pausedHelp", "Sensor readings are paused (see Settings > Advanced)"))
    }

    // MARK: Rows

    private func rowsGrid(twoColumns: Bool, showDetails: Bool, available: CGFloat) -> some View {
        let rows = store.rows
        let perColumn = CGFloat(twoColumns ? (rows.count + 1) / 2 : rows.count)
        // Fit the window height when possible; never below the minimum row height (then the page scrolls).
        let reserved: CGFloat = 70 + 330
        let fit = (available - reserved) / max(1, perColumn) - 12
        let height = max(Self.minRowHeight * theme.scale, min(300, fit))
        let columns = Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top), count: twoColumns ? 2 : 1)
        return LazyVGrid(columns: columns, alignment: .leading, spacing: 12 * theme.scale) {
            ForEach(rows, id: \.kind) { row in
                ComponentRow(model: row, chart: store.charts[row.kind], outline: store.outlines[row.kind],
                             showDetails: showDetails, height: height, sensorsUnavailable: store.sensorsUnavailable, store: store)
            }
        }
    }

    // MARK: Extras

    @ViewBuilder
    private func extras(narrow: Bool) -> some View {
        if narrow {
            VStack(spacing: 12) { extrasContent }
        } else {
            HStack(alignment: .top, spacing: 12) { extrasContent }
        }
    }

    @ViewBuilder
    private var extrasContent: some View {
        PingTile(probe: store.ping).frame(maxWidth: .infinity)
        ActivityCard(store: store).frame(maxWidth: .infinity)
        HealthCard(inputs: store.healthInputs).frame(maxWidth: .infinity)
    }

    // MARK: Background tint

    /// Dark theme only: the background slowly tints red while CPU/GPU are at the critical limit or the last
    /// Health Check found a problem (Settings "Background reacts to problems"). Honours Reduce Motion.
    @ViewBuilder
    private var tint: some View {
        let on = scheme == .dark && settings.settings.backgroundReactsToProblems && store.tintActive
        LinearGradient(colors: [Palette.dark.critical.opacity(on ? 0.16 : 0), .clear], startPoint: .top, endPoint: .bottom)
            .ignoresSafeArea()
            .animation(reduceMotion || !settings.settings.animations ? nil : .easeInOut(duration: on ? 4 : 6), value: on)
            .allowsHitTesting(false)
    }
}
