import SwiftUI
import CheckupCore

struct GeneralSection: View {
    @ObservedObject private var store = SettingsStore.shared
    @ObservedObject private var language = LanguageStore.shared
    @State private var loginState = StartAtLogin.state
    @State private var loginError: String?

    var body: some View {
        let s = store.settings
        SettingsSectionCard(.general) {
            SettingRow("startAtLogin", symbol: "power", subtitle: StartAtLogin.note(for: loginState) ?? loginError) {
                Toggle("", isOn: Binding(get: { loginState == .enabled || loginState == .requiresApproval }, set: { on in
                    loginError = StartAtLogin.set(on)
                    loginState = StartAtLogin.state
                }))
                .toggleStyle(.switch).labelsHidden().disabled(!StartAtLogin.isSupported)
            } below: {
                if loginState == .requiresApproval || loginError != nil {
                    Button(L.s("shell.login.openSettings", "Open Login Items settings")) { SettingsPane.open(SettingsPane.loginItems) }
                        .buttonStyle(.accentLink).font(.caption)
                }
            }

            SettingRow("closeAction", symbol: "xmark.square",
                       subtitle: s.closeAction == .keepInMenuBar
                       ? L.s("shell.close.keepHint", "Mac Checkup keeps watching temperatures and alerts. Bring the window back from its menu-bar icon.")
                       : L.s("shell.close.quitHint", "Closing the window quits Mac Checkup."),
                       changed: !SettingsIndex.isDefault(\.closeAction, in: s), onReset: { store.reset(\.closeAction) }) {
                Picker("", selection: store.binding(\.closeAction)) {
                    Text(L.s("shell.close.keep", "Keep running in the menu bar")).tag(CloseAction.keepInMenuBar)
                    Text(L.s("shell.close.quit", "Quit")).tag(CloseAction.quit)
                }
                .labelsHidden().frame(width: 240)
            }

            SettingRow("language", symbol: "globe",
                       subtitle: s.languageManuallySet ? nil : L.s("shell.lang.followsSystem", "Follows the macOS language until you choose one."),
                       changed: s.languageManuallySet, onReset: {
                let code = LanguageStore.preferredSystemLanguage()
                store.update { $0.language = code; $0.languageManuallySet = false }
                language.setLanguage(code)
            }) {
                Picker("", selection: Binding(get: { language.current }, set: { code in
                    store.update { $0.language = code; $0.languageManuallySet = true }
                    language.setLanguage(code)
                })) {
                    ForEach(language.available, id: \.code) { l in Text(l.name).tag(l.code) }
                }
                .labelsHidden().frame(width: 180)
            }

            SettingRow("languagePacks", symbol: "character.book.closed",
                       subtitle: L.s("shell.lang.packsHint", "Add a language by importing a JSON pack. Missing texts are shown in English.")) {
                HStack(spacing: 6) {
                    Button(L.s("shell.lang.import", "Import…")) { LanguagePackImport.runImport() }
                    Button(L.s("shell.lang.template", "English template…")) { LanguagePackImport.runExportTemplate() }
                }
            } below: {
                LanguagePackList()
            }

            SettingRow("temperatureUnit", symbol: "thermometer.medium",
                       subtitle: L.s("shell.unit.hint", "Applies to every reading and report. Limits and history are kept in °C."),
                       changed: !SettingsIndex.isDefault(\.temperatureUnit, in: s), onReset: { store.reset(\.temperatureUnit) }) {
                Picker("", selection: store.binding(\.temperatureUnit)) {
                    Text("°C").tag(TemperatureUnit.celsius)
                    Text("°F").tag(TemperatureUnit.fahrenheit)
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 110)
            }

            SettingRow("backgroundMonitoring", symbol: "waveform.path.ecg",
                       subtitle: backgroundHint(s.backgroundMonitoring),
                       changed: !SettingsIndex.isDefault(\.backgroundMonitoring, in: s), onReset: {
                store.reset(\.backgroundMonitoring); SensorHub.shared.reschedule()
            }) {
                Picker("", selection: Binding(get: { s.backgroundMonitoring }, set: { v in
                    store.update { $0.backgroundMonitoring = v }; SensorHub.shared.reschedule()
                })) {
                    Text(L.s("shell.bg.full", "Full")).tag(BackgroundMonitoring.full)
                    Text(L.s("shell.bg.reduced", "Reduced")).tag(BackgroundMonitoring.reduced)
                    Text(L.s("shell.bg.off", "Off")).tag(BackgroundMonitoring.off)
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 220)
            }

            SettingRow("snapshotAfterStress", symbol: "camera.metering.matrix",
                       subtitle: L.s("shell.snapshot.hint", "Readings before and after each stress test are saved so you can compare them later on the Temp & Stress page."),
                       changed: !SettingsIndex.isDefault(\.snapshotAfterStress, in: s), onReset: { store.reset(\.snapshotAfterStress) }) {
                Toggle("", isOn: store.binding(\.snapshotAfterStress)).toggleStyle(.switch).labelsHidden()
            }
        }
        .onAppear { loginState = StartAtLogin.state }
    }

    private func backgroundHint(_ b: BackgroundMonitoring) -> String {
        var text: String
        switch b {
        case .full: text = L.s("shell.bg.fullHint", "Sensors are read at the selected rate while the window is hidden, so charts have no gaps.")
        case .reduced: text = L.s("shell.bg.reducedHint", "One reading every 5 seconds while the window is hidden. Less processor use, less detailed charts.")
        case .off: text = L.s("shell.bg.offHint", "Charts pause while the window is hidden. Alerts, the widget and the menu bar keep working.")
        }
        if let cost = ShellPrefs.backgroundCost.value {
            text += " " + L.s("shell.bg.cost", "Last background period: {0} CPU.", Format.percent(cost, decimals: 1))
        }
        return text
    }
}

/// Languages with a pack and how many texts each one is missing.
struct LanguagePackList: View {
    @ObservedObject private var language = LanguageStore.shared
    var body: some View {
        let imported = Set(LanguagePackImport.importedPacks().map { $0.deletingPathExtension().lastPathComponent.lowercased() })
        VStack(alignment: .leading, spacing: 3) {
            ForEach(language.available, id: \.code) { l in
                let missing = LanguagePackImport.missingKeyCount(code: l.code)
                HStack(spacing: 6) {
                    Text(l.name).font(.caption)
                    Text(l.code).font(.caption2.monospaced()).foregroundStyle(.secondary)
                    if imported.contains(l.code) {
                        Text(L.s("shell.lang.imported.tag", "imported")).font(.caption2).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(missing == 0 ? L.s("shell.lang.complete", "complete") : L.s("shell.lang.missing", "{0} texts in English", missing))
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
            if !imported.isEmpty {
                Button(L.s("shell.lang.openFolder", "Open language folder")) { DataFolder.open(AppPaths.languages) }
                    .buttonStyle(.accentLink).font(.caption)
            }
        }
        .padding(.leading, 38)
    }
}
