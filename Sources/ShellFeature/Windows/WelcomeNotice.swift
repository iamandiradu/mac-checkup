import SwiftUI
import CheckupCore

/// Start-up dialogs shown one at a time: first-start notice, notification permission, then the safe-sensor-mode notice.
final class StartupNotices {
    static let shared = StartupNotices()
    private var step = 0

    @MainActor
    func begin() {
        waitForWindowOpener(attempts: 40)
    }

    @MainActor
    private func waitForWindowOpener(attempts: Int) {
        if AppRouter.shared.windowOpener != nil || attempts <= 0 {
            next()
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { MainActor.assumeIsolated { self.waitForWindowOpener(attempts: attempts - 1) } }
    }

    /// Shows the next pending notice.
    @MainActor
    func next() {
        step += 1
        switch step {
        case 1:
            if !SettingsStore.shared.settings.welcomeShown, AppRouter.shared.windowOpener != nil {
                AppRouter.shared.openWindow(id: "welcome")
            } else {
                next()
            }
        case 2:
            // Ask for notification permission after the welcome notice (bundled app only; the bare binary skips it).
            if SettingsStore.shared.settings.notificationsEnabled { NotificationHub.shared.requestSystemAuthorization() }
            NotificationPermission.shared.refresh()
            next()
        case 3:
            guard SensorStartGuard.previousStartCrashed else { return }
            showSafeModeNotice()
        default:
            break
        }
    }

    @MainActor
    func showSafeModeNotice() {
        AppLog.warning("sensors started in safe mode after a crashed start")
        let retry = Confirm.ask(
            title: L.s("shell.safe.title", "Sensors started in safe mode"),
            message: L.s("shell.safe.message", "The previous start of Mac Checkup stopped while reading the sensors. To be safe, only standard macOS readings are used now: load, memory, disk, network and thermal state. Temperatures, power and fan speeds are not shown."),
            details: [L.s("shell.safe.detail", "\"Try sensors again\" uses every sensor from the next start. If the problem happens again, safe mode returns by itself.")],
            confirmTitle: L.s("shell.safe.retry", "Try sensors again"))
        if retry {
            SensorStartGuard.reset()
            Confirm.inform(title: L.s("shell.safe.retryDoneTitle", "Sensors will be tried again"),
                           message: L.s("shell.safe.retryDone", "Quit and open Mac Checkup again to use every sensor."))
        }
    }
}

/// One-time first-start notice (window id "welcome").
struct WelcomeNoticeView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var finished = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                AppLogo(size: 44, animated: false)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L.s("shell.welcome.title", "Welcome to Mac Checkup")).font(.title2.weight(.semibold))
                    Text(L.s("shell.welcome.subtitle", "Free and open source, provided without any warranty.")).foregroundStyle(.secondary)
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    point("eye", L.s("shell.welcome.what", "Mac Checkup shows what is going on inside your Mac in plain words: temperatures, battery, storage health, memory, network, crashes and background items."))
                    point("hand.raised", L.s("shell.welcome.privacy", "No telemetry. Nothing about you or your Mac is sent anywhere. The network is used only by features you start: network tests (ping, speed test, DNS), \"Search online\" and \"Check for updates\"."))
                    point("arrow.uturn.backward", L.s("shell.welcome.changes", "Every change to your system is explained and confirmed first, and can be undone from Tools > History."))
                    point("flame", L.s("shell.welcome.stress", "Stress tests heat the Mac on purpose and drain the battery. Run them plugged in, and stop them at any time."))
                    point("lock", L.s("shell.welcome.permissions", "Some features ask for optional permissions: Notifications for alerts, Location for the Wi-Fi network name, Full Disk Access for some logs, and your administrator password for a few specific actions. Everything else works without them."))
                }
            }
            HStack {
                Button(L.s("shell.welcome.features", "What Mac Checkup can do")) { AppRouter.shared.openWindow(id: "features") }
                    .buttonStyle(.accentLink)
                Spacer()
                Button(L.s("shell.welcome.ok", "Got it")) { finish(); dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(minWidth: 520, idealWidth: 560, minHeight: 440)
        .onDisappear { finish() }
    }

    private func point(_ symbol: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol).frame(width: 22).foregroundStyle(.tint)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func finish() {
        guard !finished else { return }
        finished = true
        SettingsStore.shared.update { $0.welcomeShown = true }
        AppLog.info("first start: welcome notice shown")
        DispatchQueue.main.async { MainActor.assumeIsolated { StartupNotices.shared.next() } }
    }
}
