import Foundation

public enum TemperatureUnit: String, Codable, CaseIterable, Sendable { case celsius, fahrenheit }
public enum ThemeChoice: String, Codable, CaseIterable, Sendable { case system, light, dark }
public enum DensityChoice: String, Codable, CaseIterable, Sendable { case auto, compact, standard }
public enum UpdateSpeed: String, Codable, CaseIterable, Sendable {
    case saver, normal, fast
    /// Seconds between sensor reads.
    public var sensorInterval: TimeInterval { switch self { case .saver: 3; case .normal: 1; case .fast: 0.5 } }
    public var networkInterval: TimeInterval { switch self { case .saver: 5; case .normal: 2; case .fast: 1 } }
    public var powerInterval: TimeInterval { switch self { case .saver: 30; case .normal: 10; case .fast: 5 } }
}
public enum BackgroundMonitoring: String, Codable, CaseIterable, Sendable { case full, reduced, off }
public enum CloseAction: String, Codable, CaseIterable, Sendable { case keepInMenuBar, quit }
public enum SearchProvider: String, Codable, CaseIterable, Sendable {
    case google, duckDuckGo
    public func url(for query: String) -> URL? {
        let q = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? query
        switch self {
        case .google: return URL(string: "https://www.google.com/search?q=\(q)")
        case .duckDuckGo: return URL(string: "https://duckduckgo.com/?q=\(q)")
        }
    }
}
public enum ChartColorMode: String, Codable, CaseIterable, Sendable { case accent, lightBlue, gray }

/// All shared settings. Module-private settings go into `module` (see SettingsStore.value/setValue),
/// so feature modules never need to change this type.
public struct AppSettings: Codable, Equatable, Sendable {
    public static let currentSchema = 1
    public static let marker = "com.maccheckup.settings"

    public var appID: String = AppSettings.marker
    public var schemaVersion: Int = AppSettings.currentSchema

    // General
    public var language: String = "en"
    public var languageManuallySet: Bool = false
    public var temperatureUnit: TemperatureUnit = .celsius
    public var closeAction: CloseAction = .quit
    public var backgroundMonitoring: BackgroundMonitoring = .full
    public var snapshotAfterStress: Bool = false
    // Appearance
    public var theme: ThemeChoice = .system
    /// "system" or one of AccentPreset raw values or "#RRGGBB".
    public var accent: String = "system"
    public var translucency: Double = 0.5
    public var density: DensityChoice = .auto
    public var animations: Bool = true
    public var sounds: Bool = true
    public var backgroundReactsToProblems: Bool = true
    public var chartColorMode: ChartColorMode = .accent
    public var chartFill: Bool = true
    public var chartGridlines: Bool = false
    // Alerts
    public var notificationsEnabled: Bool = true
    public var hideRepeatedNotifications: Bool = false
    /// nil = Auto (see ThermalLimits).
    public var cpuTempLimit: Int? = nil
    public var gpuTempLimit: Int? = nil
    // Advanced
    public var updateSpeed: UpdateSpeed = .normal
    public var reduceOnBattery: Bool = true
    public var searchProvider: SearchProvider = .google
    // Sensors / data
    public var sensorLogging: Bool = false
    public var sensorSharing: Bool = false
    public var reportFolder: String? = nil
    public var workshopMode: Bool = false
    public var workshopName: String = ""
    public var workshopPhone: String = ""
    public var workshopAddress: String = ""
    // Misc shared
    public var pingHost: String = "8.8.8.8"
    public var pingBackgroundTracking: Bool = false
    public var electricityPrice: Double = 0.25
    public var currency: String = "EUR"
    public var welcomeShown: Bool = false
    public var healthLastSeverity: Severity = .notTested
    public var healthLastRun: Date? = nil
    /// Module-owned values, keyed "<module>.<name>".
    public var module: [String: JSONValue] = [:]

    public init() {}

