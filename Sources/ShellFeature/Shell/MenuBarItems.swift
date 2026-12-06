import SwiftUI
import AppKit
import Combine
import CheckupCore

/// Analog of SMD Win's notification-area sensor icons: NSStatusItems showing the chosen readings as compact
/// text ("62° 18% 7W"), one item or one per reading, coloured by state, tooltip with min/avg/max, and a popover
/// with live values and "Open Mac Checkup". When the close action is "keep running in the menu bar" an app icon
/// item is always present so the window can be brought back.
final class MenuBarController: NSObject {
    private var items: [(metric: MenuBarMetric?, item: NSStatusItem)] = []
    private var cancellable: AnyCancellable?
    private var popover: NSPopover?
    private var tick = 0

    var isShowingMetrics: Bool { items.contains { $0.metric != nil } }

    /// Rebuilds items from settings. Cheap; call after any related setting changes.
    @MainActor
    func sync() {
        let s = SettingsStore.shared.settings
        let enabled = ShellPrefs.menuBarEnabled.value
        let metrics = MenuBarText.applicable(ShellPrefs.menuBarMetrics.value, hasFans: MachineInfo.current.hasFans,
                                              hasBattery: MachineInfo.current.hasBattery)
        let separate = ShellPrefs.menuBarSeparate.value
        var wanted: [MenuBarMetric?] = []
        if enabled, !metrics.isEmpty {
            wanted = separate ? metrics.prefix(8).map { Optional($0) } : [nil]
        }
        let needAppItem = wanted.isEmpty && (s.closeAction == .keepInMenuBar)
        let signature = wanted.map { $0?.rawValue ?? "all" } + (needAppItem ? ["app"] : [])
        let current = items.map { $0.metric?.rawValue ?? (isMetricsItem($0.item) ? "all" : "app") }
        if signature != current {
            removeAll()
            if needAppItem {
                let it = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
                configure(it, metric: nil, appIcon: true)
                items = [(nil, it)]
            } else {
                for m in wanted {
                    let it = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
                    configure(it, metric: m, appIcon: false)
                    items.append((m, it))
                }
            }
        }
        if wanted.isEmpty {
            cancellable = nil
        } else if cancellable == nil {
            cancellable = SensorHub.shared.$latest.receive(on: DispatchQueue.main).sink { [weak self] snap in
                guard let snap else { return }
                MainActor.assumeIsolated { self?.update(snap) }
            }
        }
        if let latest = SensorHub.shared.latest { update(latest) }
    }

    /// Makes sure an item exists to bring the window back (menu-bar mode).
    @MainActor
    func ensureAppItem() { sync() }

    @MainActor
    func removeAll() {
        for (_, it) in items { NSStatusBar.system.removeStatusItem(it) }
        items = []
        popover?.close()
    }

    private func isMetricsItem(_ it: NSStatusItem) -> Bool { it.button?.identifier?.rawValue == "metrics" }

    @MainActor
    private func configure(_ it: NSStatusItem, metric: MenuBarMetric?, appIcon: Bool) {
        guard let b = it.button else { return }
        b.identifier = NSUserInterfaceItemIdentifier(appIcon ? "app" : (metric?.rawValue ?? "metrics"))
        b.target = self
        b.action = #selector(clicked(_:))
        b.sendAction(on: [.leftMouseUp, .rightMouseUp])
        if appIcon {
            b.image = NSImage(systemSymbolName: "stethoscope", accessibilityDescription: AppPaths.appName)
            b.toolTip = AppPaths.appName
        } else {
            b.imagePosition = .noImage
            b.font = font()
        }
    }

    private func font() -> NSFont {
        let size: CGFloat = switch ShellPrefs.menuBarSize.value { case .small: 10.5; case .medium: 12; case .large: 13.5 }
        return NSFont.monospacedDigitSystemFont(ofSize: size, weight: .medium)
    }

    @MainActor
    private func update(_ snap: SensorSnapshot) {
        let unit = SettingsStore.shared.settings.temperatureUnit
        let colored = ShellPrefs.menuBarColored.value
        let all = MenuBarText.applicable(ShellPrefs.menuBarMetrics.value, hasFans: MachineInfo.current.hasFans, hasBattery: MachineInfo.current.hasBattery)
        tick += 1
        let refreshTooltip = tick % 5 == 1
        for (metric, it) in items {
            guard let b = it.button, b.identifier?.rawValue != "app" else { continue }
            let list = metric.map { [$0] } ?? Array(all.prefix(8))
            b.attributedTitle = MenuBarController.attributed(list, snapshot: snap, unit: unit, colored: colored, font: font())
            if refreshTooltip { b.toolTip = MenuBarController.tooltip(list) }
        }
    }

