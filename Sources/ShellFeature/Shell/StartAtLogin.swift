import Foundation
import ServiceManagement
import CheckupCore

/// "Open at login" through SMAppService.mainApp (System Settings > General > Login Items).
/// Only works from the bundled, signed app; `swift run` shows the row disabled with a note.
enum StartAtLogin {
    enum State: Equatable { case enabled, disabled, requiresApproval, unavailable }

    static var isSupported: Bool { AppVersion.isBundled }

    static var state: State {
        guard isSupported else { return .unavailable }
        switch SMAppService.mainApp.status {
        case .enabled: return .enabled
        case .requiresApproval: return .requiresApproval
        case .notRegistered: return .disabled
        case .notFound: return .unavailable
        @unknown default: return .disabled
        }
    }

    /// Returns an error text when registration failed.
    @discardableResult
    static func set(_ on: Bool) -> String? {
        guard isSupported else { return note(for: .unavailable) }
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            AppLog.info("open at login: \(on)")
            return nil
        } catch {
            AppLog.warning("open at login change failed: \(error)")
            return error.localizedDescription
        }
    }

    static func note(for state: State) -> String? {
        switch state {
        case .enabled, .disabled: nil
        case .requiresApproval: L.s("shell.login.approval", "macOS needs your approval in System Settings > General > Login Items.")
        case .unavailable: L.s("shell.login.unavailable", "Available when Mac Checkup runs as an installed app (not from the developer build).")
        }
    }
}
