import SwiftUI
import AppKit
import UniformTypeIdentifiers
import CheckupCore

/// Tools of the Network page (tab bar order as in SMD Win; diagnose and lanSpeed are reached from buttons).
enum NetworkTool: String, CaseIterable, Identifiable {
    case overview, speed, ping, trace, dns, ports, lan, wifi, firewall, apps, fixes, diagnose, lanSpeed
    var id: String { rawValue }
    static let tabs: [NetworkTool] = [.overview, .speed, .ping, .trace, .dns, .ports, .lan, .wifi, .firewall, .apps, .fixes]

    var title: String {
        switch self {
        case .overview: L.s("net.tab.overview", "Overview")
        case .speed: L.s("net.tab.speed", "Speed test")
        case .ping: L.s("net.tab.ping", "Ping")
        case .trace: L.s("net.tab.trace", "Traceroute")
        case .dns: L.s("net.tab.dns", "DNS")
        case .ports: L.s("net.tab.ports", "Ports")
        case .lan: L.s("net.tab.lan", "LAN")
        case .wifi: L.s("net.tab.wifi", "Wi-Fi")
        case .firewall: L.s("net.tab.firewall", "Firewall")
        case .apps: L.s("net.tab.apps", "Apps")
        case .fixes: L.s("net.tab.fixes", "Quick fixes")
        case .diagnose: L.s("net.tab.diagnose", "Diagnose")
        case .lanSpeed: L.s("net.tab.lanSpeed", "LAN speed")
        }
    }

    /// Deep-link target string ("ping", "ping:8.8.8.8", "lan", "speed"…). "lanspeed" also accepted.
    static func parse(_ target: String) -> (NetworkTool, String?)? {
        let parts = target.split(separator: ":", maxSplits: 1).map(String.init)
        guard let key = parts.first?.lowercased() else { return nil }
        let tool: NetworkTool? = key == "lanspeed" ? .lanSpeed : NetworkTool(rawValue: key)
        guard let t = tool else { return nil }
        return (t, parts.count > 1 ? parts[1] : nil)
    }
}

/// Owns the selected tool and pending deep-link arguments so tools keep running when the tab changes.
final class NetworkStore: ObservableObject {
    static let shared = NetworkStore()
    @Published var tool: NetworkTool = .overview
    @Published var pendingArgument: [NetworkTool: String] = [:]
    @Published var showSettings = false

    func open(_ tool: NetworkTool, target: String? = nil) {
        if let target { pendingArgument[tool] = target }
        self.tool = tool
        if AppRouter.shared.selectedPage != .network { AppRouter.shared.navigate(to: .network) }
    }

    /// Returns and clears the pending argument of a tool.
    func takeArgument(_ tool: NetworkTool) -> String? {
        guard let v = pendingArgument[tool] else { return nil }
        pendingArgument[tool] = nil
        return v
    }

    func handle(target: String) {
        guard let (t, arg) = NetworkTool.parse(target) else { return }
        open(t, target: arg)
    }
}

/// Settings of this module (module-private values in SettingsStore).
enum NetSettings {
    static func bool(_ k: String, _ d: Bool) -> Bool { SettingsStore.shared.value("network.\(k)", default: d) }
    static func int(_ k: String, _ d: Int) -> Int { SettingsStore.shared.value("network.\(k)", default: d) }
    static func set<T: Codable>(_ k: String, _ v: T) { SettingsStore.shared.setValue("network.\(k)", v) }

    static var trafficWindow: Int { let w = int("trafficWindow", 300); return [300, 600, 1800, 3600].contains(w) ? w : 300 }
    static var alertNewApp: Bool { bool("alertNewApp", false) }
    static var alertMbPerMin: Int { int("alertMbPerMin", 0) }
    static var alertBlocklist: Bool { bool("alertBlocklist", false) }
    static var alertSystemBanner: Bool { bool("alertSystemBanner", true) }
    static var onlineIpInfo: Bool { bool("onlineIpInfo", false) }
    static var hidePublicIP: Bool { bool("hidePublicIP", false) }
    static var notifyInternetLost: Bool { bool("notifyInternetLost", true) }
    static var anyAlertOn: Bool { alertNewApp || alertMbPerMin > 0 || alertBlocklist }
}

