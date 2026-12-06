import SwiftUI
import AppKit
import Combine
import CheckupCore

/// Analog of SMD Win's desktop widget: a borderless, non-activating panel that floats above other windows on
/// every Space, shows the chosen readings (Gauges / Graphs / Compact), can be dragged (position saved and
/// validated against the connected screens), has adjustable opacity, optional click-through and
/// "show only on alert". Clicking a reading opens its page.
final class FloatingWidgetController: NSObject, NSWindowDelegate, @unchecked Sendable {
    private var panel: NSPanel?
    private var cancellables: Set<AnyCancellable> = []
    private var screenObserver: NSObjectProtocol?
    private var lastAlert: Severity = .ok

    var isVisible: Bool { panel?.isVisible == true }

    @MainActor
    func sync() {
        guard ShellPrefs.widgetEnabled.value else { close(); return }
        if panel == nil { create() }
        guard let panel else { return }
        panel.alphaValue = CGFloat(min(1, max(0.3, ShellPrefs.widgetOpacity.value)))
        panel.ignoresMouseEvents = ShellPrefs.widgetClickThrough.value
        panel.appearance = ShellAppearance.nsAppearance()
        resize()
        applyAlertVisibility(SensorHub.shared.latest)
    }

    @MainActor
    func close() {
        cancellables.removeAll()
        if let o = screenObserver { NotificationCenter.default.removeObserver(o); screenObserver = nil }
        panel?.orderOut(nil)
        panel = nil
    }

    @MainActor
    private func create() {
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 220, height: 120),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        p.isMovableByWindowBackground = true
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.delegate = self
        let host = DraggableHostingView(rootView: FloatingWidgetView())
        host.translatesAutoresizingMaskIntoConstraints = true
        p.contentView = host
        panel = p
        resize()
        place()
        p.orderFrontRegardless()
        SensorHub.shared.$latest.receive(on: DispatchQueue.main).sink { [weak self] s in
            MainActor.assumeIsolated { self?.applyAlertVisibility(s) }
        }.store(in: &cancellables)
        screenObserver = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.place() }
        }
    }

    @MainActor
    private func resize() {
        guard let panel, let host = panel.contentView as? DraggableHostingView<FloatingWidgetView> else { return }
        let size = host.fittingSize
        guard size.width > 10, size.height > 10 else { return }
        var f = panel.frame
        let top = f.maxY
        f.size = size
        f.origin.y = top - size.height
        panel.setFrame(f, display: true)
    }

    @MainActor
    private func place() {
        guard let panel else { return }
        let screens = NSScreen.screens.map(\.visibleFrame)
        let saved = ShellPrefs.widgetOrigin.value.flatMap { $0.count == 2 ? CGPoint(x: $0[0], y: $0[1]) : nil }
        let origin = WidgetPosition.validate(saved: saved, size: panel.frame.size, screens: screens,
                                             main: NSScreen.main?.visibleFrame ?? screens.first ?? .zero)
        panel.setFrameOrigin(origin)
    }

    @MainActor
    func resetPosition() {
        ShellPrefs.widgetOrigin.reset()
        place()
    }

    @MainActor
    private func applyAlertVisibility(_ s: SensorSnapshot?) {
        guard let panel else { return }
        resize()
        let metrics = ShellPrefs.widgetMetrics.value
        let state = s.map { MenuBarText.alertState(metrics: metrics, snapshot: $0, cpuLimits: .cpu, gpuLimits: .gpu) } ?? .ok
        let show = WidgetPosition.shouldShow(onlyOnAlert: ShellPrefs.widgetOnlyOnAlert.value, alert: state)
        if show, !panel.isVisible { panel.orderFrontRegardless() }
        if !show, panel.isVisible { panel.orderOut(nil) }
        if state >= .warning, lastAlert < .warning { FloatingWidgetModel.shared.pulse() }
        lastAlert = state
    }

    func windowDidMove(_ notification: Notification) {
        guard let panel else { return }
        let o = panel.frame.origin
        DispatchQueue.main.async { ShellPrefs.widgetOrigin.set([Double(o.x), Double(o.y)]) }
    }
}

/// Hosting view that lets the borderless panel be dragged by any non-control area.
final class DraggableHostingView<Content: View>: NSHostingView<Content> {
    override var mouseDownCanMoveWindow: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Pure placement rules (unit-tested).
enum WidgetPosition {
    static let margin: CGFloat = 16

    /// Keeps a saved origin when the widget is fully visible on one of the screens; otherwise the default
    /// bottom-right corner of the main screen.
    static func validate(saved: CGPoint?, size: CGSize, screens: [CGRect], main: CGRect) -> CGPoint {
        if let saved {
            let frame = CGRect(origin: saved, size: size)
            if screens.contains(where: { $0.contains(frame) }) { return saved }
        }
        return CGPoint(x: main.maxX - size.width - margin, y: main.minY + margin)
    }

    static func shouldShow(onlyOnAlert: Bool, alert: Severity) -> Bool {
        !onlyOnAlert || alert >= .warning
    }
}

/// Pulse state shared by the widget view (outline flashes once when an alert starts).
final class FloatingWidgetModel: ObservableObject {
    static let shared = FloatingWidgetModel()
    @Published var pulseToken = 0
    func pulse() { pulseToken += 1 }
}

struct FloatingWidgetView: View {
    @ObservedObject private var hub = SensorHub.shared
    @ObservedObject private var store = SettingsStore.shared
    @ObservedObject private var model = FloatingWidgetModel.shared
    @Environment(\.colorScheme) private var scheme
    @State private var pulsing = false

