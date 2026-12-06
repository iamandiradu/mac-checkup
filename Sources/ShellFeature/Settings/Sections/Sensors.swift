import SwiftUI
import AppKit
import CheckupCore

struct SensorsSection: View {
    @ObservedObject private var store = SettingsStore.shared
    @ObservedObject private var router = AppRouter.shared

    var body: some View {
        let s = store.settings
        SettingsSectionCard(.sensors) {
            SettingRow("sensorLogging", symbol: "doc.text.below.ecg",
                       subtitle: loggingHint(s),
                       changed: !SettingsIndex.isDefault(\.sensorLogging, in: s) || !ShellPrefs.logDuringTests.isDefault,
                       onReset: { store.reset(\.sensorLogging); ShellPrefs.logDuringTests.reset(); SensorLogger.shared.reevaluate() }) {
                Toggle("", isOn: store.binding(\.sensorLogging)).toggleStyle(.switch).labelsHidden()
            } below: {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle(L.s("shell.log.duringTests", "Also log while a stress test or benchmark runs"), isOn: Binding(
                        get: { ShellPrefs.logDuringTests.value },
                        set: { ShellPrefs.logDuringTests.set($0); DispatchQueue.main.async { SensorLogger.shared.reevaluate() } }))
                    HStack(spacing: 6) {
                        Text(SensorLogger.fileURL(for: Date()).path).font(.caption.monospaced()).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                        Button(L.s("shell.common.openFolder", "Open folder")) { NSWorkspace.shared.open(AppPaths.logs) }
                            .buttonStyle(.accentLink)
                    }
                }
                .font(.caption).padding(.leading, 38)
            }

            SettingRow("sensorSharing", symbol: "square.and.arrow.up.on.square",
                       subtitle: L.s("shell.share.hint", "Writes the latest readings every 5 seconds to a small JSON file that other tools (SwiftBar, xbar, Übersicht, scripts) can read. Local file only: nothing is sent over the network."),
                       changed: !SettingsIndex.isDefault(\.sensorSharing, in: s), onReset: { store.reset(\.sensorSharing) }) {
                Toggle("", isOn: store.binding(\.sensorSharing)).toggleStyle(.switch).labelsHidden()
            } below: {
                if s.sensorSharing {
                    HStack(spacing: 6) {
                        Text(SensorSharing.fileURL.path).font(.caption.monospaced()).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                        Button(L.s("shell.share.copyPath", "Copy path")) {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(SensorSharing.fileURL.path, forType: .string)
                        }
                        .buttonStyle(.accentLink)
                    }
                    .font(.caption).padding(.leading, 38)
                }
            }
        }
    }

    private func loggingHint(_ s: AppSettings) -> String {
        if SensorLogger.shared.isRunning {
            return s.sensorLogging
                ? L.s("shell.log.on", "Recording: one line per reading into a daily CSV file, kept for 30 days, also while the window is hidden.")
                : L.s("shell.log.onTests", "Recording while a test runs.")
        }
        return L.s("shell.log.off", "Saves every reading into a daily CSV file (kept for 30 days) that opens in Numbers or Excel.")
    }
}
