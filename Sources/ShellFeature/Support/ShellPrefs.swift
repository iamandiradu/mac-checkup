import Foundation
import CheckupCore

/// Module-private settings of shell-settings, stored in `AppSettings.module` under "shell-settings.<name>".
/// Other modules may read the per-kind alert switches through
/// `SettingsStore.shared.value("shell-settings.alert.<AlertKind raw value>", default: true)`.
enum ShellPrefs {
    static func key(_ name: String) -> String { "\(ShellModule.id).\(name)" }

    enum MenuBarSize: String, Codable, CaseIterable { case small, medium, large }
    enum WidgetStyle: String, Codable, CaseIterable { case gauges, graphs, compact }

    struct Spec<T: Codable & Equatable> {
        let name: String
        let defaultValue: T
        var key: String { ShellPrefs.key(name) }
        var value: T { SettingsStore.shared.value(key, default: defaultValue) }
        func set(_ v: T) {
            // Storing the default removes the entry, so "changed from default" stays exact.
            SettingsStore.shared.setValue(key, v == defaultValue ? nil : v)
        }
        var isDefault: Bool { value == defaultValue }
        func reset() { SettingsStore.shared.setValue(key, Optional<T>.none) }
    }

    // Menu bar (notification-area icons analog)
    static let menuBarEnabled = Spec(name: "menubar.enabled", defaultValue: false)
    static let menuBarMetrics = Spec(name: "menubar.metrics", defaultValue: [MenuBarMetric.cpuTemp, .cpuLoad, .power])
    static let menuBarSeparate = Spec(name: "menubar.separate", defaultValue: false)
    static let menuBarSize = Spec(name: "menubar.size", defaultValue: MenuBarSize.medium)
    static let menuBarColored = Spec(name: "menubar.colored", defaultValue: true)

    // Floating widget (desktop widget analog)
    static let widgetEnabled = Spec(name: "widget.enabled", defaultValue: false)
    static let widgetStyle = Spec(name: "widget.style", defaultValue: WidgetStyle.graphs)
    static let widgetMetrics = Spec(name: "widget.metrics", defaultValue: [MenuBarMetric.cpuTemp, .cpuLoad, .memory, .power])
    static let widgetOnlyOnAlert = Spec(name: "widget.onlyOnAlert", defaultValue: false)
    static let widgetOpacity = Spec(name: "widget.opacity", defaultValue: 0.92)
    static let widgetClickThrough = Spec(name: "widget.clickThrough", defaultValue: false)
    static let widgetOrigin = Spec<[Double]?>(name: "widget.origin", defaultValue: nil)

    // Sensors
    static let logDuringTests = Spec(name: "sensors.logDuringTests", defaultValue: true)

    // Updates
    static let autoUpdateCheck = Spec(name: "update.auto", defaultValue: false)
    static let lastUpdateCheck = Spec<Date?>(name: "update.lastCheck", defaultValue: nil)

    // Background monitoring cost measured during the last hidden period (percent of one core).
    static let backgroundCost = Spec<Double?>(name: "background.cost", defaultValue: nil)

    /// Per-kind alert switch (on by default).
    static func alertSpec(_ kind: AlertKind) -> Spec<Bool> { Spec(name: "alert.\(kind.rawValue)", defaultValue: true) }

    /// Alert kinds the user can switch individually in Settings > Alerts.
    static let switchableAlertKinds: [AlertKind] = [
        .cpuTemperature, .gpuTemperature, .thermalThrottling, .driveHealth, .lowDiskSpace,
        .internetLost, .batteryService, .testFinished,
    ]
}
