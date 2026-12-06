import SwiftUI
import AppKit
import CheckupCore

/// Window screenshot: renders only Mac Checkup's own window from its view hierarchy (no Screen Recording
/// permission needed; windows on top never appear), saves a PNG in Screenshots and copies it to the clipboard.
enum WindowScreenshot {
    static func fileName(date: Date = Date()) -> String { "MacCheckup_\(AppPaths.fileStamp(date, seconds: true)).png" }

    /// Renders a window's frame view (title bar and toolbar included) onto an opaque background.
    @MainActor
    static func capture(_ window: NSWindow) -> NSBitmapImageRep? {
        guard let content = window.contentView else { return nil }
        let view = content.superview ?? content
        let bounds = view.bounds
        guard bounds.width > 0, bounds.height > 0, let rep = view.bitmapImageRepForCachingDisplay(in: bounds) else { return nil }
        view.cacheDisplay(in: bounds, to: rep)
        // Paint the window background first so translucent areas are not transparent in the PNG.
        guard let out = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: rep.pixelsWide, pixelsHigh: rep.pixelsHigh,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return rep }
        out.size = rep.size
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        guard let ctx = NSGraphicsContext(bitmapImageRep: out) else { return rep }
        NSGraphicsContext.current = ctx
        window.effectiveAppearance.performAsCurrentDrawingAppearance {
            NSColor.windowBackgroundColor.setFill()
            NSRect(origin: .zero, size: rep.size).fill()
        }
        rep.draw(in: NSRect(origin: .zero, size: rep.size))
        ctx.flushGraphics()
        return out
    }

    /// Captures, saves and copies. Returns the saved file.
    @MainActor
    static func take(window: NSWindow?) -> Result<URL, Error> {
        guard let window = window ?? MainWindowBridge.shared.window ?? NSApp.keyWindow,
              let rep = capture(window), let png = rep.representation(using: .png, properties: [:]) else {
            return .failure(NSError(domain: "MacCheckup", code: 1, userInfo: [NSLocalizedDescriptionKey: L.s("shell.shot.failed", "The window could not be captured.")]))
        }
        let url = AppPaths.screenshots.appendingPathComponent(fileName())
        do {
            try png.write(to: url, options: .atomic)
        } catch { return .failure(error) }
        let image = NSImage(size: rep.size)
        image.addRepresentation(rep)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([image])
        let s = SettingsStore.shared.settings
        if s.animations, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { flash(window) }
        if s.sounds { ShellSounds.play(.screenshot) }
        AppLog.info("screenshot saved: \(url.lastPathComponent)")
        return .success(url)
    }

    /// Short white flash over the window content.
    @MainActor
    static func flash(_ window: NSWindow) {
        guard let content = window.contentView else { return }
        let v = NSView(frame: content.bounds)
        v.wantsLayer = true
        v.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.65).cgColor
        v.autoresizingMask = [.width, .height]
        content.addSubview(v)
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.35
            v.animator().alphaValue = 0
        }, completionHandler: { v.removeFromSuperview() })
    }
}

/// Toolbar item "screenshot".
public struct ScreenshotToolbarButton: View {
    @Environment(\.openWindow) private var openWindow
    @ObservedObject private var toast = ShellToast.shared
    public init() {}

    public var body: some View {
        Button {
            switch WindowScreenshot.take(window: MainWindowBridge.shared.window) {
            case .success(let url): toast.show(L.s("shell.shot.saved", "Screenshot saved and copied"), reveal: url)
            case .failure(let e): toast.show(e.localizedDescription, reveal: nil)
            }
        } label: { Image(systemName: "camera") }
        .help(L.s("shell.toolbar.screenshotHelp", "Screenshot of this window (saved and copied to the clipboard)"))
        .contextMenu {
            Button(L.s("shell.shot.openFolder", "Open screenshots folder")) { NSWorkspace.shared.open(AppPaths.screenshots) }
        }
        .popover(isPresented: Binding(get: { toast.message != nil && toast.anchor == .screenshot }, set: { if !$0 { toast.dismiss() } })) {
            ToastContent()
        }
        .background(WindowAccessor { w in
            MainWindowBridge.shared.attach(w)
            MainWindowBridge.shared.reopen = { openWindow(id: "main") }
        })
    }
}

/// Finds the NSWindow that hosts a SwiftUI view.
struct WindowAccessor: NSViewRepresentable {
    var onWindow: (NSWindow) -> Void
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        DispatchQueue.main.async { if let w = v.window { onWindow(w) } }
        return v
    }
    func updateNSView(_ v: NSView, context: Context) {
        DispatchQueue.main.async { if let w = v.window { onWindow(w) } }
    }
}

/// Small transient message under a toolbar button ("Saved · Show in Finder").
final class ShellToast: ObservableObject {
    static let shared = ShellToast()
    enum Anchor { case screenshot }
    @Published private(set) var message: String?
    @Published private(set) var revealURL: URL?
    private(set) var anchor: Anchor = .screenshot
    private var hideWork: DispatchWorkItem?

    func show(_ text: String, reveal: URL?, anchor: Anchor = .screenshot) {
        self.anchor = anchor
        message = text; revealURL = reveal
        hideWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.dismiss() }
        hideWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: w)
    }

    func dismiss() { message = nil; revealURL = nil }
}

struct ToastContent: View {
    @ObservedObject private var toast = ShellToast.shared
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "checkmark.circle").foregroundStyle(.secondary)
            Text(toast.message ?? "").font(.callout)
            if let url = toast.revealURL {
                Button(L.s("shell.common.showInFinder", "Show in Finder")) {
                    NSWorkspace.shared.activateFileViewerSelecting([url]); toast.dismiss()
                }
                .buttonStyle(.accentLink)
            }
        }
        .padding(12)
    }
}

/// Quiet system sounds used when Settings > Appearance > Sounds is on.
enum ShellSounds {
    enum Event { case screenshot, testFinished, alert }
    static func play(_ e: Event) {
        guard SettingsStore.shared.settings.sounds else { return }
        let name: String = switch e { case .screenshot: "Pop"; case .testFinished: "Glass"; case .alert: "Tink" }
        guard let s = NSSound(named: NSSound.Name(name)) else { return }
        s.volume = 0.35
        s.play()
    }
}
