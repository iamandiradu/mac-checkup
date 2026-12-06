import SwiftUI

/// Small coloured state word ("Normal", "Hot", "Needs attention").
public struct StatusPill: View {
    @Environment(\.colorScheme) private var scheme
    let text: String
    let severity: Severity
    public init(_ text: String, severity: Severity) { self.text = text; self.severity = severity }
    public var body: some View {
        let c = Palette.current(scheme).color(for: severity)
        Text(text)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 8).padding(.vertical, 3)
            .foregroundStyle(c)
            .background(c.opacity(0.15), in: Capsule())
            .accessibilityLabel(text)
    }
}

/// Status dot (LED).
public struct StatusDot: View {
    @Environment(\.colorScheme) private var scheme
    let severity: Severity
    let size: CGFloat
    public init(_ severity: Severity, size: CGFloat = 8) { self.severity = severity; self.size = size }
    public var body: some View {
        Circle().fill(Palette.current(scheme).color(for: severity)).frame(width: size, height: size)
    }
}

/// Card with a title, optional subtitle and trailing accessory. `alert` outlines the card in a status colour.
public struct SectionCard<Accessory: View, Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.theme) private var theme
    let title: String?
    let subtitle: String?
    let alert: Severity?
    let accessory: Accessory
    let content: Content

    public init(_ title: String? = nil, subtitle: String? = nil, alert: Severity? = nil,
                @ViewBuilder accessory: () -> Accessory, @ViewBuilder content: () -> Content) {
        self.title = title; self.subtitle = subtitle; self.alert = alert
        self.accessory = accessory(); self.content = content()
    }

    public var body: some View {
        let p = Palette.current(scheme)
        VStack(alignment: .leading, spacing: 10 * theme.scale) {
            if title != nil || subtitle != nil {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        if let title { Text(title).font(.headline) }
                        if let subtitle { Text(subtitle).font(.caption).foregroundStyle(.secondary) }
                    }
                    Spacer(minLength: 8)
                    accessory
                }
            }
            content
        }
        .padding(14 * theme.scale)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(p.cardBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(alert.map { p.color(for: $0) } ?? p.cardBorder, lineWidth: alert == nil ? 1 : 1.5))
    }
}

public extension SectionCard where Accessory == EmptyView {
    init(_ title: String? = nil, subtitle: String? = nil, alert: Severity? = nil, @ViewBuilder content: () -> Content) {
        self.init(title, subtitle: subtitle, alert: alert, accessory: { EmptyView() }, content: content)
    }
}

/// Label + value line used in detail columns. Rows whose value is nil are not rendered at all.
public struct FactRow: View {
    let label: String
    let value: String?
    let severity: Severity?
    public init(_ label: String, _ value: String?, severity: Severity? = nil) { self.label = label; self.value = value; self.severity = severity }
    @Environment(\.colorScheme) private var scheme
    public var body: some View {
        if let value {
            HStack(alignment: .firstTextBaseline) {
                Text(label).foregroundStyle(.secondary)
                Spacer(minLength: 12)
                Text(value)
                    .foregroundStyle(severity.map { Palette.current(scheme).color(for: $0) } ?? Color.primary)
                    .multilineTextAlignment(.trailing).textSelection(.enabled)
            }
            .font(.callout)
        }
    }
}

/// One metric line: label, big value, sparkline and optional status pill.
public struct MetricRow: View {
    let label: String
    let value: String
    let history: [Double?]
    let range: ClosedRange<Double>?
    let pill: (text: String, severity: Severity)?
    public init(label: String, value: String, history: [Double?] = [], range: ClosedRange<Double>? = nil,
                pill: (text: String, severity: Severity)? = nil) {
        self.label = label; self.value = value; self.history = history; self.range = range; self.pill = pill
    }
    public var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(label).font(.caption).foregroundStyle(.secondary)
                Text(value).font(.title3.weight(.semibold)).monospacedDigit()
            }
            .frame(minWidth: 90, alignment: .leading)
            Sparkline(values: history, range: range).frame(height: 34)
            if let pill { StatusPill(pill.text, severity: pill.severity) }
        }
    }
}

