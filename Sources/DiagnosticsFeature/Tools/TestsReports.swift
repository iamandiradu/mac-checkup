import SwiftUI
import AppKit
import CheckupCore

/// "Tests & reports": launchers for tests owned by other areas, the Apple Diagnostics guide and the USB monitor.
struct TestsReportsCard: View {
    @State private var showGuide = false
    @State private var showUsb = false

    var body: some View {
        SectionCard(L.s("diag.tests.title", "Tests & reports"), subtitle: L.s("diag.tests.subtitle", "Hardware checks and reports")) {
            VStack(alignment: .leading, spacing: 10) {
                ToolRow(title: L.s("diag.tests.appleDiag", "Apple Diagnostics"),
                        detail: L.s("diag.tests.appleDiag.x", "Apple's own hardware test runs before macOS starts. It cannot be scheduled from an app on Apple silicon; the guide shows the key steps."),
                        button: L.s("diag.tests.guide", "Show the steps")) { showGuide = true }
                ToolRow(title: L.s("diag.tests.memory", "Memory test"),
                        detail: L.s("diag.tests.memory.x", "Tests the memory while macOS runs, as an alternative to Apple Diagnostics."),
                        button: L.s("diag.tests.open", "Open")) { AppRouter.shared.navigate(to: .memory, target: "test") }
                if MachineInfo.current.hasBattery {
                    ToolRow(title: L.s("diag.tests.battery", "Battery report"),
                            detail: L.s("diag.tests.battery.x", "Wear, capacity and use over the last days."),
                            button: L.s("diag.tests.open", "Open")) { AppRouter.shared.navigate(to: .power, target: "battery") }
                }
                ToolRow(title: L.s("diag.tests.usb", "USB monitor"),
                        detail: L.s("diag.tests.usb.x", "Devices that drop out: lists every connect and disconnect while it is open."),
                        button: L.s("diag.tests.open", "Open")) { showUsb = true }
                ToolRow(title: L.s("diag.tests.stress", "Stress test"),
                        detail: L.s("diag.tests.stress.x", "Loads the processor and graphics and watches temperatures and clock speeds."),
                        button: L.s("diag.tests.open", "Open")) { AppRouter.shared.navigate(to: .thermal, target: "stress") }
                ToolRow(title: L.s("diag.tests.disk", "Disk tests"),
                        detail: L.s("diag.tests.disk.x", "Disk health, self-tests and surface scan."),
                        button: L.s("diag.tests.open", "Open")) { AppRouter.shared.navigate(to: .storage, target: "tests") }
                ToolRow(title: L.s("diag.tests.health", "Health check"),
                        detail: L.s("diag.tests.health.x", "Runs every check of the app and lists problems first."),
                        button: L.s("diag.tests.open", "Open")) { AppRouter.shared.openWindow(id: "health-check") }
            }
        }
        .sheet(isPresented: $showGuide) { AppleDiagnosticsGuide { showGuide = false } }
        .sheet(isPresented: $showUsb) { UsbMonitorSheet { showUsb = false } }
    }
}

struct AppleDiagnosticsGuide: View {
    var close: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L.s("diag.tests.appleDiag", "Apple Diagnostics")).font(.title2.weight(.semibold))
            Text(L.s("diag.tests.guide.intro", "Apple Diagnostics checks memory, the logic board, battery, sensors and other parts. It takes a few minutes and changes nothing."))
                .font(.callout).fixedSize(horizontal: false, vertical: true)
            NumberedSteps(steps: [
                L.s("diag.tests.guide.1", "Disconnect all accessories except keyboard, mouse, display and power."),
                L.s("diag.tests.guide.2", "Shut down the Mac from the Apple menu."),
                L.s("diag.tests.guide.3", "Press and hold the power button. Keep holding until 'Loading startup options' appears."),
                L.s("diag.tests.guide.4", "Release the button, then press and hold Command (⌘) and D."),
                L.s("diag.tests.guide.5", "Follow the instructions on screen. Note any reference code (for example ADP000 means no issues found)."),
            ])
            Text(L.s("diag.tests.guide.after", "To leave, choose Restart or Shut Down. A reference code other than ADP000 is worth showing to Apple or a service provider."))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(L.s("diag.tests.guide.web", "Apple's instructions")) {
                    if let u = URL(string: "https://support.apple.com/102550") { NSWorkspace.shared.open(u) }
                }
                Spacer()
                Button(L.s("diag.close", "Close")) { close() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20).frame(width: 520)
    }
}

/// Standard tool row: title, explanation and one button.
struct ToolRow: View {
    var title: String
    var detail: String
    var button: String?
    var chips: [String] = []
    var disabled = false
    var action: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(title).font(.callout.weight(.semibold))
                    ForEach(chips, id: \.self) { Chip(text: $0, severity: nil) }
                }
                Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if let b = button { Button(b, action: action).disabled(disabled) }
        }
    }
}
