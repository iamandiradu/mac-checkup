import Foundation
import AppKit
import UniformTypeIdentifiers
import CheckupCore

/// Settings Export / Import / Reset (Settings > Data & reports).
enum SettingsBackup {
    /// "MacCheckup-settings-yyyy-MM-dd.json".
    static func exportFileName(date: Date = Date()) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
        return "MacCheckup-settings-\(f.string(from: date)).json"
    }

    /// Pure check that data really is a Mac Checkup settings file (marker + schema version).
    static func isSettingsFile(_ data: Data) -> Bool {
        guard let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        return raw["appID"] as? String == AppSettings.marker && raw["schemaVersion"] is Int
    }

    /// Copies the current settings into Backups before an import or reset. Returns the backup URL.
    @discardableResult
    static func backupCurrent(store: SettingsStore = .shared) -> URL? {
        store.flush()
        let dest = AppPaths.backups.appendingPathComponent("settings-\(AppPaths.fileStamp(seconds: true)).json")
        do { try store.export(to: dest); return dest } catch { AppLog.swallowed(error); return nil }
    }

    /// Re-applies settings that need a nudge outside SwiftUI after an import or reset.
    @MainActor
    static func applyLive() {
        let s = SettingsStore.shared.settings
        LanguageStore.shared.setLanguage(s.languageManuallySet ? s.language : LanguageStore.preferredSystemLanguage())
        SensorHub.shared.reschedule()
        ShellRuntime.shared.syncAll()
    }

    /// Relaunches the app when it runs from a bundle (same as SMD Win's restart after import/reset).
    @MainActor
    static func relaunchIfBundled() {
        guard AppVersion.isBundled else { return }
        SettingsStore.shared.flush()
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: config) { _, error in
            if let error { AppLog.swallowed(error); return }
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }

    // MARK: UI flows

    @MainActor
    static func runExport() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = exportFileName()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            SettingsStore.shared.flush()
            try SettingsStore.shared.export(to: url)
            ActivityLog.shared.add(tool: L.s("shell.backup.exportTool", "Settings export"), note: url.lastPathComponent)
            ShellToast.shared.show(L.s("shell.backup.exported", "Settings saved to a file"), reveal: url)
        } catch {
            Confirm.inform(title: L.s("shell.common.saveFailed", "The file could not be saved"), message: error.localizedDescription)
        }
    }

    @MainActor
    static func runImport() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let data = try? Data(contentsOf: url), isSettingsFile(data) else {
            Confirm.inform(title: L.s("shell.backup.importFailedTitle", "Settings not imported"),
                           message: L.s("shell.backup.invalid", "This is not a Mac Checkup settings file."))
            return
        }
        guard Confirm.ask(title: L.s("shell.backup.importConfirm", "Replace the current settings?"),
                          message: L.s("shell.backup.importDetail", "The settings from \"{0}\" replace the current ones. Mac Checkup restarts when it runs as an app.", url.lastPathComponent),
                          details: [L.s("shell.backup.keptCopy", "A copy of the current settings is kept in the Backups folder.")],
                          confirmTitle: L.s("shell.backup.replace", "Replace")) else { return }
        backupCurrent()
        do {
            try SettingsStore.shared.importSettings(from: url)
            ActivityLog.shared.add(tool: L.s("shell.backup.importTool", "Settings import"), note: url.lastPathComponent)
            applyLive()
            relaunchIfBundled()
        } catch {
            Confirm.inform(title: L.s("shell.backup.importFailedTitle", "Settings not imported"),
                           message: L.s("shell.backup.invalid", "This is not a Mac Checkup settings file."))
        }
    }

    @MainActor
    static func runReset() {
        guard Confirm.ask(title: L.s("shell.backup.resetConfirm", "Reset all settings to the defaults?"),
                          message: L.s("shell.backup.resetDetail", "Every option on this page returns to its default. Mac Checkup restarts when it runs as an app."),
                          details: [L.s("shell.backup.keptCopy", "A copy of the current settings is kept in the Backups folder.")],
                          confirmTitle: L.s("shell.backup.reset", "Reset"), destructive: true) else { return }
        backupCurrent()
        let welcome = SettingsStore.shared.settings.welcomeShown
        SettingsStore.shared.resetToDefaults()
        // The first-start notice was already read; do not show it again after a reset.
        SettingsStore.shared.update { $0.welcomeShown = welcome }
        ActivityLog.shared.add(tool: L.s("shell.backup.resetTool", "Settings reset"), note: "")
        applyLive()
        relaunchIfBundled()
    }
}