/// Problems-first list. Empty list shows the "all good" line instead.
public struct ProblemList: View {
    let problems: [Problem]
    let allGoodText: String
    let limit: Int?
    public init(_ problems: [Problem], allGoodText: String, limit: Int? = nil) {
        self.problems = problems; self.allGoodText = allGoodText; self.limit = limit
    }
    public var body: some View {
        let sorted = problems.sorted { $0.severity > $1.severity }
        let shown = limit.map { Array(sorted.prefix($0)) } ?? sorted
        VStack(alignment: .leading, spacing: 8) {
            if sorted.isEmpty {
                HStack(spacing: 8) { StatusDot(.ok); Text(allGoodText).foregroundStyle(.secondary) }
            }
            ForEach(shown) { p in
                HStack(alignment: .top, spacing: 8) {
                    StatusDot(p.severity).padding(.top, 5)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(p.title).font(.callout.weight(.medium))
                        if !p.explanation.isEmpty { Text(p.explanation).font(.caption).foregroundStyle(.secondary) }
                    }
                    Spacer(minLength: 8)
                    if let title = p.actionTitle, let action = p.action {
                        Button(title) { AppRouter.shared.perform(action) }.controlSize(.small)
                    }
                }
            }
            if let limit, sorted.count > limit {
                Text(L.s("core.more", "+{0} more", sorted.count - limit)).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// Standard rendering of loading / empty / error / no-permission states.
public struct StateView: View {
    public enum Kind { case loading(String?), empty(String), failed(String), noPermission(hint: String, action: JumpAction?) }
    let kind: Kind
    public init(_ kind: Kind) { self.kind = kind }
    public var body: some View {
        VStack(spacing: 10) {
            switch kind {
            case .loading(let text):
                ProgressView().controlSize(.small)
                if let text { Text(text).foregroundStyle(.secondary) }
            case .empty(let text):
                Image(systemName: "tray").font(.title2).foregroundStyle(.secondary)
                Text(text).foregroundStyle(.secondary)
            case .failed(let text):
                Image(systemName: "exclamationmark.triangle").font(.title2).foregroundStyle(.orange)
                Text(text).foregroundStyle(.secondary).textSelection(.enabled)
            case .noPermission(let hint, let action):
                Image(systemName: "lock").font(.title2).foregroundStyle(.secondary)
                Text(hint).foregroundStyle(.secondary)
                if let action {
                    Button(L.s("core.openSettings", "Open System Settings")) { AppRouter.shared.perform(action) }
                }
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
    }
}

public extension LoadState {
    /// Renders the non-loaded states with StateView, the loaded state with `content`.
    @ViewBuilder
    func view<Content: View>(loadingText: String? = nil, @ViewBuilder content: (Value) -> Content) -> some View {
        switch self {
        case .loading: StateView(.loading(loadingText))
        case .loaded(let v): content(v)
        case .empty(let t): StateView(.empty(t))
        case .failed(let t): StateView(.failed(t))
        case .noPermission(let hint, let action): StateView(.noPermission(hint: hint, action: action))
        }
    }
}

/// Page header: title, subtitle and trailing buttons. Every page starts with one.
public struct PageHeader<Trailing: View>: View {
    let title: String
    let subtitle: String?
    let trailing: Trailing
    public init(_ title: String, subtitle: String? = nil, @ViewBuilder trailing: () -> Trailing) {
        self.title = title; self.subtitle = subtitle; self.trailing = trailing()
    }
    public var body: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.title2.weight(.semibold))
                if let subtitle { Text(subtitle).font(.callout).foregroundStyle(.secondary) }
            }
            Spacer()
            trailing
        }
        // Space between the page title and the content under it, on every page.
        .padding(.bottom, 10)
    }
}

public extension PageHeader where Trailing == EmptyView {
    init(_ title: String, subtitle: String? = nil) { self.init(title, subtitle: subtitle, trailing: { EmptyView() }) }
}

/// Segmented block bar (SMD Win style) for a 0…1 fraction.
public struct BlockBar: View {
    let fraction: Double
    let blocks: Int
    let color: Color
    public init(fraction: Double, blocks: Int = 10, color: Color = .accentColor) { self.fraction = fraction; self.blocks = blocks; self.color = color }
    public var body: some View {
        HStack(spacing: 2) {
            ForEach(0..<blocks, id: \.self) { i in
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(Double(i) < (fraction * Double(blocks)).rounded() ? color : Color.secondary.opacity(0.18))
            }
        }
        .frame(height: 8)
    }
}

/// Confirmation used before EVERY system change: lists exactly what will change, default button is Cancel.
public enum Confirm {
    /// Returns true when the user confirmed. `details` lists the exact settings/commands about to change.
    @MainActor
    public static func ask(title: String, message: String, details: [String] = [], confirmTitle: String,
                           destructive: Bool = false) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = ([message] + details.map { "• " + $0 }).joined(separator: "\n")
        alert.alertStyle = destructive ? .critical : .warning
        let cancel = alert.addButton(withTitle: L.s("core.cancel", "Cancel"))
        cancel.keyEquivalent = "\u{1b}"
        let ok = alert.addButton(withTitle: confirmTitle)
        ok.hasDestructiveAction = destructive
        return alert.runModal() == .alertSecondButtonReturn
    }

    @MainActor
    public static func inform(title: String, message: String) {
        let alert = NSAlert()
        alert.messageText = title; alert.informativeText = message
        alert.addButton(withTitle: L.s("core.ok", "OK"))
        alert.runModal()
    }
}

/// Link-looking button in the accent colour chosen in Settings (the system `.link` style is always blue).
public struct AccentLinkButtonStyle: ButtonStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View {
        AccentLink(configuration: configuration)
    }
    private struct AccentLink: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.isEnabled) private var isEnabled
        @State private var hovering = false
        var body: some View {
            configuration.label
                .foregroundStyle(.tint)
                .underline(hovering && isEnabled)
                .opacity(!isEnabled ? 0.45 : (configuration.isPressed ? 0.6 : 1))
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
        }
    }
}

public extension ButtonStyle where Self == AccentLinkButtonStyle {
    static var accentLink: AccentLinkButtonStyle { AccentLinkButtonStyle() }
}
