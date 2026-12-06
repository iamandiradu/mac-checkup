import Foundation
import Combine
import CheckupCore

public enum PowerAction: String, Codable, CaseIterable, Sendable {
    case shutDown, restart, sleep
    var label: String {
        switch self {
        case .shutDown: return L.s("diag.timer.shutDown", "Shut down")
        case .restart: return L.s("diag.timer.restart", "Restart")
        case .sleep: return L.s("diag.timer.sleep", "Sleep")
        }
    }
}

/// Facade used by the page and the launch hook.
public enum ShutdownTimer {
    public static let presets: [Int] = [15, 30, 45, 60, 90, 120, 240]
    public static let warningLead: TimeInterval = 60

    @MainActor public static func schedule(_ action: PowerAction, after: TimeInterval) { ShutdownTimerStore.shared.start(action, after: after, force: false) }
    @MainActor public static func cancel() { ShutdownTimerStore.shared.cancel(reason: nil) }
    public static var pending: (action: PowerAction, at: Date)? {
        guard let p = ShutdownTimerStore.shared.plan else { return nil }
        return (p.action, p.fireDate)
    }

    // Pure helpers (unit-tested)

    public static func fireDate(now: Date, minutes: Int) -> Date { now.addingTimeInterval(TimeInterval(max(1, minutes)) * 60) }

    /// Remaining whole seconds, never negative.
    public static func remaining(until fire: Date, now: Date) -> Int { max(0, Int(fire.timeIntervalSince(now).rounded(.up))) }

    /// Countdown colour: normal, attention under 10 min, critical under 3 min.
    public static func severity(remaining: Int) -> Severity { remaining < 180 ? .critical : remaining < 600 ? .warning : .info }

    /// A persisted plan is restored only while still in the future (with the warning lead still possible).
    public static func shouldRestore(_ plan: ShutdownPlan, now: Date) -> Bool { plan.fireDate > now.addingTimeInterval(5) }

    /// Forced shut down minutes for `/sbin/shutdown -h +N` (rounded up, at least 1).
    public static func shutdownMinutes(until fire: Date, now: Date) -> Int { max(1, Int((fire.timeIntervalSince(now) / 60).rounded(.up))) }

    static func appleScript(for action: PowerAction) -> String {
        switch action {
        case .shutDown: return "tell application \"System Events\" to shut down"
        case .restart: return "tell application \"System Events\" to restart"
        case .sleep: return "tell application \"System Events\" to sleep"
        }
    }
}

public struct ShutdownPlan: Codable, Equatable, Sendable {
    public var action: PowerAction
    public var fireDate: Date
    public var force: Bool
}

/// Keeps the timer alive across navigation; persisted so a relaunch restores it.
public final class ShutdownTimerStore: ObservableObject {
    public static let shared = ShutdownTimerStore()
    static let settingsKey = "diagnostics-tools.shutdownTimer"

    @Published public private(set) var plan: ShutdownPlan?
    @Published public private(set) var remaining = 0
    private var timer: AnyCancellable?
    private var warned = false
    private let keepAwake = KeepAwake(reason: "Mac Checkup shutdown timer")

    @MainActor
    public func start(_ action: PowerAction, after: TimeInterval, force: Bool) {
        let p = ShutdownPlan(action: action, fireDate: Date().addingTimeInterval(after), force: force)
        if force && action != .sleep {
            let mins = ShutdownTimer.shutdownMinutes(until: p.fireDate, now: Date())
            let flag = action == .restart ? "-r" : "-h"
            Task {
                let r = await CommandRunner.runAdmin(script: CommandRunner.shellCommand("/sbin/shutdown", [flag, "+\(mins)"]),
                                                     prompt: L.s("diag.timer.adminPrompt", "Mac Checkup wants to schedule a forced shut down."))
                await MainActor.run {
                    if r.ok { self.activate(p) } else if !r.cancelledByUser {
                        Confirm.inform(title: L.s("diag.timer.failed", "The timer could not be started."), message: r.stderr)
                    }
                }
            }
            return
        }
        activate(p)
    }

    @MainActor
    private func activate(_ p: ShutdownPlan) {
        plan = p
        warned = false
        SettingsStore.shared.setValue(Self.settingsKey, p)
        keepAwake.begin()
        ActivityLog.shared.add(tool: L.s("diag.timer.tool", "Shutdown timer"),
                               note: L.s("diag.timer.started", "{0} at {1}", p.action.label, Format.date(p.fireDate, time: true)), kind: .info)
        startTicking()
    }

    @MainActor
    public func cancel(reason: String?) {
        guard let p = plan else { return }
        timer?.cancel(); timer = nil
        plan = nil; remaining = 0
        SettingsStore.shared.setValue(Self.settingsKey, Optional<ShutdownPlan>.none)
        keepAwake.end()
        if p.force { Task { _ = await CommandRunner.runAdmin(script: "/usr/bin/killall shutdown") } }
        ActivityLog.shared.add(tool: L.s("diag.timer.tool", "Shutdown timer"), note: reason ?? L.s("diag.timer.cancelled", "Cancelled"), kind: .info)
    }

    /// Called from onLaunch.
    @MainActor
    func restore() {
        let p: ShutdownPlan? = SettingsStore.shared.value(Self.settingsKey, default: Optional<ShutdownPlan>.none)
        guard let p else { return }
        if ShutdownTimer.shouldRestore(p, now: Date()) {
            plan = p; keepAwake.begin(); startTicking()
        } else {
            SettingsStore.shared.setValue(Self.settingsKey, Optional<ShutdownPlan>.none)
            ActivityLog.shared.add(tool: L.s("diag.timer.tool", "Shutdown timer"), note: L.s("diag.timer.expired", "Timer ended while Mac Checkup was closed; nothing was done"), kind: .info)
        }
    }

    @MainActor
    private func startTicking() {
        timer?.cancel()
        tick()
        timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect().sink { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    @MainActor
    private func tick() {
        guard let p = plan else { return }
        remaining = ShutdownTimer.remaining(until: p.fireDate, now: Date())
        if remaining <= Int(ShutdownTimer.warningLead) && !warned {
            warned = true
            _ = NotificationHub.shared.post(AppNotification(kind: .general, severity: .warning,
                                                             title: L.s("diag.timer.warnTitle", "{0} in one minute", p.action.label),
                                                             body: L.s("diag.timer.warnBody", "Save your work. You can still cancel the timer on the Tools page."), page: .tools), force: true)
        }
        if remaining == 0 { fire(p) }
    }

    @MainActor
    private func fire(_ p: ShutdownPlan) {
        timer?.cancel(); timer = nil
        plan = nil
        SettingsStore.shared.setValue(Self.settingsKey, Optional<ShutdownPlan>.none)
        keepAwake.end()
        ActivityLog.shared.add(tool: L.s("diag.timer.tool", "Shutdown timer"), note: p.action.label, kind: .ok)
        if p.force && p.action != .sleep { return } // /sbin/shutdown handles it
        Task {
            if p.action == .sleep {
                _ = await CommandRunner.run("/usr/bin/pmset", ["sleepnow"], timeout: 10)
            } else {
                _ = await CommandRunner.runAppleScript(ShutdownTimer.appleScript(for: p.action), timeout: 120)
            }
        }
    }
}
