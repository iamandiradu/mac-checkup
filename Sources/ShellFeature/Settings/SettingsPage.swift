import SwiftUI
import CheckupCore

extension SettingsStore {
    /// Two-way binding to a shared setting; writes auto-save.
    func binding<T>(_ kp: WritableKeyPath<AppSettings, T>) -> Binding<T> {
        Binding(get: { self.settings[keyPath: kp] }, set: { v in self.update { $0[keyPath: kp] = v } })
    }
    func reset<T>(_ kp: WritableKeyPath<AppSettings, T>) {
        let d = AppSettings()[keyPath: kp]
        update { $0[keyPath: kp] = d }
    }
}

extension ShellPrefs.Spec {
    var binding: Binding<T> { Binding(get: { self.value }, set: { self.set($0) }) }
}

/// Entry view of the "settings" page: one scrolling page of cards, search, auto-save and default markers.
public struct SettingsPage: View {
    @ObservedObject private var store = SettingsStore.shared
    @ObservedObject private var router = AppRouter.shared
    @State private var query = ""
    @State private var pendingScroll: String?

    public init() {}

    private var effectiveQuery: String {
        let q = query.trimmingCharacters(in: .whitespaces)
        return q.isEmpty ? router.searchText.trimmingCharacters(in: .whitespaces) : q
    }

    private var filter: Set<String>? {
        let q = effectiveQuery
        guard !q.isEmpty else { return nil }
        return Set(SettingsIndex.search(q, in: SettingsIndex.entries, translate: SettingsIndex.translateCurrent).map(\.id))
    }

    public var body: some View {
        let filter = self.filter
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    PageHeader(L.s("core.page.settings", "Settings"), subtitle: L.s("shell.settings.autosave", "Changes are saved automatically")) {
                        HStack(spacing: 6) {
                            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                            TextField(L.s("shell.settings.search", "Find a setting"), text: $query)
                                .textFieldStyle(.roundedBorder).frame(width: 220)
                        }
                    }
                    sectionChips(proxy)
                    if let filter, filter.isEmpty {
                        StateView(.empty(L.s("shell.settings.noMatch", "No setting matches \"{0}\".", effectiveQuery)))
                            .frame(maxWidth: .infinity, minHeight: 200)
                    } else {
                        columns
                    }
                }
                .padding(20)
                .environment(\.settingsFilter, filter)
            }
            .onAppear { consumeTarget(proxy) }
            .onChange(of: router.targetToken) { _, _ in consumeTarget(proxy) }
            .onChange(of: pendingScroll) { _, id in
                guard let id else { return }
                withAnimation(store.settings.animations ? .easeInOut(duration: 0.3) : nil) { proxy.scrollTo(id, anchor: .top) }
                pendingScroll = nil
            }
        }
    }

    private func consumeTarget(_ proxy: ScrollViewProxy) {
        guard let target = router.consumeTarget(for: .settings), SettingsSection(rawValue: target) != nil else { return }
        query = ""
        DispatchQueue.main.async { pendingScroll = target }
    }

    private func sectionChips(_ proxy: ScrollViewProxy) -> some View {
        HStack(spacing: 6) {
            ForEach(SettingsSection.allCases) { s in
                Button { withAnimation(store.settings.animations ? .easeInOut(duration: 0.3) : nil) { proxy.scrollTo(s.id, anchor: .top) } } label: {
                    Label(s.title, systemImage: s.symbol).font(.caption)
                }
                .buttonStyle(.bordered).controlSize(.small)
            }
        }
    }

    private var columns: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 14) {
                VStack(spacing: 14) { GeneralSection(); AlertsSection(); AdvancedSection(); DataReportsSection() }
                    .frame(minWidth: 470)
                VStack(spacing: 14) { AppearanceSection(); WidgetTraySection(); SensorsSection() }
                    .frame(minWidth: 470)
            }
            VStack(spacing: 14) {
                GeneralSection(); AppearanceSection(); AlertsSection(); WidgetTraySection()
                AdvancedSection(); SensorsSection(); DataReportsSection()
            }
        }
    }
}
