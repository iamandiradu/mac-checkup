import Foundation
import Combine
import UserNotifications
import AppKit

/// Kinds of alerts; each kind has its own cooldown.
public enum AlertKind: String, Codable, CaseIterable, Sendable {
    case cpuTemperature, gpuTemperature, thermalThrottling, driveHealth, lowDiskSpace, internetLost
    case batteryService, pingLost, networkAlert, testFinished, general
}

public struct AppNotification: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID = UUID()
    public var kind: AlertKind
    public var severity: Severity
    public var title: String
    public var body: String
    public var date: Date = Date()
    /// PageID raw value to open when the notification is clicked.
    public var page: String?
    public var read: Bool = false

    public init(kind: AlertKind, severity: Severity, title: String, body: String, page: PageID? = nil) {
        self.kind = kind; self.severity = severity; self.title = title; self.body = body; self.page = page?.rawValue
    }
}

/// In-app notification centre (bell) + macOS notifications with per-kind cooldown.
/// Any module posts with `NotificationHub.shared.post(...)`; the shell module renders the bell.
public final class NotificationHub: ObservableObject {
    public static let shared = NotificationHub()
    public static let historyLimit = 100

    @Published public private(set) var items: [AppNotification] = []
    /// nil = not asked yet / not bundled.
    @Published public private(set) var systemAuthorized: Bool?
    private var lastPosted: [String: Date] = [:]
    private let url = AppPaths.file("notifications.json")

    private init() { items = AppPaths.readJSON([AppNotification].self, from: url) ?? [] }

    public var unreadCount: Int { items.filter { !$0.read }.count }
    public var highestUnreadSeverity: Severity { Severity.worst(items.filter { !$0.read }.map(\.severity)) }

    /// Cooldown per kind: 2 minutes (5 for network kinds), or 1 hour with "Hide repeated notifications".
    public static func cooldown(for kind: AlertKind, hideRepeated: Bool) -> TimeInterval {
        if kind == .testFinished || kind == .general { return 0 }
        if hideRepeated { return 3600 }
        return [.internetLost, .pingLost, .networkAlert].contains(kind) ? 300 : 120
    }

    /// Pure cooldown decision (unit-tested).
    public static func shouldPost(kind: AlertKind, last: Date?, now: Date, hideRepeated: Bool) -> Bool {
        guard let last else { return true }
        return now.timeIntervalSince(last) >= cooldown(for: kind, hideRepeated: hideRepeated)
    }

    /// Posts an alert. `dedupeKey` separates sources of the same kind (e.g. one per disk).
    /// Returns false when suppressed by the master switch or the cooldown.
    @discardableResult
    public func post(_ n: AppNotification, dedupeKey: String? = nil, force: Bool = false) -> Bool {
        let s = SettingsStore.shared.settings
        guard force || s.notificationsEnabled else { return false }
        let key = n.kind.rawValue + "|" + (dedupeKey ?? "")
        let now = Date()
        guard force || NotificationHub.shouldPost(kind: n.kind, last: lastPosted[key], now: now, hideRepeated: s.hideRepeatedNotifications) else { return false }
        lastPosted[key] = now
        let apply = {
            self.items = Array(([n] + self.items).prefix(NotificationHub.historyLimit))
            self.persist()
        }
        if Thread.isMainThread { apply() } else { DispatchQueue.main.async(execute: apply) }
        deliverToSystem(n)
        if s.sounds, n.severity >= .warning { DispatchQueue.main.async { NSSound(named: "Tink")?.play() } }
        AppLog.info("notification [\(n.kind.rawValue)] \(n.title) — \(n.body)")
        return true
    }

    public func markAllRead() {
        items = items.map { var c = $0; c.read = true; return c }
        persist()
    }

    public func clear() { items = []; persist() }

    public func dismiss(_ id: UUID) { items.removeAll { $0.id == id }; persist() }

    private func persist() { try? AppPaths.writeJSON(items, to: url) }

    /// Asks for notification permission (only from a real .app bundle; the bare binary must not crash).
    public func requestSystemAuthorization() {
        guard AppVersion.isBundled else { systemAuthorized = nil; return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, _ in
            DispatchQueue.main.async { self.systemAuthorized = granted }
        }
    }

    private func deliverToSystem(_ n: AppNotification) {
        guard AppVersion.isBundled else { return }
        let content = UNMutableNotificationContent()
        content.title = n.title
        content.body = n.body
        if let page = n.page { content.userInfo = ["page": page] }
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: n.id.uuidString, content: content, trigger: nil)) { error in
            if let error { AppLog.swallowed(error) }
        }
    }
}