    static func attributed(_ metrics: [MenuBarMetric], snapshot: SensorSnapshot, unit: TemperatureUnit, colored: Bool, font: NSFont) -> NSAttributedString {
        let out = NSMutableAttributedString()
        let cpu = ThermalLimits.cpu, gpu = ThermalLimits.gpu
        for m in metrics {
            guard let text = MenuBarText.text(for: m, snapshot: snapshot, unit: unit) else { continue }
            if out.length > 0 { out.append(NSAttributedString(string: "  ", attributes: [.font: font])) }
            var color = NSColor.labelColor
            if colored {
                switch MenuBarText.severity(for: m, snapshot: snapshot, cpuLimits: cpu, gpuLimits: gpu) {
                case .critical: color = .systemRed
                case .warning: color = .systemOrange
                default: break
                }
            }
            out.append(NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color]))
        }
        if out.length == 0 { out.append(NSAttributedString(string: "–", attributes: [.font: font])) }
        return out
    }

    /// "CPU temperature: min 41° · avg 48° · max 63°" per metric, last 10 minutes.
    static func tooltip(_ metrics: [MenuBarMetric]) -> String {
        var lines: [String] = []
        for m in metrics {
            guard let key = m.historyKey, let st = SeriesStats(SensorHub.shared.history(key, last: 600)) else { continue }
            let f: (Double) -> String = { v in
                switch m {
                case .cpuTemp: Format.temperature(v)
                case .cpuLoad, .gpuLoad, .memory, .battery: Format.percent(v)
                case .network: Format.rate(v)
                case .power: Format.watts(v)
                case .fan: "\(Int(v.rounded())) rpm"
                }
            }
            lines.append(L.s("shell.menubar.tooltipLine", "{0}: min {1} · avg {2} · max {3}", m.title, f(st.min), f(st.average), f(st.max)))
        }
        lines.append(L.s("shell.menubar.tooltipFooter", "Last 10 minutes. Click for details."))
        return lines.joined(separator: "\n")
    }

    @objc @MainActor private func clicked(_ sender: NSStatusBarButton) {
        if let p = popover, p.isShown { p.close(); return }
        let p = NSPopover()
        p.behavior = .transient
        p.animates = SettingsStore.shared.settings.animations
        let root = MenuBarPopoverView(close: { [weak p] in p?.close() })
        let host = NSHostingController(rootView: root)
        p.contentViewController = host
        p.appearance = ShellAppearance.nsAppearance()
        popover = p
        p.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
        p.contentViewController?.view.window?.makeKey()
    }
}

/// NSAppearance that follows Settings > Appearance > Theme (for AppKit panels and popovers).
enum ShellAppearance {
    static func nsAppearance() -> NSAppearance? {
        switch SettingsStore.shared.settings.theme {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}

/// Popover shown from a menu-bar item: live values with sparklines, page shortcuts, open app, quit.
struct MenuBarPopoverView: View {
    @ObservedObject private var hub = SensorHub.shared
    @Environment(\.colorScheme) private var scheme
    var close: () -> Void

    var body: some View {
        let metrics = MenuBarText.applicable(MenuBarMetric.allCases, hasFans: MachineInfo.current.hasFans, hasBattery: MachineInfo.current.hasBattery)
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(AppPaths.appName).font(.headline)
                Spacer()
                if let s = hub.latest, s.thermalPressure.rawValue >= ThermalPressure.serious.rawValue {
                    StatusPill(L.s("shell.widget.throttling", "Slowing down to cool"), severity: s.thermalPressure.severity)
                }
            }
            if let s = hub.latest {
                ForEach(metrics, id: \.self) { m in
                    if let text = MenuBarText.text(for: m, snapshot: s, unit: SettingsStore.shared.settings.temperatureUnit) {
                        Button {
                            close(); CloseBehavior.showMainWindow(page: m.page, target: m.pageTarget)
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: m.symbol).frame(width: 18).foregroundStyle(.secondary)
                                Text(m.title).frame(width: 120, alignment: .leading)
                                Sparkline(values: m.historyKey.map { hub.history($0, last: 120) } ?? [], fill: true)
                                    .frame(width: 90, height: 18)
                                Text(text).monospacedDigit().frame(minWidth: 70, alignment: .trailing)
                                    .foregroundStyle(color(MenuBarText.severity(for: m, snapshot: s, cpuLimits: .cpu, gpuLimits: .gpu)))
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            } else {
                Text(L.s("shell.common.readingSensors", "Reading sensors…")).foregroundStyle(.secondary)
            }
            Divider()
            HStack {
                Button(L.s("shell.menubar.open", "Open Mac Checkup")) { close(); CloseBehavior.showMainWindow() }
                    .keyboardShortcut(.defaultAction)
                Button(L.s("shell.menubar.settings", "Menu bar settings…")) { close(); CloseBehavior.showMainWindow(page: .settings, target: "widget") }
                    .buttonStyle(.accentLink)
                Spacer()
                Button(L.s("shell.menubar.quit", "Quit")) { NSApp.terminate(nil) }
            }
        }
        .padding(14)
        .frame(width: 400)
    }

    private func color(_ s: Severity) -> Color {
        s >= .warning ? Palette.current(scheme).color(for: s) : .primary
    }
}