    var body: some View {
        let p = Palette.current(scheme)
        let metrics = MenuBarText.applicable(ShellPrefs.widgetMetrics.value, hasFans: MachineInfo.current.hasFans, hasBattery: MachineInfo.current.hasBattery)
        let style = ShellPrefs.widgetStyle.value
        let alert = hub.latest.map { MenuBarText.alertState(metrics: metrics, snapshot: $0, cpuLimits: .cpu, gpuLimits: .gpu) } ?? .ok
        Group {
            if let s = hub.latest, !metrics.isEmpty {
                switch style {
                case .compact: compact(s, metrics)
                case .graphs: graphs(s, metrics)
                case .gauges: gauges(s, metrics)
                }
            } else {
                Text(metrics.isEmpty ? L.s("shell.widget.noMetrics", "Choose readings in Settings") : L.s("shell.common.readingSensors", "Reading sensors…"))
                    .font(.caption).foregroundStyle(.secondary).padding(10)
            }
        }
        .padding(8)
        .background(VisualEffectBackground(material: .hudWindow).clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(alert >= .warning ? p.color(for: alert).opacity(pulsing ? 1 : 0.6) : p.cardBorder, lineWidth: pulsing ? 3 : 1))
        .fixedSize()
        .onChange(of: model.pulseToken) { _, _ in
            guard store.settings.animations else { return }
            withAnimation(.easeInOut(duration: 0.4).repeatCount(3, autoreverses: true)) { pulsing = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.3) { pulsing = false }
        }
        .contextMenu {
            Button(L.s("shell.menubar.open", "Open Mac Checkup")) { CloseBehavior.showMainWindow() }
            Button(L.s("shell.widget.settings", "Widget settings…")) { CloseBehavior.showMainWindow(page: .settings, target: "widget") }
            Button(L.s("shell.widget.hide", "Hide widget")) { ShellPrefs.widgetEnabled.set(false); ShellRuntime.shared.widget.sync() }
        }
    }

    private func value(_ m: MenuBarMetric, _ s: SensorSnapshot) -> String? {
        MenuBarText.text(for: m, snapshot: s, unit: store.settings.temperatureUnit)
    }

    private func sev(_ m: MenuBarMetric, _ s: SensorSnapshot) -> Severity {
        MenuBarText.severity(for: m, snapshot: s, cpuLimits: .cpu, gpuLimits: .gpu)
    }

    private func tint(_ m: MenuBarMetric, _ s: SensorSnapshot) -> Color {
        let v = sev(m, s)
        return v >= .warning ? Palette.current(scheme).color(for: v) : .primary
    }

    private func open(_ m: MenuBarMetric) { CloseBehavior.showMainWindow(page: m.page, target: m.pageTarget) }

    private func compact(_ s: SensorSnapshot, _ metrics: [MenuBarMetric]) -> some View {
        HStack(spacing: 10) {
            ForEach(metrics, id: \.self) { m in
                if let v = value(m, s) {
                    HStack(spacing: 3) {
                        Image(systemName: m.symbol).font(.caption2).foregroundStyle(.secondary)
                        Text(v).font(.system(.callout, design: .rounded).monospacedDigit()).foregroundStyle(tint(m, s))
                    }
                    .onTapGesture { open(m) }
                    .help(m.title)
                }
            }
        }
    }

    private func graphs(_ s: SensorSnapshot, _ metrics: [MenuBarMetric]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(metrics, id: \.self) { m in
                if let v = value(m, s) {
                    HStack(spacing: 8) {
                        Text(m.shortTitle).font(.caption2.weight(.semibold)).foregroundStyle(.secondary).frame(width: 30, alignment: .leading)
                        Sparkline(values: m.historyKey.map { hub.history($0, last: 90) } ?? [], color: tint(m, s) == .primary ? nil : tint(m, s),
                                  fill: store.settings.chartFill)
                            .frame(width: 90, height: 20)
                        Text(v).font(.system(.callout, design: .rounded).monospacedDigit()).foregroundStyle(tint(m, s))
                            .frame(minWidth: 64, alignment: .trailing)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { open(m) }
                    .help(m.title)
                }
            }
        }
    }

    private func gauges(_ s: SensorSnapshot, _ metrics: [MenuBarMetric]) -> some View {
        HStack(spacing: 8) {
            ForEach(metrics, id: \.self) { m in
                if let v = value(m, s) {
                    VStack(spacing: 2) {
                        DialGauge(fraction: fraction(m, s), label: v, severity: sev(m, s) >= .warning ? sev(m, s) : nil)
                            .frame(width: 64, height: 64)
                        Text(m.shortTitle).font(.caption2).foregroundStyle(.secondary)
                    }
                    .onTapGesture { open(m) }
                    .help(m.title)
                }
            }
        }
    }

    /// 0…1 position on a gauge.
    private func fraction(_ m: MenuBarMetric, _ s: SensorSnapshot) -> Double {
        switch m {
        case .cpuTemp: return min(1, max(0, ((s.cpuTemp ?? 0) - 20) / (ThermalLimits.cpu.critical - 20)))
        case .cpuLoad: return s.cpuLoad / 100
        case .gpuLoad: return (s.gpuLoad ?? 0) / 100
        case .memory: return s.memory.usedPercent / 100
        case .battery: return (s.battery?.percent ?? 0) / 100
        case .fan:
            guard let f = s.fans.first, let mx = f.maxRPM, mx > 0 else { return 0 }
            return min(1, f.rpm / mx)
        case .power:
            let w = MenuBarText.power(s) ?? 0
            return min(1, w / ChartScale.niceMax(max(w, 30)))
        case .network:
            let r = s.netDownBps
            return min(1, r / ChartScale.niceMax(max(r, 1_000_000)))
        }
    }
}
