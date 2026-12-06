import SwiftUI
import AppKit
import Combine

/// Sidebar badge of a page.
public struct PageBadge: Equatable, Sendable {
    public var text: String?          // e.g. "2"; nil = dot only
    public var severity: Severity
    public init(text: String? = nil, severity: Severity) { self.text = text; self.severity = severity }
}

/// App-wide navigation and cross-module signalling. Modules never import each other; they talk through this.
public final class AppRouter: ObservableObject {
    public static let shared = AppRouter()

    @Published public var selectedPage: PageID = .dashboard
    /// Text of the sidebar search field (the Settings page also filters by it).
    @Published public var searchText = ""
    /// Incremented by Cmd-R / F5; the visible page reloads when it changes.
    @Published public private(set) var refreshToken = 0
    /// Incremented by Esc / Cmd-.; running benchmarks and scans on the visible page stop.
    @Published public private(set) var cancelToken = 0
    @Published public private(set) var badges: [PageID: PageBadge] = [:]
    /// Pages with a test in progress (animated sidebar badge).
    @Published public private(set) var runningTests: Set<PageID> = []
    /// One-shot deep-link targets per page (tab name, host, pid…).
    private var targets: [PageID: String] = [:]
    /// Published so pages can react when a target arrives while they are already visible.
    @Published public private(set) var targetToken = 0

    /// Installed by the app shell: opens an auxiliary window.
    public var windowOpener: (@MainActor (_ id: String, _ value: String?) -> Void)?

    private init() {}

    public func navigate(to page: PageID, target: String? = nil) {
        onMain {
            if let target { self.targets[page] = target; self.targetToken += 1 }
            self.selectedPage = page
        }
    }

    /// Returns and clears the pending deep-link target of a page. Pages call this in onAppear and on targetToken changes.
    public func consumeTarget(for page: PageID) -> String? {
        defer { targets[page] = nil }
        return targets[page]
    }

    @MainActor
    public func openWindow(id: String, value: String? = nil) { windowOpener?(id, value) }

    public func requestRefresh() { onMain { self.refreshToken += 1 } }
    public func requestCancel() { onMain { self.cancelToken += 1 } }

    public func setBadge(_ badge: PageBadge?, for page: PageID) {
        onMain { if self.badges[page] != badge { self.badges[page] = badge } }
    }

    public func setTestRunning(_ running: Bool, on page: PageID) {
        onMain { if running { self.runningTests.insert(page) } else { self.runningTests.remove(page) } }
    }

    /// Performs a JumpAction (page navigation, URL, auxiliary window).
    public func perform(_ action: JumpAction) {
        onMain {
            switch action {
            case .page(let raw, let target):
                if let id = PageID(rawValue: raw) { self.navigate(to: id, target: target) }
            case .url(let s):
                if let u = URL(string: s) { NSWorkspace.shared.open(u) }
            case .window(let id):
                MainActor.assumeIsolated { self.openWindow(id: id) }
            }
        }
    }

    /// Opens the default browser with a search for `query` using the provider from Settings.
    /// Callers must strip user names, home paths and serial numbers from the query first.
    public func searchOnline(_ query: String) {
        if let u = SettingsStore.shared.settings.searchProvider.url(for: query) { onMain { NSWorkspace.shared.open(u) } }
    }

    private func onMain(_ work: @escaping () -> Void) {
        if Thread.isMainThread { work() } else { DispatchQueue.main.async(execute: work) }
    }
}

/// Well-known System Settings deep links (they change between macOS releases: on failure fall back to opening System Settings).
public enum SettingsPane {
    public static let softwareUpdate = "x-apple.systempreferences:com.apple.Software-Update-Settings.extension"
    public static let network = "x-apple.systempreferences:com.apple.Network-Settings.extension"
    public static let wifi = "x-apple.systempreferences:com.apple.wifi-settings-extension"
    public static let firewall = "x-apple.systempreferences:com.apple.Network-Settings.extension?Firewall"
    public static let battery = "x-apple.systempreferences:com.apple.Battery-Settings.extension"
    public static let loginItems = "x-apple.systempreferences:com.apple.LoginItems-Settings.extension"
    public static let sharing = "x-apple.systempreferences:com.apple.Sharing-Settings.extension"
    public static let timeMachine = "x-apple.systempreferences:com.apple.Time-Machine-Settings.extension"
    public static let fullDiskAccess = "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"
    public static let automation = "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation"
    public static let appManagement = "x-apple.systempreferences:com.apple.preference.security?Privacy_AppBundles"
    public static let locationServices = "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices"
    public static let localNetwork = "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork"
    public static let notifications = "x-apple.systempreferences:com.apple.Notifications-Settings.extension"
    public static let accessibilityDisplay = "x-apple.systempreferences:com.apple.Accessibility-Settings.extension?Display"
    public static let privacySecurity = "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension"

    @MainActor
    public static func open(_ link: String) {
        if let u = URL(string: link), NSWorkspace.shared.open(u) { return }
        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/System Settings.app"))
    }
}

/// Probes for optional permissions. Results are hints for the UI, never hard failures.
public enum Permissions {
    /// Full Disk Access probe: tries to list a TCC-protected folder.
    public static var hasFullDiskAccess: Bool {
        let probe = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/com.apple.TCC")
        return (try? FileManager.default.contentsOfDirectory(atPath: probe.path)) != nil
    }
    public static var isAdminUser: Bool { CommandRunner.isAdminUser }
}
