import Foundation
import AppKit
import CheckupCore

/// What happens when the main window is closed.
enum CloseOutcome: Equatable {
    /// The app keeps running with the Dock icon (another window is still open).
    case keepRunning
    /// The app keeps running as a menu-bar app (no Dock icon).
    case hideToMenuBar
    /// The app quits (the app delegate terminates after the last window).
    case quit
}

enum CloseBehavior {
    /// Pure decision table (unit-tested).
    static func decide(action: CloseAction, otherVisibleWindows: Int) -> CloseOutcome {
        switch action {
        case .quit: return otherVisibleWindows > 0 ? .keepRunning : .quit
        case .keepInMenuBar: return otherVisibleWindows > 0 ? .keepRunning : .hideToMenuBar
        }
    }

    /// Called when a regular window closes.
    @MainActor
    static func windowWillClose(_ window: NSWindow) {
        guard window.isEqual(MainWindowBridge.shared.window) else {
            // An auxiliary window closed while the main window is hidden: go back to menu-bar mode.
            if MainWindowBridge.shared.window?.isVisible != true, SettingsStore.shared.settings.closeAction == .keepInMenuBar {
                DispatchQueue.main.async { if visibleRegularWindows(excluding: nil) == 0 { enterMenuBarMode() } }
            }
            return
        }
        let others = visibleRegularWindows(excluding: window)
        switch decide(action: SettingsStore.shared.settings.closeAction, otherVisibleWindows: others) {
        case .hideToMenuBar: enterMenuBarMode()
        case .keepRunning, .quit: break
        }
    }

    @MainActor
    static func visibleRegularWindows(excluding window: NSWindow?) -> Int {
        NSApp.windows.filter { w in
            w.isVisible && !w.isEqual(window) && !(w is NSPanel) && w.styleMask.contains(.titled) && w.level == .normal
        }.count
    }

    @MainActor
    static func enterMenuBarMode() {
        ShellRuntime.shared.menuBar.ensureAppItem()
        NSApp.setActivationPolicy(.accessory)
        AppLog.info("main window closed: running in the menu bar")
    }

    /// Brings the main window back (from the menu-bar item or the floating widget).
    @MainActor
    static func showMainWindow(page: PageID? = nil, target: String? = nil) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        MainWindowBridge.shared.showMain()
        if let page { AppRouter.shared.navigate(to: page, target: target) }
        ShellRuntime.shared.menuBar.sync()
    }
}

/// Keeps a reference to the main window (captured from a toolbar view) and a way to reopen it.
final class MainWindowBridge {
    static let shared = MainWindowBridge()
    weak var window: NSWindow?
    /// Installed by a view inside the main window (`openWindow(id: "main")`).
    var reopen: (() -> Void)?
    private var closeObserver: NSObjectProtocol?

    @MainActor
    func attach(_ w: NSWindow) {
        guard window !== w else { return }
        window = w
        w.setFrameAutosaveName("MacCheckupMainWindow")
    }

    @MainActor
    func installCloseObserver() {
        guard closeObserver == nil else { return }
        closeObserver = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { note in
            guard let w = note.object as? NSWindow else { return }
            MainActor.assumeIsolated { CloseBehavior.windowWillClose(w) }
        }
    }

    @MainActor
    func showMain() {
        if let reopen {
            reopen()
            window?.makeKeyAndOrderFront(nil)
        } else if let w = window {
            w.makeKeyAndOrderFront(nil)
        } else if let w = NSApp.windows.first(where: { $0.identifier?.rawValue.contains("main") == true }) {
            w.makeKeyAndOrderFront(nil)
        }
    }
}
