import SwiftUI

/// Stable page ids. The sidebar, deep links, badges and JumpAction.page use these raw values.
public enum PageID: String, CaseIterable, Sendable {
    case dashboard, systemInfo = "system-info", thermal, benchmark
    case storage, memory, power, network
    case applications, backgroundItems = "background-items", processes, loginItems = "login-items", tools
    case log, crashes, extensions
    case settings
}

public enum SidebarGroup: Int, CaseIterable, Sendable {
    case overview, hardware, system, diagnostics, pinned
    public var title: String {
        switch self {
        case .overview: L.s("core.nav.overview", "Overview")
        case .hardware: L.s("core.nav.hardware", "Hardware")
        case .system: L.s("core.nav.system", "System")
        case .diagnostics: L.s("core.nav.diagnostics", "Diagnostics")
        case .pinned: ""
        }
    }
}

/// One sidebar page contributed by a module.
public struct PageDescriptor: Identifiable {
    public var id: PageID
    public var group: SidebarGroup
    /// Position inside its group.
    public var order: Int
    /// SF Symbol name.
    public var symbol: String
    /// Localised at call time so a language switch is live.
    public var title: () -> String
    /// Extra words the sidebar search matches (already localised or English).
    public var keywords: () -> [String]
    public var makeView: @MainActor () -> AnyView

    public init<V: View>(id: PageID, group: SidebarGroup, order: Int, symbol: String, title: @escaping () -> String,
                         keywords: @escaping () -> [String] = { [] }, @ViewBuilder view: @escaping @MainActor () -> V) {
        self.id = id; self.group = group; self.order = order; self.symbol = symbol; self.title = title
        self.keywords = keywords; self.makeView = { AnyView(view()) }
    }
}

/// Auxiliary window (Health Check, About, Process Analyzer…). Opened with `AppRouter.shared.openWindow(id:value:)`.
public struct WindowDescriptor: Identifiable {
    public var id: String
    public var title: () -> String
    public var defaultSize: CGSize
    /// `value` is the optional string passed to openWindow (e.g. a PID).
    public var makeView: @MainActor (_ value: String?) -> AnyView

    public init<V: View>(id: String, title: @escaping () -> String, defaultSize: CGSize = CGSize(width: 760, height: 620),
                         @ViewBuilder view: @escaping @MainActor (String?) -> V) {
        self.id = id; self.title = title; self.defaultSize = defaultSize; self.makeView = { AnyView(view($0)) }
    }
}

/// Item in the main window toolbar (Health Check button, Screenshot, Notifications bell).
public struct ToolbarEntry: Identifiable {
    public var id: String
    public var order: Int
    public var makeView: @MainActor () -> AnyView
    public init<V: View>(id: String, order: Int, @ViewBuilder view: @escaping @MainActor () -> V) {
        self.id = id; self.order = order; self.makeView = { AnyView(view()) }
    }
}

/// One file (or folder) a module adds to the diagnostic package ZIP.
public struct DiagnosticContribution: Identifiable, Sendable {
    public var id: String
    public var title: @Sendable () -> String
    public var detail: @Sendable () -> String
    public var needsAdmin: Bool
    /// Writes its files into `folder`. `redact` = remove serial numbers / MAC addresses / SSID.
    public var produce: @Sendable (_ folder: URL, _ redact: Bool) async -> Void
    public init(id: String, title: @escaping @Sendable () -> String, detail: @escaping @Sendable () -> String,
                needsAdmin: Bool = false, produce: @escaping @Sendable (URL, Bool) async -> Void) {
        self.id = id; self.title = title; self.detail = detail; self.needsAdmin = needsAdmin; self.produce = produce
    }
}

