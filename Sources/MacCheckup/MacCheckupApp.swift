import SwiftUI
import AppKit
import CheckupCore

/// Identifies an auxiliary window instance: descriptor id + optional value (e.g. a PID).
struct AuxWindowRef: Codable, Hashable {
    var id: String
    var value: String?
}

/// Process entry point. A helper run (`--helper <module> …`, started as root by a module through
/// `CommandRunner.runAdmin`) never creates UI: it runs the module's `helperMain` and exits.
@main
enum Main {
    static func main() {
        if let call = PrivilegedHelper.parse(CommandLine.arguments) {
            exit(PrivilegedHelper.dispatch(call, modules: AllModules.descriptors))
        }
        MacCheckupApp.main()
    }
}

struct MacCheckupApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var settings = SettingsStore.shared
    @StateObject private var language = LanguageStore.shared
    @StateObject private var router = AppRouter.shared

    init() {
        ModuleRegistry.shared.register(AllModules.descriptors)
    }

    var body: some Scene {
        Window("Mac Checkup", id: "main") {
            RootView()
                .modifier(AppEnvironment(settings: settings, language: language))
                .frame(minWidth: 980, minHeight: 640)
        }
        .defaultSize(width: 1280, height: 820)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button(L.s("shell.window.about", "About Mac Checkup")) { router.openWindow(id: "about") }
            }
            CommandGroup(replacing: .appSettings) {
                Button(L.s("core.page.settings", "Settings") + "…") { router.navigate(to: .settings) }
                    .keyboardShortcut(",", modifiers: .command)
            }
            CommandGroup(after: .toolbar) {
                Button(L.s("core.app.refresh", "Refresh")) { router.requestRefresh() }
                    .keyboardShortcut("r", modifiers: .command)
                Button(L.s("core.cancel", "Cancel")) { router.requestCancel() }
                    .keyboardShortcut(".", modifiers: .command)
            }
        }

        WindowGroup(id: "aux", for: AuxWindowRef.self) { $ref in
            AuxWindowView(ref: ref)
                .modifier(AppEnvironment(settings: settings, language: language))
        }
        .defaultSize(width: 760, height: 620)
    }
}

/// Applies theme, accent, colour scheme, locale and language-driven refresh to a window's content.
struct AppEnvironment: ViewModifier {
    @ObservedObject var settings: SettingsStore
    @ObservedObject var language: LanguageStore
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Bumped when the system accent colour changes, so the fixed accent is resolved again.
    @State private var systemColors = 0

    func body(content: Content) -> some View {
        let s = settings.settings
        let theme = Theme.resolve(settings: s, scheme: scheme, screenHeight: NSScreen.main?.visibleFrame.height, reduceMotion: reduceMotion)
        content
            .environment(\.theme, theme)
            .environment(\.locale, language.locale)
            .tint(theme.accent)
            // Color.accentColor (used by many views) ignores .tint; this deprecated modifier is the one
            // that makes it follow the accent chosen in Settings.
            .accentColor(theme.accent)
            .preferredColorScheme(s.theme == .system ? nil : (s.theme == .dark ? .dark : .light))
            .id(language.current)
            .background(Color.clear.id(systemColors))
            .onReceive(NotificationCenter.default.publisher(for: NSColor.systemColorsDidChangeNotification)) { _ in systemColors &+= 1 }
    }
}

struct AuxWindowView: View {
    let ref: AuxWindowRef?
    var body: some View {
        if let ref, let d = ModuleRegistry.shared.window(ref.id) {
            d.makeView(ref.value)
                .navigationTitle(d.title())
                .frame(minWidth: 420, minHeight: 320)
        } else {
            StateView(.empty(L.s("core.app.windowMissing", "This window is not available.")))
        }
    }
}

struct RootView: View {
    @ObservedObject private var router = AppRouter.shared
    @ObservedObject private var settings = SettingsStore.shared
    @ObservedObject private var hub = SensorHub.shared
    @Environment(\.openWindow) private var openWindow
    @Environment(\.colorScheme) private var scheme
    @State private var startedAt = Date()

    private var registry: ModuleRegistry { .shared }