/// Title + one-line explanation + trailing controls, at the top of every tool.
struct ToolIntro<Trailing: View>: View {
    let title: String
    let text: String
    let trailing: Trailing
    init(title: String, text: String, @ViewBuilder trailing: () -> Trailing) { self.title = title; self.text = text; self.trailing = trailing() }
    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.title3.weight(.semibold))
                Text(text).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            HStack(spacing: 8) { trailing }
        }
    }
}

/// One-sentence verdict with a status dot (problems first).
struct VerdictLine: View {
    let severity: Severity
    let text: String
    var detail: String? = nil
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            StatusDot(severity, size: 10).padding(.top, 4)
            VStack(alignment: .leading, spacing: 2) {
                Text(text).fontWeight(.semibold)
                if let d = detail, !d.isEmpty { Text(d).font(.callout).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.04)))
    }
}

/// Small figure tile: label above, big value, coloured by severity.
struct StatTile: View {
    let label: String
    let value: String
    var severity: Severity? = nil
    var help: String? = nil
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label.uppercased()).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            Text(value).font(.title3.weight(.semibold).monospacedDigit())
                .foregroundStyle(severity.map { Palette.current(scheme).color(for: $0) } ?? Color.primary)
                .lineLimit(1).minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.04)))
        .help(help ?? "")
    }
}

/// Note shown before scanning tools.
struct OwnNetworkNote: View {
    var body: some View {
        Label(L.s("net.ownNetworks", "Only scan networks and devices you own or administer."), systemImage: "hand.raised")
            .font(.caption).foregroundStyle(.secondary)
    }
}

/// "What leaves this Mac" line naming an external endpoint.
struct EndpointNote: View {
    let text: String
    var body: some View {
        Label(text, systemImage: "network").font(.caption).foregroundStyle(.secondary)
    }
}

enum NetUtil {
    static func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }

    static func ms(_ v: Double?) -> String {
        guard let v else { return "" }
        return v < 10 ? String(format: "%.1f ms", v) : "\(Int(v.rounded())) ms"
    }

    static func mbps(_ v: Double) -> String {
        v >= 100 ? "\(Int(v.rounded())) Mbps" : String(format: "%.1f Mbps", v)
    }

    static func time(_ d: Date) -> String {
        let f = DateFormatter(); f.locale = LanguageStore.shared.locale; f.dateFormat = "HH:mm:ss"
        return f.string(from: d)
    }

    /// Opens http://<host> in the default browser.
    static func openInBrowser(_ host: String) {
        let h = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
        if let u = URL(string: "http://\(h)") { NSWorkspace.shared.open(u) }
    }

    /// Asks where to save a CSV and writes it (RFC 4180 lines via ReportExporter.csvLine).
    @MainActor static func saveCSV(name: String, header: [String], rows: [[String]]) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.directoryURL = AppPaths.reportsEffective
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let text = csvText(header: header, rows: rows)
        do { try text.write(to: url, atomically: true, encoding: .utf8); ReportExporter.reveal(url) }
        catch { Confirm.inform(title: L.s("net.export.failed", "Export failed"), message: error.localizedDescription) }
    }

    static func csvText(header: [String], rows: [[String]]) -> String {
        ([header] + rows).map(ReportExporter.csvLine).joined(separator: "\n") + "\n"
    }

    /// "Network-Apps_2026-12-06_1430.csv"
    static func fileName(_ base: String, date: Date = Date()) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd_HHmm"
        return "\(base)_\(f.string(from: date)).csv"
    }
}

/// Coloured chip (Allow / Block, Normal / Check / Risky).
struct Chip: View {
    let text: String
    let severity: Severity
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let c = Palette.current(scheme).color(for: severity)
        Text(text).font(.caption.weight(.semibold))
            .padding(.horizontal, 8).padding(.vertical, 2)
            .background(Capsule().fill(c.opacity(0.16)))
            .foregroundStyle(c)
    }
}

/// Runs a page timer only while the view is visible.
struct VisibleTimer: ViewModifier {
    let interval: TimeInterval
    let action: () -> Void
    @State private var timer: Timer?
    func body(content: Content) -> some View {
        content
            .onAppear {
                action()
                timer?.invalidate()
                timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { _ in action() }
            }
            .onDisappear { timer?.invalidate(); timer = nil }
    }
}

extension View {
    func whileVisible(every interval: TimeInterval, _ action: @escaping () -> Void) -> some View {
        modifier(VisibleTimer(interval: interval, action: action))
    }
}
