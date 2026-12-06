import SwiftUI
import CheckupCore

/// Toolbar item "notifications": bell with unread badge and a popover list.
public struct NotificationsToolbarButton: View {
    @ObservedObject private var hub = NotificationHub.shared
    @Environment(\.colorScheme) private var scheme
    @State private var open = false
    public init() {}

    public var body: some View {
        Button { open.toggle() } label: {
            ZStack(alignment: .topTrailing) {
                Image(systemName: hub.unreadCount > 0 ? "bell.badge" : "bell")
                if hub.unreadCount > 0 {
                    Text(hub.unreadCount > 99 ? "99+" : "\(hub.unreadCount)")
                        .font(.system(size: 8, weight: .bold)).foregroundStyle(.white)
                        .padding(.horizontal, 3).padding(.vertical, 1)
                        .background(Palette.current(scheme).color(for: max(hub.highestUnreadSeverity, .info)), in: Capsule())
                        .offset(x: 8, y: -6)
                }
            }
        }
        .help(hub.unreadCount > 0
              ? L.s("shell.notif.helpUnread", "Notifications: {0} unread", hub.unreadCount)
              : L.s("shell.toolbar.notifications", "Notifications"))
        .popover(isPresented: $open, arrowEdge: .bottom) {
            NotificationsPopover(close: { open = false })
        }
    }
}

struct NotificationsPopover: View {
    @ObservedObject private var hub = NotificationHub.shared
    @ObservedObject private var store = SettingsStore.shared
    @Environment(\.colorScheme) private var scheme
    var close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(L.s("shell.toolbar.notifications", "Notifications")).font(.headline)
                Spacer()
                if hub.unreadCount > 0 {
                    Button(L.s("shell.notif.markRead", "Mark all read")) { hub.markAllRead() }.buttonStyle(.accentLink)
                }
                if !hub.items.isEmpty {
                    Button(L.s("shell.notif.clear", "Clear")) { hub.clear() }.buttonStyle(.accentLink)
                }
            }
            .padding(12)
            Divider()
            if !store.settings.notificationsEnabled {
                Text(L.s("shell.notif.off", "Notifications are switched off in Settings > Alerts. Warnings still appear on the pages."))
                    .font(.caption).foregroundStyle(.secondary).padding(12)
            }
            if hub.items.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "bell.slash").font(.title2).foregroundStyle(.secondary)
                    Text(L.s("shell.notif.empty", "No notifications. Mac Checkup tells you here when something needs attention."))
                        .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity).padding(24)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(hub.items) { n in
                            row(n)
                            Divider()
                        }
                    }
                }
                .frame(maxHeight: 420)
            }
            Divider()
            HStack {
                Button(L.s("shell.notif.settings", "Alert settings…")) {
                    close(); AppRouter.shared.navigate(to: .settings, target: "alerts")
                }
                .buttonStyle(.accentLink)
                Spacer()
            }
            .padding(10)
        }
        .frame(width: 380)
        .onDisappear { if hub.unreadCount > 0 { hub.markAllRead() } }
    }

    private func row(_ n: AppNotification) -> some View {
        let p = Palette.current(scheme)
        return HStack(alignment: .top, spacing: 10) {
            StatusDot(n.severity == .notTested ? .info : n.severity, size: 9).padding(.top, 4)
            VStack(alignment: .leading, spacing: 2) {
                Text(n.title).font(.callout.weight(n.read ? .regular : .semibold))
                if !n.body.isEmpty { Text(n.body).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                Text(Format.date(n.date, time: true)).font(.caption2).foregroundStyle(p.muted)
            }
            Spacer(minLength: 4)
            Button { hub.dismiss(n.id) } label: { Image(systemName: "xmark").font(.caption2) }
                .buttonStyle(.borderless).help(L.s("shell.notif.dismiss", "Remove"))
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .contentShape(Rectangle())
        .onTapGesture {
            if let raw = n.page, let page = PageID(rawValue: raw) {
                close(); AppRouter.shared.navigate(to: page)
            }
        }
    }
}