    /// Tolerant decoding: unknown keys are ignored, missing or invalid keys keep their defaults.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func get<T: Decodable>(_ key: CodingKeys, _ current: T) -> T { (try? c.decodeIfPresent(T.self, forKey: key)) ?? current }
        appID = get(.appID, appID); schemaVersion = get(.schemaVersion, schemaVersion)
        language = get(.language, language); languageManuallySet = get(.languageManuallySet, languageManuallySet)
        temperatureUnit = get(.temperatureUnit, temperatureUnit); closeAction = get(.closeAction, closeAction)
        backgroundMonitoring = get(.backgroundMonitoring, backgroundMonitoring)
        snapshotAfterStress = get(.snapshotAfterStress, snapshotAfterStress)
        theme = get(.theme, theme); accent = get(.accent, accent); translucency = get(.translucency, translucency)
        density = get(.density, density); animations = get(.animations, animations); sounds = get(.sounds, sounds)
        backgroundReactsToProblems = get(.backgroundReactsToProblems, backgroundReactsToProblems)
        chartColorMode = get(.chartColorMode, chartColorMode); chartFill = get(.chartFill, chartFill)
        chartGridlines = get(.chartGridlines, chartGridlines)
        notificationsEnabled = get(.notificationsEnabled, notificationsEnabled)
        hideRepeatedNotifications = get(.hideRepeatedNotifications, hideRepeatedNotifications)
        cpuTempLimit = (try? c.decodeIfPresent(Int.self, forKey: .cpuTempLimit)) ?? nil
        gpuTempLimit = (try? c.decodeIfPresent(Int.self, forKey: .gpuTempLimit)) ?? nil
        updateSpeed = get(.updateSpeed, updateSpeed); reduceOnBattery = get(.reduceOnBattery, reduceOnBattery)
        searchProvider = get(.searchProvider, searchProvider)
        sensorLogging = get(.sensorLogging, sensorLogging); sensorSharing = get(.sensorSharing, sensorSharing)
        reportFolder = (try? c.decodeIfPresent(String.self, forKey: .reportFolder)) ?? nil
        workshopMode = get(.workshopMode, workshopMode); workshopName = get(.workshopName, workshopName)
        workshopPhone = get(.workshopPhone, workshopPhone); workshopAddress = get(.workshopAddress, workshopAddress)
        pingHost = get(.pingHost, pingHost); pingBackgroundTracking = get(.pingBackgroundTracking, pingBackgroundTracking)
        electricityPrice = get(.electricityPrice, electricityPrice); currency = get(.currency, currency)
        welcomeShown = get(.welcomeShown, welcomeShown)
        healthLastSeverity = get(.healthLastSeverity, healthLastSeverity)
        healthLastRun = (try? c.decodeIfPresent(Date.self, forKey: .healthLastRun)) ?? nil
        module = get(.module, module)
        validate()
    }

    /// Puts out-of-range values back to their defaults. Never wipes user choices that are valid.
    public mutating func validate() {
        let d = AppSettings()
        if !(0...1).contains(translucency) { translucency = d.translucency }
        if let l = cpuTempLimit, !(60...120).contains(l) { cpuTempLimit = nil }
        if let l = gpuTempLimit, !(60...120).contains(l) { gpuTempLimit = nil }
        if electricityPrice < 0 || !electricityPrice.isFinite { electricityPrice = d.electricityPrice }
        if pingHost.trimmingCharacters(in: .whitespaces).isEmpty { pingHost = d.pingHost }
        if accent != "system", AccentPreset(rawValue: accent) == nil, !AppSettings.isHexColor(accent) { accent = d.accent }
        if language.isEmpty { language = d.language }
        schemaVersion = AppSettings.currentSchema
        appID = AppSettings.marker
    }

    public static func isHexColor(_ s: String) -> Bool {
        s.count == 7 && s.hasPrefix("#") && s.dropFirst().allSatisfy { $0.isHexDigit }
    }
}

public enum AccentPreset: String, CaseIterable, Sendable {
    case blue, purple, teal, green, orange, red
    public var hex: String {
        switch self {
        case .blue: "#2F7BF6"; case .purple: "#8B5CF6"; case .teal: "#14B8A6"
        case .green: "#22C55E"; case .orange: "#F59E0B"; case .red: "#EF4444"
        }
    }
}

/// Resolved temperature limits. Apple silicon runs hotter than PC parts by design, so Auto is
/// warn 95 °C / critical 105 °C for CPU and GPU die sensors. A manual limit L gives warn L-10 / critical L.
public struct ThermalLimits: Equatable, Sendable {
    public static let autoCritical = 105.0
    public var warning: Double
    public var critical: Double

    public static func resolve(manual: Int?) -> ThermalLimits {
        let crit = manual.map(Double.init) ?? autoCritical
        return ThermalLimits(warning: crit - 10, critical: crit)
    }
    public static var cpu: ThermalLimits { resolve(manual: SettingsStore.shared.settings.cpuTempLimit) }
    public static var gpu: ThermalLimits { resolve(manual: SettingsStore.shared.settings.gpuTempLimit) }

    public func severity(for celsius: Double) -> Severity {
        celsius >= critical ? .critical : (celsius >= warning ? .warning : .ok)
    }
}