/// Everything a feature module plugs into the app. The app shell never references feature types directly:
/// it only reads descriptors, so a module is implemented entirely inside its own directories.
public struct ModuleDescriptor: Identifiable {
    public var id: String
    public var pages: [PageDescriptor] = []
    public var windows: [WindowDescriptor] = []
    public var toolbar: [ToolbarEntry] = []
    /// Checks shown in the System Health Check window (run by the dashboard module).
    public var healthChecks: [HealthCheckDefinition] = []
    /// Sections for the combined HTML/PDF report and "Copy all".
    public var reportSections: (@Sendable () async -> [ReportSection])?
    public var diagnostics: [DiagnosticContribution] = []
    /// Called once on the main thread after the app finished launching (register reverters, start monitors,
    /// restore temporary changes left by a crash, create status items).
    public var onLaunch: (@MainActor () -> Void)?
    /// Called on the main thread before the app quits (restore temporary changes, resume paused processes).
    public var onTerminate: (@MainActor () -> Void)?
    /// Privileged one-shot entry point. When the app binary is started as
    /// `MacCheckup --helper <module id> <args…>` no UI is created: this closure runs with the remaining
    /// arguments and its return value becomes the exit code. Modules use it for the few operations that need
    /// root and have no command-line tool (for example SMC fan writes), launched through
    /// `CommandRunner.runAdmin(script: PrivilegedHelper.command(module:arguments:))`. Keep it tiny, validate
    /// every argument, print results to stdout, and never touch the data folder (it runs as root).
    public var helperMain: (@Sendable (_ arguments: [String]) -> Int32)?

    public init(id: String) { self.id = id }
}

/// Registry filled by the app at launch with every module descriptor.
public final class ModuleRegistry {
    public static let shared = ModuleRegistry()
    public private(set) var modules: [ModuleDescriptor] = []
    private init() {}

    public func register(_ list: [ModuleDescriptor]) { modules = list }

    public var pages: [PageDescriptor] {
        modules.flatMap(\.pages).sorted { ($0.group.rawValue, $0.order) < ($1.group.rawValue, $1.order) }
    }
    public func pages(in group: SidebarGroup) -> [PageDescriptor] { pages.filter { $0.group == group } }
    public func page(_ id: PageID) -> PageDescriptor? { modules.flatMap(\.pages).first { $0.id == id } }
    public var windows: [WindowDescriptor] { modules.flatMap(\.windows) }
    public func window(_ id: String) -> WindowDescriptor? { windows.first { $0.id == id } }
    public var toolbar: [ToolbarEntry] { modules.flatMap(\.toolbar).sorted { $0.order < $1.order } }
    public var healthChecks: [HealthCheckDefinition] {
        modules.flatMap(\.healthChecks).sorted { ($0.group.rawValue, $0.order) < ($1.group.rawValue, $1.order) }
    }
    public var diagnostics: [DiagnosticContribution] { modules.flatMap(\.diagnostics) }

    /// Report sections of every module, in module registration order.
    public func collectReportSections() async -> [ReportSection] {
        var out: [ReportSection] = []
        for m in modules { if let f = m.reportSections { out.append(contentsOf: await f()) } }
        return out
    }
}

// MARK: Health checks

public enum HealthGroup: Int, CaseIterable, Codable, Sendable {
    case security, storage, hardware, system
    public var title: String {
        switch self {
        case .security: L.s("core.health.security", "Security")
        case .storage: L.s("core.health.storage", "Storage")
        case .hardware: L.s("core.health.hardware", "Hardware")
        case .system: L.s("core.health.system", "System")
        }
    }
}

public struct HealthCheckResult: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var group: HealthGroup
    public var title: String
    public var severity: Severity
    /// One plain sentence: what was found.
    public var summary: String
    /// What to do about it (shown in "Needs attention").
    public var advice: String?
    public var actionTitle: String?
    public var action: JumpAction?
    /// e.g. "OLD TEST" for stress results older than 30 days.
    public var tag: String?

    public init(id: String, group: HealthGroup, title: String, severity: Severity, summary: String, advice: String? = nil,
                actionTitle: String? = nil, action: JumpAction? = nil, tag: String? = nil) {
        self.id = id; self.group = group; self.title = title; self.severity = severity; self.summary = summary
        self.advice = advice; self.actionTitle = actionTitle; self.action = action; self.tag = tag
    }
}

