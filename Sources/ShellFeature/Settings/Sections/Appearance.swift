import SwiftUI
import AppKit
import CheckupCore

struct AppearanceSection: View {
    @ObservedObject private var store = SettingsStore.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let s = store.settings
        SettingsSectionCard(.appearance) {
            SettingRow("theme", symbol: "circle.lefthalf.filled",
                       changed: !SettingsIndex.isDefault(\.theme, in: s), onReset: { store.reset(\.theme) }) {
                EmptyView()
            } below: {
                HStack(spacing: 12) {
                    ForEach(ThemeChoice.allCases, id: \.self) { t in ThemeThumb(choice: t, selected: s.theme == t) { store.update { $0.theme = t } } }
                }
                .padding(.leading, 38)
            }

            SettingRow("accent", symbol: "paintbrush",
                       subtitle: chartNote(s),
                       changed: !SettingsIndex.isDefault(\.accent, in: s), onReset: { store.reset(\.accent) }) {
                EmptyView()
            } below: {
                AccentPicker(value: s.accent) { v in store.update { $0.accent = v } }
                    .padding(.leading, 38)
            }

            SettingRow("translucency", symbol: "square.on.square.dashed",
                       subtitle: reduceTransparency ? L.s("shell.appearance.reduceTransparency", "Reduce transparency is on in macOS accessibility settings, so the effect is weaker.") : nil,
                       changed: !SettingsIndex.isDefault(\.translucency, in: s), onReset: { store.reset(\.translucency) }) {
                HStack(spacing: 6) {
                    Text(L.s("shell.appearance.less", "Less")).font(.caption).foregroundStyle(.secondary)
                    Slider(value: store.binding(\.translucency), in: 0...1).frame(width: 140)
                    Text(L.s("shell.appearance.more", "More")).font(.caption).foregroundStyle(.secondary)
                }
            }

            SettingRow("density", symbol: "rectangle.compress.vertical",
                       subtitle: densityHint(s.density),
                       changed: !SettingsIndex.isDefault(\.density, in: s), onReset: { store.reset(\.density) }) {
                Picker("", selection: store.binding(\.density)) {
                    Text(L.s("shell.density.auto", "Auto")).tag(DensityChoice.auto)
                    Text(L.s("shell.density.compact", "Compact")).tag(DensityChoice.compact)
                    Text(L.s("shell.density.standard", "Standard")).tag(DensityChoice.standard)
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 240)
            }

            SettingRow("animations", symbol: "sparkles",
                       subtitle: reduceMotion ? L.s("shell.appearance.reduceMotion", "Reduce motion is on in macOS, so animations stay off.") : L.s("shell.appearance.animationsHint", "Charts, page changes, the screenshot flash and the end-of-test tick."),
                       changed: !SettingsIndex.isDefault(\.animations, in: s), onReset: { store.reset(\.animations) }) {
                Toggle("", isOn: store.binding(\.animations)).toggleStyle(.switch).labelsHidden()
            }

            SettingRow("sounds", symbol: "speaker.wave.2",
                       subtitle: L.s("shell.appearance.soundsHint", "Quiet sounds for alerts, screenshots and finished tests."),
                       changed: !SettingsIndex.isDefault(\.sounds, in: s), onReset: { store.reset(\.sounds) }) {
                Toggle("", isOn: store.binding(\.sounds)).toggleStyle(.switch).labelsHidden()
            }

            SettingRow("charts", symbol: "chart.xyaxis.line",
                       changed: !(SettingsIndex.isDefault(\.chartColorMode, in: s) && SettingsIndex.isDefault(\.chartFill, in: s) && SettingsIndex.isDefault(\.chartGridlines, in: s)),
                       onReset: { store.update { $0.chartColorMode = .accent; $0.chartFill = true; $0.chartGridlines = false } }) {
                Picker("", selection: store.binding(\.chartColorMode)) {
                    Text(L.s("shell.charts.accent", "Accent colour")).tag(ChartColorMode.accent)
                    Text(L.s("shell.charts.lightBlue", "Light blue")).tag(ChartColorMode.lightBlue)
                    Text(L.s("shell.charts.gray", "Grey")).tag(ChartColorMode.gray)
                }
                .labelsHidden().frame(width: 150)
            } below: {
                HStack(spacing: 16) {
                    Toggle(L.s("shell.charts.fill", "Fill under the line"), isOn: store.binding(\.chartFill))
                    Toggle(L.s("shell.charts.grid", "Gridlines"), isOn: store.binding(\.chartGridlines))
                    Sparkline(values: ChartPreview.values, color: nil, fill: s.chartFill, gridlines: s.chartGridlines)
                        .frame(width: 120, height: 26)
                }
                .font(.caption).padding(.leading, 38)
            }

            SettingRow("backgroundReacts", symbol: "exclamationmark.triangle",
                       subtitle: L.s("shell.appearance.reactsHint", "A soft red tint appears behind the dashboard while something needs attention."),
                       changed: !SettingsIndex.isDefault(\.backgroundReactsToProblems, in: s), onReset: { store.reset(\.backgroundReactsToProblems) }) {
                Toggle("", isOn: store.binding(\.backgroundReactsToProblems)).toggleStyle(.switch).labelsHidden()
            }
        }
    }

    private func densityHint(_ d: DensityChoice) -> String {
        guard d == .auto else { return L.s("shell.density.hint", "Compact makes everything about 10 % smaller.") }
        let compact = (NSScreen.main?.visibleFrame.height ?? 1000) < 900
        return compact ? L.s("shell.density.autoCompact", "Automatic: Compact on this display") : L.s("shell.density.autoStandard", "Automatic: Standard on this display")
    }

    private func chartNote(_ s: AppSettings) -> String? {
        guard s.chartColorMode == .accent, s.accent != "system" else { return nil }
        let hex = AccentPreset(rawValue: s.accent)?.hex ?? s.accent
        return Theme.looksLikeStatusColor(hex: hex) ? L.s("shell.accent.statusNote", "Charts stay blue because this colour looks like a warning colour.") : nil
    }
}

