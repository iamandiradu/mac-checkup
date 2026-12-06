import Foundation
import CheckupCore

enum SettingsSection: String, CaseIterable, Identifiable {
    case general, appearance, alerts, widget, advanced, sensors, data
    var id: String { rawValue }

    var titleKey: String { "shell.settings.section.\(rawValue)" }
    var fallback: String {
        switch self {
        case .general: "General"
        case .appearance: "Appearance"
        case .alerts: "Alerts"
        case .widget: "Widget & menu bar"
        case .advanced: "Advanced"
        case .sensors: "Sensors"
        case .data: "Data & reports"
        }
    }
    var title: String { LanguageStore.shared.text(titleKey, fallback: fallback) }
    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .appearance: "paintpalette"
        case .alerts: "bell"
        case .widget: "menubar.rectangle"
        case .advanced: "slider.horizontal.3"
        case .sensors: "sensor"
        case .data: "folder"
        }
    }
}

struct SettingEntry: Identifiable, Equatable {
    var id: String
    var section: SettingsSection
    var titleKey: String
    var keywords: [String]
    /// English title (also the fallback text of `titleKey`).
    var fallback: String
}

/// Searchable index of every settings row (title + keywords per row). Pure.
enum SettingsIndex {
    private static func e(_ id: String, _ section: SettingsSection, _ fallback: String, _ keywords: [String] = []) -> SettingEntry {
        SettingEntry(id: id, section: section, titleKey: "shell.settings.row.\(id)", keywords: keywords, fallback: fallback)
    }

    static let entries: [SettingEntry] = [
        // General
        e("startAtLogin", .general, "Open at login", ["startup", "login items", "boot", "launch"]),
        e("closeAction", .general, "When the window is closed", ["close", "quit", "menu bar", "tray", "dock", "background"]),
        e("language", .general, "Language", ["translation", "english", "română", "deutsch", "français", "pack"]),
        e("languagePacks", .general, "Language packs", ["import", "translation", "template", "json"]),
        e("temperatureUnit", .general, "Temperature unit", ["celsius", "fahrenheit", "°C", "°F"]),
        e("backgroundMonitoring", .general, "Background monitoring", ["hidden", "minimized", "battery", "cpu"]),
        e("snapshotAfterStress", .general, "Save a snapshot after a stress test", ["stress", "before", "after", "compare"]),
        // Appearance
        e("theme", .appearance, "Theme", ["dark", "light", "system", "mode"]),
        e("accent", .appearance, "Accent colour", ["color", "colour", "tint", "highlight"]),
        e("translucency", .appearance, "Window translucency", ["transparency", "vibrancy", "mica", "blur"]),
        e("density", .appearance, "Display density", ["compact", "standard", "size", "scale"]),
        e("animations", .appearance, "Animations", ["motion", "effects"]),
        e("sounds", .appearance, "Sounds", ["audio", "beep"]),
        e("charts", .appearance, "Charts", ["graph", "fill", "gridlines", "colour"]),
        e("backgroundReacts", .appearance, "Background reacts to problems", ["tint", "red", "warning"]),
        // Alerts
        e("notifications", .alerts, "Notifications", ["alerts", "warnings", "messages"]),
        e("hideRepeated", .alerts, "Hide repeated notifications", ["cooldown", "once an hour", "spam"]),
        e("alertKinds", .alerts, "Which alerts", ["temperature", "disk", "battery", "internet", "throttling"]),
        e("cpuLimit", .alerts, "CPU temperature alert", ["hot", "limit", "threshold", "heat"]),
        e("gpuLimit", .alerts, "GPU temperature alert", ["hot", "limit", "threshold", "graphics"]),
        e("notificationPermission", .alerts, "Notification permission", ["system settings", "allow", "banner"]),
        // Widget & menu bar
        e("menuBar", .widget, "Readings in the menu bar", ["status bar", "tray", "icons", "menubar"]),
        e("floatingWidget", .widget, "Floating widget", ["desktop widget", "always on top", "overlay"]),
        // Advanced
        e("sensorAccess", .advanced, "Sensor access", ["driver", "smc", "ioreport", "hid", "safe mode"]),
        e("readRate", .advanced, "How often the sensors are read", ["update speed", "interval", "refresh", "saver", "fast"]),
        e("reduceOnBattery", .advanced, "Reduce on battery power", ["battery", "low power", "energy"]),
        e("searchProvider", .advanced, "Search provider", ["google", "duckduckgo", "search online"]),
        e("privileges", .advanced, "Administrator rights and Full Disk Access", ["admin", "password", "privacy", "permission"]),
        e("updates", .advanced, "Updates", ["update check", "version", "github"]),
        // Sensors
        e("sensorLogging", .sensors, "Sensor logging", ["csv", "log", "record", "history"]),
        e("sensorSharing", .sensors, "Sensor data sharing", ["json", "swiftbar", "xbar", "other apps", "export"]),
        // Data & reports
        e("reportFolder", .data, "Reports folder", ["network", "share", "smb", "pdf", "html"]),
        e("workshop", .data, "Service details on reports", ["workshop", "branding", "company", "phone", "address"]),
        e("backup", .data, "Settings backup", ["export", "import", "reset", "defaults"]),
        e("log", .data, "App log", ["log", "debug", "bug report"]),
        e("dataFolder", .data, "Data folder", ["portable", "application support", "storage", "clean"]),
        e("appInfo", .data, "About this app", ["version", "build", "about", "licenses", "features"]),
    ]

    static func entry(_ id: String) -> SettingEntry? { entries.first { $0.id == id } }

    /// Case- and diacritic-insensitive folding ("Limbă" → "limba").
    static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }

    /// Rows matching every word of `query` in their translated title, section title or keywords.
    /// `translate` turns a key into the current language's text.
    static func search(_ query: String, in entries: [SettingEntry], translate: (String) -> String) -> [SettingEntry] {
        let words = fold(query).split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard !words.isEmpty else { return entries }
        return entries.filter { e in
            let hay = fold(([translate(e.titleKey), e.fallback, translate(e.section.titleKey)] + e.keywords).joined(separator: " "))
            return words.allSatisfy { hay.contains($0) }
        }
    }

    /// Default translation using the loaded language packs.
    static func translateCurrent(_ key: String) -> String {
        let fallback = entries.first { $0.titleKey == key }?.fallback
            ?? SettingsSection.allCases.first { $0.titleKey == key }?.fallback ?? key
        return LanguageStore.shared.text(key, fallback: fallback)
    }

    /// True when a shared setting still has its default value.
    static func isDefault<T: Equatable>(_ keyPath: KeyPath<AppSettings, T>, in settings: AppSettings) -> Bool {
        settings[keyPath: keyPath] == AppSettings()[keyPath: keyPath]
    }
}
