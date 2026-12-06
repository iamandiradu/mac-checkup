import Foundation
import AppKit
import Combine
import UserNotifications
import CheckupCore

/// Long-lived shell services started from `ShellModule.onLaunch`.
final class ShellRuntime {
    static let shared = ShellRuntime()

    let menuBar = MenuBarController()
    let widget = FloatingWidgetController()
    private var cancellables: Set<AnyCancellable> = []
    private var keyMonitor: Any?
    private var seenNotificationIDs: Set<UUID> = []
    private(set) var launched = false

    @MainActor
    func launch() {
        guard !launched else { return }
        launched = true
        MainWindowBridge.shared.installCloseObserver()
        SensorLogger.shared.observe()
        SensorSharing.shared.observe()
        StallWatchdog.shared.start()
        BackgroundCost.shared.start()
        syncAll()

        // Re-sync menu-bar items and the widget when any setting changes (cheap, signature-checked).
        SettingsStore.shared.$settings.removeDuplicates().debounce(for: .milliseconds(150), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.syncAll() } }
            .store(in: &cancellables)

        // Quiet sound when a test finishes (alerts play their own sound in the hub).
        seenNotificationIDs = Set(NotificationHub.shared.items.map(\.id))
        NotificationHub.shared.$items.receive(on: DispatchQueue.main).sink { [weak self] items in
            guard let self else { return }
            let new = items.filter { !self.seenNotificationIDs.contains($0.id) }
            self.seenNotificationIDs.formUnion(new.map(\.id))
            // Per-kind switches: keep switched-off kinds out of the in-app list and withdraw the macOS banner
            // that the hub already handed to Notification Center (its identifier is the notification id).
            let muted = new.filter { AlertKindSwitch.isMuted($0.kind, isOn: { ShellPrefs.alertSpec($0).value }) }
            for n in muted { NotificationHub.shared.dismiss(n.id) }
            AlertKindSwitch.withdrawSystemNotifications(muted.map(\.id.uuidString))
            let shown = new.filter { n in !muted.contains { $0.id == n.id } }
            if shown.contains(where: { $0.kind == .testFinished }) { ShellSounds.play(.testFinished) }
        }.store(in: &cancellables)

        // F5 refreshes the visible page (Cmd-R is provided by the app menu).
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 96, event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
                AppRouter.shared.requestRefresh()
                return nil
            }
            return event
        }

        StartupNotices.shared.begin()
        scheduleAutoUpdateCheck()
    }

    @MainActor
    func terminate() {
        SensorLogger.shared.flush()
        SensorLogger.shared.stop()
        SensorSharing.shared.stop()
        BackgroundCost.shared.stop()
        menuBar.removeAll()
        widget.close()
        SettingsStore.shared.flush()
    }

    @MainActor
    func syncAll() {
        menuBar.sync()
        widget.sync()
        SensorLogger.shared.reevaluate()
    }

    @MainActor
    private func scheduleAutoUpdateCheck() {
        guard UpdateCheck.isDue(autoOn: ShellPrefs.autoUpdateCheck.value, last: ShellPrefs.lastUpdateCheck.value, now: Date()),
              UpdateCheck.isConfigured(UpdateCheck.repository) else { return }
        Task {
            try? await Task.sleep(nanoseconds: 20_000_000_000)
            let result = await UpdateCheck.check()
            await MainActor.run {
                UpdateModel.shared.result = result
                if case .available(let r) = result {
                    NotificationHub.shared.post(AppNotification(kind: .general, severity: .info,
                        title: L.s("shell.update.availableTitle", "Update available"),
                        body: L.s("shell.update.availableShort", "Version {0} is available (this one is {1}).", r.tag, AppVersion.version)))
                }
            }
        }
    }
}

/// Logs main-thread stalls longer than 250 ms (background timer pinging the main queue).
final class StallWatchdog {
    static let shared = StallWatchdog()
    static let threshold: TimeInterval = 0.25
    private var timer: DispatchSourceTimer?
    private let queue = DispatchQueue(label: "maccheckup.shell.watchdog", qos: .utility)
    private var pending = false
    private var sentAt = Date()
    private var reported = false
    private(set) var stallCount = 0
    private(set) var longest: TimeInterval = 0

    func start() {
        guard timer == nil else { return }
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 5, repeating: 1, leeway: .milliseconds(200))
        t.setEventHandler { [weak self] in self?.check() }
        t.resume()
        timer = t
    }

    private func check() {
        let now = Date()
        if pending {
            let waited = now.timeIntervalSince(sentAt)
            if waited > StallWatchdog.threshold, !reported {
                reported = true
                stallCount += 1
                longest = max(longest, waited)
                AppLog.warning("main thread stalled for at least \(Int(waited * 1000)) ms")
            }
            return
        }
        pending = true; reported = false; sentAt = now
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.queue.async { self.pending = false }
        }
    }
}

/// Measures how much CPU Mac Checkup used while its window was hidden, for the Background monitoring row
/// ("last background period: 0.4 % CPU").
final class BackgroundCost {
    static let shared = BackgroundCost()
    private var observer: NSObjectProtocol?
    private var hiddenSince: (wall: Date, cpu: Double)?

    func start() {
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(forName: NSApplication.didChangeOcclusionStateNotification, object: nil, queue: .main) { [weak self] _ in
            self?.occlusionChanged(visible: NSApp.occlusionState.contains(.visible))
        }
    }

    func stop() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
    }

    private func occlusionChanged(visible: Bool) {
        if !visible {
            if hiddenSince == nil { hiddenSince = (Date(), BackgroundCost.processCPUSeconds()) }
        } else if let start = hiddenSince {
            hiddenSince = nil
            if let pct = BackgroundCost.percent(cpuSeconds: BackgroundCost.processCPUSeconds() - start.cpu, wallSeconds: Date().timeIntervalSince(start.wall)) {
                ShellPrefs.backgroundCost.set(pct)
            }
        }
    }

    /// Pure: CPU % of one core over a period; nil for periods under a minute (too short to be meaningful).
    static func percent(cpuSeconds: Double, wallSeconds: Double) -> Double? {
        guard wallSeconds >= 60, cpuSeconds >= 0 else { return nil }
        return cpuSeconds / wallSeconds * 100
    }

    static func processCPUSeconds() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        func s(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1_000_000 }
        return s(usage.ru_utime) + s(usage.ru_stime)
    }
}

/// Per-kind alert switches (Settings > Alerts > Which alerts). The core hub delivers every alert that passes
/// the master switch; this module removes switched-off kinds from the bell list and withdraws their macOS
/// notification right after delivery.
enum AlertKindSwitch {
    /// Pure: true when the kind is switchable and switched off.
    static func isMuted(_ kind: AlertKind, isOn: (AlertKind) -> Bool) -> Bool {
        ShellPrefs.switchableAlertKinds.contains(kind) && !isOn(kind)
    }

    /// Removes pending and delivered macOS notifications. The hub adds them asynchronously, so the removal
    /// is repeated once shortly after. Only from the bundled app (UNUserNotificationCenter needs a bundle).
    static func withdrawSystemNotifications(_ ids: [String]) {
        guard !ids.isEmpty, AppVersion.isBundled else { return }
        let remove = {
            let center = UNUserNotificationCenter.current()
            center.removePendingNotificationRequests(withIdentifiers: ids)
            center.removeDeliveredNotifications(withIdentifiers: ids)
        }
        remove()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: remove)
    }
}
