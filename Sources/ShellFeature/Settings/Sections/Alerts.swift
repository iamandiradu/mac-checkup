import SwiftUI
import UserNotifications
import CheckupCore

/// System notification permission as macOS reports it.
final class NotificationPermission: ObservableObject {
    static let shared = NotificationPermission()
    enum State: Equatable { case notBundled, notAsked, allowed, denied }
    @Published private(set) var state: State = .notAsked

    func refresh() {
        guard AppVersion.isBundled else { state = .notBundled; return }
        UNUserNotificationCenter.current().getNotificationSettings { s in
            let st: State
            switch s.authorizationStatus {
            case .authorized, .provisional, .ephemeral: st = .allowed
            case .denied: st = .denied
            case .notDetermined: st = .notAsked
            @unknown default: st = .notAsked
            }
            DispatchQueue.main.async { self.state = st }
        }
    }
}

enum AlertLimitChoice {
    static let options: [Int?] = [nil, 90, 95, 100, 105]
}

struct AlertsSection: View {
    @ObservedObject private var store = SettingsStore.shared
    @ObservedObject private var permission = NotificationPermission.shared

    var body: some View {
        let s = store.settings
        SettingsSectionCard(.alerts, subtitle: L.s("shell.alerts.subtitle", "Mac Checkup tells you when something needs attention, even while the window is hidden.")) {
            SettingRow("notifications", symbol: "bell.badge",
                       subtitle: L.s("shell.alerts.notifHint", "Temperature, drive health, slowing down to cool, low disk space, internet connection lost, battery service."),
                       changed: !SettingsIndex.isDefault(\.notificationsEnabled, in: s), onReset: { store.reset(\.notificationsEnabled) }) {
                Toggle("", isOn: Binding(get: { s.notificationsEnabled }, set: { on in
                    store.update { $0.notificationsEnabled = on }
                    if on { NotificationHub.shared.requestSystemAuthorization(); permission.refresh() }
                })).toggleStyle(.switch).labelsHidden()
            } below: {
                Button(L.s("shell.alerts.test", "Send a test notification")) {
                    NotificationHub.shared.post(AppNotification(kind: .general, severity: .info,
                        title: L.s("shell.alerts.testTitle", "Mac Checkup notifications work"),
                        body: L.s("shell.alerts.testBody", "This is how an alert will look.")), force: true)
                }
                .buttonStyle(.accentLink).font(.caption).padding(.leading, 38)
            }

            SettingRow("hideRepeated", symbol: "bell.slash",
                       subtitle: L.s("shell.alerts.hideRepeatedHint", "The same warning at most once an hour."),
                       changed: !SettingsIndex.isDefault(\.hideRepeatedNotifications, in: s), onReset: { store.reset(\.hideRepeatedNotifications) }) {
                Toggle("", isOn: store.binding(\.hideRepeatedNotifications)).toggleStyle(.switch).labelsHidden()
            }

            SettingRow("alertKinds", symbol: "checklist",
                       changed: ShellPrefs.switchableAlertKinds.contains { !ShellPrefs.alertSpec($0).isDefault },
                       onReset: { ShellPrefs.switchableAlertKinds.forEach { ShellPrefs.alertSpec($0).reset() } }) {
                EmptyView()
            } below: {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), alignment: .leading)], alignment: .leading, spacing: 4) {
                    ForEach(applicableKinds, id: \.self) { k in
                        Toggle(AlertKindText.title(k), isOn: ShellPrefs.alertSpec(k).binding).font(.caption)
                    }
                }
                .disabled(!s.notificationsEnabled)
                .padding(.leading, 38)
            }

            limitRow("cpuLimit", symbol: "cpu", value: s.cpuTempLimit, keyPath: \.cpuTempLimit)
            limitRow("gpuLimit", symbol: "square.3.layers.3d", value: s.gpuTempLimit, keyPath: \.gpuTempLimit)

            SettingRow("notificationPermission", symbol: "checkmark.shield", subtitle: permissionText) {
                if permission.state == .denied || permission.state == .allowed {
                    Button(L.s("shell.alerts.openNotifSettings", "Notification settings…")) { SettingsPane.open(SettingsPane.notifications) }
                } else if permission.state == .notAsked {
                    Button(L.s("shell.alerts.allow", "Allow notifications…")) {
                        NotificationHub.shared.requestSystemAuthorization()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { permission.refresh() }
                    }
                }
            }
        }
        .onAppear { permission.refresh() }
    }

    private var applicableKinds: [AlertKind] {
        ShellPrefs.switchableAlertKinds.filter { $0 != .batteryService || MachineInfo.current.hasBattery }
    }

    private var permissionText: String {
        switch permission.state {
        case .notBundled: L.s("shell.alerts.permNotBundled", "macOS notifications need the installed app. Alerts still appear in the bell list in the toolbar.")
        case .notAsked: L.s("shell.alerts.permNotAsked", "macOS has not been asked yet. Alerts appear in the bell list in the toolbar.")
        case .allowed: L.s("shell.alerts.permAllowed", "macOS shows Mac Checkup alerts.")
        case .denied: L.s("shell.alerts.permDenied", "macOS notifications are turned off for Mac Checkup. Alerts still appear in the bell list; turn them on in System Settings > Notifications.")
        }
    }

    private func limitRow(_ id: String, symbol: String, value: Int?, keyPath: WritableKeyPath<AppSettings, Int?>) -> some View {
        let resolved = ThermalLimits.resolve(manual: value)
        let subtitle = value == nil
            ? L.s("shell.alerts.limitAuto", "Auto · {0}. Apple silicon chips normally reach 95-105 °C under heavy load; macOS slows them down by itself before damage.", Format.temperature(resolved.critical))
            : L.s("shell.alerts.limitManual", "Alert above {0} (warning from {1}).", Format.temperature(resolved.critical), Format.temperature(resolved.warning))
        return SettingRow(id, symbol: symbol, subtitle: subtitle,
                          changed: value != nil, onReset: { store.update { $0[keyPath: keyPath] = nil } }) {
            ChoiceChips(options: AlertLimitChoice.options, selection: value,
                        label: { $0.map { Format.temperature(Double($0)) } ?? L.s("shell.alerts.auto", "Auto") },
                        onSelect: { v in store.update { $0[keyPath: keyPath] = v } })
        }
    }
}

enum AlertKindText {
    static func title(_ k: AlertKind) -> String {
        switch k {
        case .cpuTemperature: L.s("shell.kind.cpuTemperature", "CPU temperature")
        case .gpuTemperature: L.s("shell.kind.gpuTemperature", "GPU temperature")
        case .thermalThrottling: L.s("shell.kind.thermalThrottling", "Slowing down to cool")
        case .driveHealth: L.s("shell.kind.driveHealth", "Drive health")
        case .lowDiskSpace: L.s("shell.kind.lowDiskSpace", "Low disk space")
        case .internetLost: L.s("shell.kind.internetLost", "Internet connection lost")
        case .batteryService: L.s("shell.kind.batteryService", "Battery needs service")
        case .pingLost: L.s("shell.kind.pingLost", "Ping lost")
        case .networkAlert: L.s("shell.kind.networkAlert", "Network alerts")
        case .testFinished: L.s("shell.kind.testFinished", "Test finished")
        case .general: L.s("shell.kind.general", "General")
        }
    }
}
