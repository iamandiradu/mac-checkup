import SwiftUI
import Combine
import CheckupCore

/// Keep awake: a power assertion held by Mac Checkup. The energy settings are not touched.
@MainActor
final class KeepAwakeController: ObservableObject {
    static let shared = KeepAwakeController()

    enum Mode: Equatable { case off, until(Date), whileTest(started: Bool), indefinitely }

    @Published private(set) var mode: Mode = .off
    @Published var keepDisplayOn = false
    private var assertion = KeepAwake(reason: "Mac Checkup: Keep awake")
    private var timer: Timer?
    private var testWatch: AnyCancellable?
    private var testDeadline: Date?

    var isOn: Bool { mode != .off }

    func start(hours: Double) { begin(.until(Date().addingTimeInterval(hours * 3600))) }
    func startWhileTest() { testDeadline = Date().addingTimeInterval(120); begin(.whileTest(started: !AppRouter.shared.runningTests.isEmpty)) }
    func startIndefinitely() { begin(.indefinitely) }

    private func begin(_ m: Mode) {
        assertion.end()
        assertion = KeepAwake(reason: "Mac Checkup: Keep awake")
        assertion.begin(display: keepDisplayOn)
        guard assertion.isActive else { mode = .off; return }
        mode = m
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        if case .whileTest = m {
            testWatch = AppRouter.shared.$runningTests.receive(on: RunLoop.main).sink { [weak self] running in
                MainActor.assumeIsolated { self?.testsChanged(running) }
            }
        }
        ActivityLog.shared.add(tool: L.s("power.awake.title", "Keep awake"), note: stateText, kind: .info)
    }

    /// Re-applies the display option to a running assertion.
    func setKeepDisplay(_ on: Bool) {
        keepDisplayOn = on
        let m = mode
        if m != .off { begin(m) }
    }

    func stop() {
        assertion.end()
        timer?.invalidate(); timer = nil
        testWatch = nil
        mode = .off
    }

    private func testsChanged(_ running: Set<PageID>) {
        guard case .whileTest(let started) = mode else { return }
        if !running.isEmpty && !started { mode = .whileTest(started: true) }
        if running.isEmpty && started { stop() }
    }

    private func tick() {
        switch mode {
        case .until(let d) where Date() >= d: stop()
        case .whileTest(false) where Date() >= (testDeadline ?? .distantFuture): stop()   // no test started within 2 minutes
        default: break
        }
    }

    var stateText: String {
        switch mode {
        case .off: return L.s("power.awake.off", "Off")
        case .until(let d):
            let f = DateFormatter(); f.locale = LanguageStore.shared.locale; f.timeStyle = .short
            return L.s("power.awake.until", "On until {0}", f.string(from: d))
        case .whileTest: return L.s("power.awake.whileTest", "On while a test runs")
        case .indefinitely: return L.s("power.awake.on", "On until turned off")
        }
    }
}

/// Header menu "Keep awake" (SMD Win: 1 hour / 2 hours / While a test runs / Until turned off).
struct KeepAwakeMenu: View {
    @ObservedObject private var ctl = KeepAwakeController.shared

    var body: some View {
        Menu {
            Button(L.s("power.awake.1h", "1 hour")) { ctl.start(hours: 1) }
            Button(L.s("power.awake.2h", "2 hours")) { ctl.start(hours: 2) }
            Button(L.s("power.awake.test", "While a test runs")) { ctl.startWhileTest() }
            Button(L.s("power.awake.forever", "Until turned off")) { ctl.startIndefinitely() }
            Divider()
            Toggle(L.s("power.awake.display", "Keep the display on too"), isOn: Binding(get: { ctl.keepDisplayOn }, set: { ctl.setKeepDisplay($0) }))
            if ctl.isOn { Button(L.s("power.awake.turnOff", "Turn off")) { ctl.stop() } }
        } label: {
            Label(ctl.isOn ? ctl.stateText : L.s("power.awake.title", "Keep awake"), systemImage: ctl.isOn ? "cup.and.saucer.fill" : "cup.and.saucer")
        }
        .fixedSize()
        .help(L.s("power.awake.help", "Stops the Mac from going to sleep on its own. Closing the lid of a notebook still puts it to sleep. Energy settings are not changed."))
    }
}

struct KeepAwakeCard: View {
    @ObservedObject private var ctl = KeepAwakeController.shared
    var body: some View {
        SectionCard(L.s("power.awake.title", "Keep awake"), subtitle: ctl.stateText, accessory: { KeepAwakeMenu() }) {
            Text(L.s("power.awake.text", "Mac Checkup holds a request that stops idle sleep. It ends by itself after the chosen time or test, and when Mac Checkup quits. Closing the lid still puts a notebook to sleep."))
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}