    var body: some View {
        NavigationSplitView {
            // Selection is drawn by the app, not by List: the native sidebar highlight always uses the
            // system accent colour and ignores the accent chosen in Settings.
            List {
                ForEach(SidebarGroup.allCases, id: \.self) { group in
                    let pages = filtered(registry.pages(in: group))
                    if !pages.isEmpty {
                        Section(group.title) {
                            ForEach(pages) { page in
                                let selected = page.id == router.selectedPage
                                Button { router.selectedPage = page.id } label: {
                                    sidebarRow(page).contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .foregroundStyle(selected ? AnyShapeStyle(Color.white) : AnyShapeStyle(.primary))
                                .tint(selected ? Color.white : nil)
                                .listRowBackground(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(selected ? AnyShapeStyle(.tint) : AnyShapeStyle(Color.clear))
                                        .padding(.horizontal, 10)
                                )
                            }
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            .focusable()
            .focusEffectDisabled()
            .onKeyPress(.upArrow) { moveSelection(-1); return .handled }
            .onKeyPress(.downArrow) { moveSelection(1); return .handled }
            .searchable(text: $router.searchText, placement: .sidebar, prompt: L.s("core.app.search", "Search"))
            .navigationSplitViewColumnWidth(min: 190, ideal: 220, max: 280)
        } detail: {
            ZStack {
                VisualEffectBackground().opacity(settings.settings.translucency).ignoresSafeArea()
                if let page = registry.page(router.selectedPage) {
                    page.makeView()
                        .id(page.id)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            }
            .overlay(alignment: .bottomLeading) {
                // Real start-up step line; hidden once sensors answered or after 3.5 s.
                if hub.latest == nil, Date().timeIntervalSince(startedAt) < 3.5 {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.mini)
                        Text(L.s("core.app.readingSensors", "Reading sensors…")).font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(8)
                }
            }
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    ForEach(registry.toolbar) { entry in entry.makeView() }
                }
            }
        }
        .onAppear {
            router.windowOpener = { id, value in openWindow(id: "aux", value: AuxWindowRef(id: id, value: value)) }
        }
        .onExitCommand { router.requestCancel() }
    }

    /// Up/down arrows move through the visible sidebar pages, as the native selection did.
    private func moveSelection(_ step: Int) {
        let visible = SidebarGroup.allCases.flatMap { filtered(registry.pages(in: $0)) }.map(\.id)
        guard !visible.isEmpty else { return }
        let i = visible.firstIndex(of: router.selectedPage) ?? 0
        router.selectedPage = visible[min(max(i + step, 0), visible.count - 1)]
    }

    private func filtered(_ pages: [PageDescriptor]) -> [PageDescriptor] {
        let q = router.searchText.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return pages }
        return pages.filter { p in
            p.id == .settings || p.title().lowercased().contains(q) || p.keywords().contains { $0.lowercased().contains(q) }
        }
    }

    @ViewBuilder
    private func sidebarRow(_ page: PageDescriptor) -> some View {
        let palette = Palette.current(scheme)
        HStack {
            Label(page.title(), systemImage: page.symbol)
            Spacer()
            if router.runningTests.contains(page.id) {
                ProgressView().controlSize(.mini)
            } else if let badge = router.badges[page.id] {
                if let text = badge.text {
                    Text(text).font(.caption2.weight(.bold)).padding(.horizontal, 5).padding(.vertical, 1)
                        .foregroundStyle(.white).background(palette.color(for: badge.severity), in: Capsule())
                } else {
                    StatusDot(badge.severity)
                }
            }
        }
        .help(page.title())
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var occlusionObserver: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Running the bare SwiftPM binary (no bundle): still behave like a regular app.
        if !AppVersion.isBundled {
            NSApp.setActivationPolicy(.regular)
            NSApp.activate(ignoringOtherApps: true)
        }
        AppLog.logStartup()
        LanguageStore.shared.loadUserPacks()
        LanguageStore.shared.setLanguage(SettingsStore.shared.settings.language)
        SensorHub.shared.start()
        occlusionObserver = NotificationCenter.default.addObserver(forName: NSApplication.didChangeOcclusionStateNotification,
                                                                   object: nil, queue: .main) { _ in
            SensorHub.shared.setWindowVisible(NSApp.occlusionState.contains(.visible))
        }
        for module in ModuleRegistry.shared.modules { module.onLaunch?() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        for module in ModuleRegistry.shared.modules { module.onTerminate?() }
        SensorHub.shared.stop()
        SettingsStore.shared.flush()
        AppLog.info("Mac Checkup quitting")
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        SettingsStore.shared.settings.closeAction == .quit
    }
}
