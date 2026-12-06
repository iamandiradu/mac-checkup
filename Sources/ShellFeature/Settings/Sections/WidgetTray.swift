import SwiftUI
import CheckupCore

struct WidgetTraySection: View {
    @ObservedObject private var store = SettingsStore.shared
    @ObservedObject private var hub = SensorHub.shared

    private var available: [MenuBarMetric] {
        MenuBarText.applicable(MenuBarMetric.allCases, hasFans: MachineInfo.current.hasFans, hasBattery: MachineInfo.current.hasBattery)
    }

    var body: some View {
        let _ = store.settings  // re-render on module value changes
        SettingsSectionCard(.widget) {
            SettingRow("menuBar", symbol: "menubar.rectangle",
                       subtitle: L.s("shell.menubar.hint", "Up to 8 readings next to the clock; hover for min / average / max, click for details. Leave room for the notch: 2-3 readings fit best."),
                       changed: menuBarChanged, onReset: {
                [ShellPrefs.menuBarEnabled.key, ShellPrefs.menuBarMetrics.key, ShellPrefs.menuBarSeparate.key,
                 ShellPrefs.menuBarSize.key, ShellPrefs.menuBarColored.key].forEach { SettingsStore.shared.setValue($0, Optional<Bool>.none) }
            }) {
                Toggle("", isOn: ShellPrefs.menuBarEnabled.binding).toggleStyle(.switch).labelsHidden()
            } below: {
                if ShellPrefs.menuBarEnabled.value {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(L.s("shell.widget.shows", "Shows")).font(.caption).foregroundStyle(.secondary)
                        MetricChips(all: available, selected: ShellPrefs.menuBarMetrics.value) { ShellPrefs.menuBarMetrics.set($0) }
                        HStack(spacing: 14) {
                            Toggle(L.s("shell.menubar.separate", "One item per reading"), isOn: ShellPrefs.menuBarSeparate.binding)
                            Toggle(L.s("shell.menubar.colored", "Colour by state"), isOn: ShellPrefs.menuBarColored.binding)
                            Picker(L.s("shell.menubar.size", "Text size"), selection: ShellPrefs.menuBarSize.binding) {
                                Text(L.s("shell.size.s", "S")).tag(ShellPrefs.MenuBarSize.small)
                                Text(L.s("shell.size.m", "M")).tag(ShellPrefs.MenuBarSize.medium)
                                Text(L.s("shell.size.l", "L")).tag(ShellPrefs.MenuBarSize.large)
                            }
                            .pickerStyle(.segmented).frame(width: 170)
                        }
                        .font(.caption)
                        preview
                    }
                    .padding(.leading, 38)
                }
            }

            SettingRow("floatingWidget", symbol: "rectangle.on.rectangle",
                       subtitle: L.s("shell.widget.hint", "A small window with live readings that stays above other windows on every desktop. Drag it anywhere; click a reading to open its page."),
                       changed: widgetChanged, onReset: {
                [ShellPrefs.widgetEnabled.key, ShellPrefs.widgetStyle.key, ShellPrefs.widgetMetrics.key, ShellPrefs.widgetOnlyOnAlert.key,
                 ShellPrefs.widgetOpacity.key, ShellPrefs.widgetClickThrough.key, ShellPrefs.widgetOrigin.key].forEach { SettingsStore.shared.setValue($0, Optional<Bool>.none) }
            }) {
                Toggle("", isOn: ShellPrefs.widgetEnabled.binding).toggleStyle(.switch).labelsHidden()
            } below: {
                if ShellPrefs.widgetEnabled.value {
                    VStack(alignment: .leading, spacing: 8) {
                        Picker(L.s("shell.widget.style", "Style"), selection: ShellPrefs.widgetStyle.binding) {
                            Text(L.s("shell.widget.gauges", "Gauges")).tag(ShellPrefs.WidgetStyle.gauges)
                            Text(L.s("shell.widget.graphs", "Graphs")).tag(ShellPrefs.WidgetStyle.graphs)
                            Text(L.s("shell.widget.compact", "Compact")).tag(ShellPrefs.WidgetStyle.compact)
                        }
                        .pickerStyle(.segmented).frame(width: 300)
                        Text(L.s("shell.widget.shows", "Shows")).font(.caption).foregroundStyle(.secondary)
                        MetricChips(all: available, selected: ShellPrefs.widgetMetrics.value, limit: 6) { ShellPrefs.widgetMetrics.set($0) }
                        Toggle(L.s("shell.widget.onlyOnAlert", "Show only on alert (hidden while all readings are normal)"), isOn: ShellPrefs.widgetOnlyOnAlert.binding)
                        Toggle(L.s("shell.widget.clickThrough", "Let clicks pass through (cannot be dragged while on)"), isOn: ShellPrefs.widgetClickThrough.binding)
                        HStack(spacing: 6) {
                            Text(L.s("shell.widget.opacity", "Opacity")).foregroundStyle(.secondary)
                            Slider(value: ShellPrefs.widgetOpacity.binding, in: 0.4...1).frame(width: 140)
                            Button(L.s("shell.widget.resetPosition", "Reset position")) { ShellRuntime.shared.widget.resetPosition() }
                                .buttonStyle(.accentLink)
                        }
                    }
                    .font(.caption)
                    .padding(.leading, 38)
                }
            }
        }
    }

    private var menuBarChanged: Bool {
        !(ShellPrefs.menuBarEnabled.isDefault && ShellPrefs.menuBarMetrics.isDefault && ShellPrefs.menuBarSeparate.isDefault
          && ShellPrefs.menuBarSize.isDefault && ShellPrefs.menuBarColored.isDefault)
    }

    private var widgetChanged: Bool {
        !(ShellPrefs.widgetEnabled.isDefault && ShellPrefs.widgetStyle.isDefault && ShellPrefs.widgetMetrics.isDefault
          && ShellPrefs.widgetOnlyOnAlert.isDefault && ShellPrefs.widgetOpacity.isDefault && ShellPrefs.widgetClickThrough.isDefault)
    }

    /// Live preview strip of what the menu bar shows.
    @ViewBuilder private var preview: some View {
        if let s = hub.latest {
            let metrics = MenuBarText.applicable(ShellPrefs.menuBarMetrics.value, hasFans: MachineInfo.current.hasFans, hasBattery: MachineInfo.current.hasBattery)
            let text = metrics.compactMap { MenuBarText.text(for: $0, snapshot: s, unit: store.settings.temperatureUnit) }.joined(separator: "  ")
            HStack(spacing: 6) {
                Text(L.s("shell.menubar.preview", "Preview")).foregroundStyle(.secondary)
                Text(text.isEmpty ? "–" : text).font(.system(size: 12, weight: .medium).monospacedDigit())
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Color.secondary.opacity(0.15), in: RoundedRectangle(cornerRadius: 5))
            }
        }
    }
}