/// A read-only check contributed by a module. `run` must never change the system and must finish
/// within `timeout` seconds (the runner reports "not tested" otherwise).
public struct HealthCheckDefinition: Identifiable, Sendable {
    public var id: String
    public var group: HealthGroup
    public var order: Int
    public var title: @Sendable () -> String
    public var timeout: TimeInterval
    public var run: @Sendable () async -> HealthCheckResult

    public init(id: String, group: HealthGroup, order: Int, title: @escaping @Sendable () -> String,
                timeout: TimeInterval = 20, run: @escaping @Sendable () async -> HealthCheckResult) {
        self.id = id; self.group = group; self.order = order; self.title = title; self.timeout = timeout; self.run = run
    }
}

/// Stored result of the last stress / memory / benchmark runs so the Health Check reads them
/// instead of re-running tests (test-results.json, keyed by machine id).
public struct TestRecord: Codable, Equatable, Sendable {
    public var kind: String              // "cpu-stress", "gpu-stress", "system-stress", "memory-test", "benchmark", "surface-scan"
    public var date: Date
    public var durationSeconds: Double
    public var passed: Bool
    public var integrityErrors: Int
    public var maxTemperature: Double?
    public var averageTemperature: Double?
    public var throttledPercent: Double?
    public var note: String?
    public var machineID: String

    public init(kind: String, date: Date = Date(), durationSeconds: Double, passed: Bool, integrityErrors: Int = 0,
                maxTemperature: Double? = nil, averageTemperature: Double? = nil, throttledPercent: Double? = nil, note: String? = nil) {
        self.kind = kind; self.date = date; self.durationSeconds = durationSeconds; self.passed = passed
        self.integrityErrors = integrityErrors; self.maxTemperature = maxTemperature; self.averageTemperature = averageTemperature
        self.throttledPercent = throttledPercent; self.note = note; self.machineID = MachineInfo.current.machineID
    }
}

public final class TestResultStore {
    public static let shared = TestResultStore(url: AppPaths.file("test-results.json"))
    private let url: URL
    private let lock = NSLock()
    public init(url: URL) { self.url = url }

    public func save(_ record: TestRecord) {
        lock.lock(); defer { lock.unlock() }
        var all = AppPaths.readJSON([TestRecord].self, from: url) ?? []
        all.removeAll { $0.kind == record.kind && $0.machineID == record.machineID }
        all.append(record)
        try? AppPaths.writeJSON(all, to: url)
    }

    /// Latest record of a kind for THIS Mac (results from another machine are never returned).
    public func latest(kind: String) -> TestRecord? {
        lock.lock(); defer { lock.unlock() }
        return (AppPaths.readJSON([TestRecord].self, from: url) ?? [])
            .first { $0.kind == kind && $0.machineID == MachineInfo.current.machineID }
    }
}

/// Builds and dispatches privileged helper runs of the app's own binary (see `ModuleDescriptor.helperMain`).
public enum PrivilegedHelper {
    public static let flag = "--helper"

    /// Shell command line that re-runs this executable in helper mode, safely quoted for `runAdmin`.
    public static func command(module: String, arguments: [String]) -> String {
        let exe = Bundle.main.executablePath ?? CommandLine.arguments[0]
        return CommandRunner.shellCommand(exe, [flag, module] + arguments)
    }

    /// Parses a process argument list. Returns the module id and its arguments for a helper run, else nil.
    public static func parse(_ arguments: [String]) -> (module: String, arguments: [String])? {
        guard arguments.count >= 3, arguments[1] == flag else { return nil }
        return (arguments[2], Array(arguments.dropFirst(3)))
    }

    /// Runs the helper of the addressed module. Exit code 64 = unknown module or no helper.
    public static func dispatch(_ call: (module: String, arguments: [String]), modules: [ModuleDescriptor]) -> Int32 {
        guard let helper = modules.first(where: { $0.id == call.module })?.helperMain else { return 64 }
        return helper(call.arguments)
    }
}
