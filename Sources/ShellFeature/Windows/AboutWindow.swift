import SwiftUI
import AppKit
import CheckupCore

/// Update-check state shared by About and Settings.
final class UpdateModel: ObservableObject {
    static let shared = UpdateModel()
    @Published var checking = false
    @Published var result: UpdateResult?

    @MainActor
    func check() {
        guard !checking else { return }
        checking = true
        Task {
            let r = await UpdateCheck.check()
            await MainActor.run {
                self.result = r
                self.checking = false
                AppLog.info("update check: \(r)")
            }
        }
    }
}

struct UpdateStatusLine: View {
    @ObservedObject private var model = UpdateModel.shared
    var body: some View {
        if model.checking {
            HStack(spacing: 6) { ProgressView().controlSize(.mini); Text(L.s("shell.update.checking", "Checking…")) }
        } else if let r = model.result {
            switch r {
            case .notConfigured:
                Text(L.s("shell.update.notConfigured", "Update check is not configured for this build."))
                    .foregroundStyle(.secondary)
            case .upToDate(let v):
                Label(L.s("shell.update.latest", "You're running the latest version ({0}).", v), systemImage: "checkmark.circle")
            case .available(let rel):
                VStack(alignment: .leading, spacing: 4) {
                    Label(L.s("shell.update.availableShort", "Version {0} is available (this one is {1}).", rel.tag, AppVersion.version), systemImage: "arrow.down.circle")
                    if !rel.notes.isEmpty {
                        Text(rel.notes).font(.caption).foregroundStyle(.secondary).lineLimit(6)
                    }
                    if let url = URL(string: rel.url), !rel.url.isEmpty {
                        Button(L.s("shell.update.openPage", "Open the release page")) { NSWorkspace.shared.open(url) }
                            .buttonStyle(.accentLink)
                    }
                }
            case .failed(let msg):
                Label(L.s("shell.update.failed", "Update check failed: {0}", msg), systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// Vector logo: a rounded chip outline whose segments light up in turn, with a pulse line across it.
/// Static when animations are off.
struct AppLogo: View {
    var size: CGFloat = 72
    var animated: Bool = true
    @State private var phase: Double = 0

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !animated)) { tl in
            let t = animated ? tl.date.timeIntervalSinceReferenceDate : 0
            Canvas { ctx, sz in
                let s = min(sz.width, sz.height)
                let rect = CGRect(x: s * 0.12, y: s * 0.12, width: s * 0.76, height: s * 0.76)
                let body = Path(roundedRect: rect, cornerRadius: s * 0.16)
                ctx.fill(body, with: .color(Color.accentColor.opacity(0.14)))
                ctx.stroke(body, with: .color(Color.accentColor), lineWidth: s * 0.05)
                // Pins: 3 per side, lit in sequence.
                let lit = animated ? Int(t * 4) % 12 : -1
                for i in 0..<12 {
                    let side = i / 3, k = CGFloat(i % 3)
                    let off = rect.minX + rect.width * (0.25 + 0.25 * k)
                    var p = Path()
                    switch side {
                    case 0: p.move(to: CGPoint(x: off, y: rect.minY)); p.addLine(to: CGPoint(x: off, y: s * 0.02))
                    case 1: p.move(to: CGPoint(x: rect.maxX, y: off)); p.addLine(to: CGPoint(x: s * 0.98, y: off))
                    case 2: p.move(to: CGPoint(x: off, y: rect.maxY)); p.addLine(to: CGPoint(x: off, y: s * 0.98))
                    default: p.move(to: CGPoint(x: rect.minX, y: off)); p.addLine(to: CGPoint(x: s * 0.02, y: off))
                    }
                    ctx.stroke(p, with: .color(Color.accentColor.opacity(i == lit ? 1 : 0.45)), style: StrokeStyle(lineWidth: s * 0.045, lineCap: .round))
                }
                // Pulse line.
                var pulse = Path()
                let y = rect.midY, x0 = rect.minX + s * 0.08, x1 = rect.maxX - s * 0.08, w = x1 - x0
                pulse.move(to: CGPoint(x: x0, y: y))
                pulse.addLine(to: CGPoint(x: x0 + w * 0.30, y: y))
                pulse.addLine(to: CGPoint(x: x0 + w * 0.40, y: y - s * 0.16))
                pulse.addLine(to: CGPoint(x: x0 + w * 0.52, y: y + s * 0.14))
                pulse.addLine(to: CGPoint(x: x0 + w * 0.62, y: y))
                pulse.addLine(to: CGPoint(x: x1, y: y))
                let glow = animated ? 0.6 + 0.4 * sin(t * 3) : 1
                ctx.stroke(pulse, with: .color(Color.accentColor.opacity(glow)), style: StrokeStyle(lineWidth: s * 0.05, lineCap: .round, lineJoin: .round))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Auxiliary window "about".
public struct AboutWindow: View {
    let value: String?
    @ObservedObject private var store = SettingsStore.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    public init(value: String? = nil) { self.value = value }

    public var body: some View {
        VStack(spacing: 14) {
            AppLogo(size: 84, animated: store.settings.animations && !reduceMotion)
                .onTapGesture(count: 3) { AppRouter.shared.openWindow(id: "developer") }
                .simultaneousGesture(TapGesture().modifiers(.option).onEnded { AppRouter.shared.openWindow(id: "developer") })
            VStack(spacing: 4) {
                Text(AppPaths.appName).font(.title.weight(.semibold))
                Text(L.s("shell.about.tagline", "Mac monitoring & diagnostics")).foregroundStyle(.secondary)
            }
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                GridRow { label(L.s("shell.about.version", "Version")); Text(AppVersion.version).textSelection(.enabled) }
                GridRow { label(L.s("shell.about.build", "Build")); Text(AppVersion.isBundled ? AppVersion.build : "\(AppVersion.build) dev") }
                if let d = AppVersion.buildDate { GridRow { label(L.s("shell.about.builtOn", "Built on")); Text(d) } }
                GridRow { label(L.s("shell.about.platform", "Platform")); Text(L.s("shell.about.platformValue", "macOS · Apple silicon")) }
                GridRow {
                    label(L.s("shell.about.license", "License"))
                    Text(L.s("shell.about.licenseValue", "GPL-3.0 · Free and open source"))
                }
                if AppPaths.isPortable { GridRow { label(L.s("shell.about.mode", "Mode")); Text(L.s("shell.data.portableTag", "Portable")) } }
            }
            .font(.callout)
            Text(L.s("shell.about.origin", "Mac Checkup carries the ideas and features of SMD Win, the open-source Windows diagnostics tool by Paul Chirila, over to the Mac."))
                .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 420)
            HStack(spacing: 10) {
                Button(L.s("shell.update.check", "Check for updates")) { UpdateModel.shared.check() }
                    .help(L.s("shell.update.hint", "Asks GitHub whether a newer version exists. Nothing is downloaded by itself."))
                Button(L.s("shell.app.features", "Features")) { AppRouter.shared.openWindow(id: "features") }
                Button(L.s("shell.app.licenses", "Licenses")) { AppRouter.shared.openWindow(id: "licenses") }
                if UpdateCheck.isConfigured(UpdateCheck.repository), let url = URL(string: "https://github.com/\(UpdateCheck.repository)") {
                    Button("GitHub") { NSWorkspace.shared.open(url) }
                }
            }
            UpdateStatusLine().font(.caption).frame(maxWidth: 420)
        }
        .padding(28)
        .frame(minWidth: 480, minHeight: 440)
        .onExitCommand { NSApp.keyWindow?.close() }
    }

    private func label(_ s: String) -> some View { Text(s).foregroundStyle(.secondary) }
}
