import SwiftUI
import CheckupCore

/// Energy mode control (the Turbo Boost analog), per power source, with Undo and tags.
struct EnergyModeCard: View {
    @ObservedObject var store: EnergyModeStore
    @ObservedObject var journal = ChangeJournal.shared

    var body: some View {
        SectionCard(L.s("thermal.energy.title", "Energy mode"),
                    subtitle: L.s("thermal.energy.subtitle", "Apple silicon has no Turbo Boost switch: the chip manages its own speed. Low Power makes it cooler and quieter; High Power (on some Macs) lets it run faster and louder.")) {
            if !store.loaded {
                StateView(.loading(nil)).frame(maxWidth: .infinity)
            } else if store.modes.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text(L.s("thermal.energy.unavailable", "This Mac does not report an energy mode.")).foregroundStyle(.secondary)
                    Button(L.s("thermal.energy.open", "Open Battery settings")) { SettingsPane.open(SettingsPane.battery) }
                }
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(store.sources, id: \.self) { source in
                        let current = store.modes[source] ?? .automatic
                        HStack {
                            Text(EnergyMode.sourceLabel(source)).frame(width: 150, alignment: .leading)
                            Picker("", selection: Binding(get: { current }, set: { store.change($0, source: source) })) {
                                ForEach(available, id: \.self) { m in Text(m.label).tag(m) }
                            }
                            .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 360)
                            .disabled(store.busy)
                            if store.hasRecord(source) {
                                Text(store.isTemporary(source) ? L.s("thermal.energy.tag.temp", "until quit") : L.s("thermal.energy.tag.perm", "permanent"))
                                    .font(.caption).foregroundStyle(.secondary)
                                Button(L.s("thermal.energy.undo", "Undo")) { store.undo(source) }.buttonStyle(.accentLink)
                            }
                        }
                    }
                    if store.lastFailed {
                        HStack {
                            Text(L.s("thermal.energy.failed", "The energy mode did not change. You can set it in System Settings.")).font(.callout).foregroundStyle(.secondary)
                            Button(L.s("thermal.energy.open", "Open Battery settings")) { SettingsPane.open(SettingsPane.battery) }.buttonStyle(.accentLink)
                        }
                    }
                    if store.busy { ProgressView().controlSize(.small) }
                }
            }
        }
        .task { await store.load() }
    }

    private var available: [EnergyModeValue] {
        store.supportsHighPower ? [.lowPower, .automatic, .highPower] : [.lowPower, .automatic]
    }
}