enum ChartPreview {
    static let values: [Double?] = [22, 25, 24, 30, 42, 38, 35, 47, 52, 44, 40, 46, 58, 49, 45]
}

/// Preview thumbnail of a theme.
struct ThemeThumb: View {
    let choice: ThemeChoice
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                ZStack {
                    switch choice {
                    case .light: thumb(dark: false)
                    case .dark: thumb(dark: true)
                    case .system:
                        HStack(spacing: 0) { thumb(dark: false); thumb(dark: true) }
                    }
                }
                .frame(width: 84, height: 54)
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(selected ? Color.accentColor : Color.secondary.opacity(0.3), lineWidth: selected ? 2.5 : 1))
                Text(title).font(.caption)
            }
        }
        .buttonStyle(.plain)
    }

    private var title: String {
        switch choice {
        case .system: L.s("shell.theme.system", "System")
        case .light: L.s("shell.theme.light", "Light")
        case .dark: L.s("shell.theme.dark", "Dark")
        }
    }

    private func thumb(dark: Bool) -> some View {
        let bg = dark ? Color(hex: "#1E1F24") : Color(hex: "#F3F4F6")
        let card = dark ? Color.white.opacity(0.10) : Color.white
        return ZStack(alignment: .topLeading) {
            bg
            HStack(spacing: 3) {
                RoundedRectangle(cornerRadius: 2).fill(dark ? Color.white.opacity(0.06) : Color.black.opacity(0.05)).frame(width: 14)
                VStack(spacing: 3) {
                    RoundedRectangle(cornerRadius: 2).fill(card).frame(height: 14)
                    RoundedRectangle(cornerRadius: 2).fill(card)
                }
            }
            .padding(4)
        }
    }
}

/// macOS accent + presets + custom colour.
struct AccentPicker: View {
    let value: String
    let onChange: (String) -> Void

    var body: some View {
        HStack(spacing: 8) {
            dot(color: Color(nsColor: .controlAccentColor), selected: value == "system", help: L.s("shell.accent.system", "macOS accent colour")) { onChange("system") }
            ForEach(AccentPreset.allCases, id: \.self) { p in
                dot(color: Color(hex: p.hex), selected: value == p.rawValue, help: presetName(p)) { onChange(p.rawValue) }
            }
            ColorPicker(L.s("shell.accent.custom", "Custom…"), selection: Binding(
                get: { AppSettings.isHexColor(value) ? Color(hex: value) : Color.accentColor },
                set: { c in if let hex = ColorHex.hex(from: c) { onChange(hex) } }), supportsOpacity: false)
            .font(.caption)
            if AppSettings.isHexColor(value) { Text(value).font(.caption.monospaced()).foregroundStyle(.secondary) }
        }
    }

    private func presetName(_ p: AccentPreset) -> String {
        switch p {
        case .blue: L.s("shell.accent.blue", "Blue")
        case .purple: L.s("shell.accent.purple", "Purple")
        case .teal: L.s("shell.accent.teal", "Teal")
        case .green: L.s("shell.accent.green", "Green")
        case .orange: L.s("shell.accent.orange", "Orange")
        case .red: L.s("shell.accent.red", "Red")
        }
    }

    private func dot(color: Color, selected: Bool, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Circle().fill(color).frame(width: 20, height: 20)
                .overlay(Circle().strokeBorder(Color.primary.opacity(selected ? 0.9 : 0), lineWidth: 2).padding(-3))
        }
        .buttonStyle(.plain).help(help)
    }
}

enum ColorHex {
    /// "#RRGGBB" of a SwiftUI colour in sRGB.
    static func hex(from color: Color) -> String? {
        guard let c = NSColor(color).usingColorSpace(.sRGB) else { return nil }
        return hex(r: c.redComponent, g: c.greenComponent, b: c.blueComponent)
    }

    /// Pure formatting (unit-tested).
    static func hex(r: CGFloat, g: CGFloat, b: CGFloat) -> String {
        func h(_ v: CGFloat) -> Int { Int((min(1, max(0, v)) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", h(r), h(g), h(b))
    }
}
