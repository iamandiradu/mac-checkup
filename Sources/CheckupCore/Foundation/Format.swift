import Foundation

/// Display formatting shared by all pages and reports. Values that cannot be read are nil upstream
/// and the row is hidden; these helpers never invent a dash.
public enum Format {
    public static func bytes(_ v: UInt64) -> String { bytes(Double(v)) }
    public static func bytes(_ v: Double) -> String {
        let units = ["B", "KB", "MB", "GB", "TB"]
        var value = v, i = 0
        while value >= 1024, i < units.count - 1 { value /= 1024; i += 1 }
        return number(value, decimals: i == 0 ? 0 : (value >= 100 ? 0 : 1)) + " " + units[i]
    }
    /// Bytes per second with auto unit ("12.4 MB/s").
    public static func rate(_ bytesPerSecond: Double) -> String { bytes(max(0, bytesPerSecond)) + "/s" }
    public static func percent(_ v: Double, decimals: Int = 0) -> String { number(v, decimals: decimals) + " %" }
    public static func watts(_ v: Double) -> String { number(v, decimals: v >= 100 ? 0 : 1) + " W" }
    public static func frequency(mhz: Double) -> String {
        mhz >= 1000 ? number(mhz / 1000, decimals: 2) + " GHz" : number(mhz, decimals: 0) + " MHz"
    }
    public static func number(_ v: Double, decimals: Int) -> String {
        let f = NumberFormatter()
        f.locale = LanguageStore.shared.locale
        f.numberStyle = .decimal
        f.minimumFractionDigits = decimals; f.maximumFractionDigits = decimals
        return f.string(from: NSNumber(value: v)) ?? String(format: "%.\(decimals)f", v)
    }
    /// "34 min", "5 h 12 min", "3 d 4 h".
    public static func duration(_ seconds: TimeInterval) -> String {
        let s = Int(max(0, seconds))
        if s < 60 { return "\(s) s" }
        if s < 3600 { return "\(s / 60) min" }
        if s < 86400 { return "\(s / 3600) h \((s % 3600) / 60) min" }
        return "\(s / 86400) d \((s % 86400) / 3600) h"
    }
    /// Stopwatch style "04:12" / "1:04:12".
    public static func clock(_ seconds: TimeInterval) -> String {
        let s = Int(max(0, seconds))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60) : String(format: "%02d:%02d", s / 60, s % 60)
    }
    public static func date(_ d: Date, time: Bool = false) -> String {
        let f = DateFormatter()
        f.locale = LanguageStore.shared.locale
        f.dateStyle = .short; f.timeStyle = time ? .short : .none
        return f.string(from: d)
    }
    /// Temperature in the unit chosen in Settings. Data always stays in Celsius.
    public static func temperature(_ celsius: Double, decimals: Int = 0) -> String {
        switch SettingsStore.shared.settings.temperatureUnit {
        case .celsius: return number(celsius, decimals: decimals) + " °C"
        case .fahrenheit: return number(celsius * 9 / 5 + 32, decimals: decimals) + " °F"
        }
    }
}
