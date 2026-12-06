import SwiftUI
import AppKit

/// Colour tokens defined in code (no asset catalog: SwiftPM CLI builds do not compile .xcassets).
public struct Palette: Sendable {
    public var ok: Color
    public var info: Color
    public var warning: Color
    public var critical: Color
    public var muted: Color
    public var cardBackground: Color
    public var cardBorder: Color
    public var chartBlue: Color
    public var chartLightBlue: Color
    public var chartGray: Color

    public static let light = Palette(
        ok: Color(hex: "#1E9E52"), info: Color(hex: "#2F7BF6"), warning: Color(hex: "#D98200"), critical: Color(hex: "#D92D20"),
        muted: Color(hex: "#6B7280"), cardBackground: Color.white.opacity(0.78), cardBorder: Color.black.opacity(0.08),
        chartBlue: Color(hex: "#2F7BF6"), chartLightBlue: Color(hex: "#5AA9F8"), chartGray: Color(hex: "#8A8F98"))
    public static let dark = Palette(
        ok: Color(hex: "#34C76F"), info: Color(hex: "#5B9CFF"), warning: Color(hex: "#F5A524"), critical: Color(hex: "#FF5A4F"),
        muted: Color(hex: "#9AA1AC"), cardBackground: Color.white.opacity(0.06), cardBorder: Color.white.opacity(0.10),
        chartBlue: Color(hex: "#5B9CFF"), chartLightBlue: Color(hex: "#7CC0FF"), chartGray: Color(hex: "#9AA1AC"))

    public static func current(_ scheme: ColorScheme) -> Palette { scheme == .dark ? .dark : .light }

    public func color(for severity: Severity) -> Color {
        switch severity {
        case .ok: ok
        case .info: info
        case .warning: warning
        case .critical: critical
        case .notTested: muted
        }
    }
}

public extension Color {
    /// "#RRGGBB" → Color (gray when malformed).
    init(hex: String) {
        var v: UInt64 = 0
        let s = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        guard s.count == 6, Scanner(string: s).scanHexInt64(&v) else { self = .gray; return }
        self = Color(red: Double((v >> 16) & 0xff) / 255, green: Double((v >> 8) & 0xff) / 255, blue: Double(v & 0xff) / 255)
    }
}

/// Theme values derived from settings; injected by the app root with `.environment(\.theme, …)`.
public struct Theme: Equatable {
    public var accent: Color
    /// Colour for charts: the accent, unless it looks like a status colour (then charts stay blue).
    public var chart: Color
    /// 0.9 for compact density, 1.0 standard. Multiply paddings and font sizes by it.
    public var scale: CGFloat
    public var animations: Bool

    public init(accent: Color = .accentColor, chart: Color = Color(hex: "#2F7BF6"), scale: CGFloat = 1, animations: Bool = true) {
        self.accent = accent; self.chart = chart; self.scale = scale; self.animations = animations
    }

    public static func resolve(settings s: AppSettings, scheme: ColorScheme, screenHeight: CGFloat?, reduceMotion: Bool) -> Theme {
        let palette = Palette.current(scheme)
        let accentHex: String? = s.accent == "system" ? nil : (AccentPreset(rawValue: s.accent)?.hex ?? s.accent)
        // The system accent is passed as a fixed RGB colour: menu pickers and pull-down menus drew their arrow
        // red when given the dynamic controlAccentColor, while other controls showed it correctly.
        let accent = accentHex.map { Color(hex: $0) } ?? Theme.systemAccent()
        var chart: Color
        switch s.chartColorMode {
        case .accent:
            let statusLike = accentHex.map { Theme.looksLikeStatusColor(hex: $0) } ?? Theme.systemAccentLooksLikeStatus()
            chart = statusLike ? palette.chartBlue : accent
        case .lightBlue: chart = palette.chartLightBlue
        case .gray: chart = palette.chartGray
        }
        let compact: Bool
        switch s.density {
        case .compact: compact = true
        case .standard: compact = false
        case .auto: compact = (screenHeight ?? 1000) < 900
        }
        return Theme(accent: accent, chart: chart, scale: compact ? 0.9 : 1, animations: s.animations && !reduceMotion)
    }

    /// Pure: red / orange / yellow / green hues read as status colours (unit-tested).
    public static func looksLikeStatusColor(hex: String) -> Bool {
        var v: UInt64 = 0
        let s = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        guard s.count == 6, Scanner(string: s).scanHexInt64(&v) else { return false }
        let r = Double((v >> 16) & 0xff) / 255, g = Double((v >> 8) & 0xff) / 255, b = Double(v & 0xff) / 255
        let mx = max(r, g, b), mn = min(r, g, b), d = mx - mn
        guard d > 0.15, mx > 0.3 else { return false }
        var h: Double
        if mx == r { h = ((g - b) / d).truncatingRemainder(dividingBy: 6) } else if mx == g { h = (b - r) / d + 2 } else { h = (r - g) / d + 4 }
        h *= 60; if h < 0 { h += 360 }
        return h < 70 || h > 335 || (h >= 90 && h <= 160)
    }

    /// The current system accent colour, resolved to fixed sRGB components.
    public static func systemAccent() -> Color {
        guard let c = NSColor.controlAccentColor.usingColorSpace(.sRGB) else { return Color(nsColor: .controlAccentColor) }
        return Color(.sRGB, red: Double(c.redComponent), green: Double(c.greenComponent), blue: Double(c.blueComponent), opacity: 1)
    }

    static func systemAccentLooksLikeStatus() -> Bool {
        guard let c = NSColor.controlAccentColor.usingColorSpace(.sRGB) else { return false }
        let hex = String(format: "#%02X%02X%02X", Int(c.redComponent * 255), Int(c.greenComponent * 255), Int(c.blueComponent * 255))
        return looksLikeStatusColor(hex: hex)
    }
}

private struct ThemeKey: EnvironmentKey { static let defaultValue = Theme() }
public extension EnvironmentValues {
    var theme: Theme {
        get { self[ThemeKey.self] }
        set { self[ThemeKey.self] = newValue }
    }
}

/// Vibrancy background (analog of Mica); alpha from the "Window translucency" setting.
public struct VisualEffectBackground: NSViewRepresentable {
    public var material: NSVisualEffectView.Material
    public init(material: NSVisualEffectView.Material = .underWindowBackground) { self.material = material }
    public func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.blendingMode = .behindWindow; v.state = .followsWindowActiveState; v.material = material
        return v
    }
    public func updateNSView(_ v: NSVisualEffectView, context: Context) { v.material = material }
}
