# Core API reference (CheckupCore)

Generated from the public declarations of `Sources/CheckupCore` at scaffold time. The core is frozen: feature modules
use these declarations as they are. If a module needs something that is missing, it adds the helper inside its own
directory. `import CheckupCore` gives access to everything below. Doc comments are kept; bodies are omitted.

## Sources/CheckupCore/Commands/CommandRunner.swift

```swift
public struct CommandResult: Sendable
    public var exitCode: Int32
    public var stdout: String
    public var stderr: String
    public var timedOut: Bool
    /// Output was cut at the byte cap.
    public var truncated: Bool
    /// The executable could not be started (missing binary, permission).
    public var launchFailed: Bool
    /// Admin runs only: the user dismissed the password dialog.
    public var cancelledByUser: Bool
    public var ok: Bool
    public init(exitCode: Int32 = 0, stdout: String = "", stderr: String = "", timedOut: Bool = false, truncated: Bool = false, launchFailed: Bool = false, cancelledByUser: Bool = false)
/// Runs external tools. Always pass absolute executable paths and an argument ARRAY (no shell),
/// so user input can never be interpreted as shell syntax.
public enum CommandRunner
    /// Runs a tool and collects its output.
    /// - Parameters:
    ///   - timeout: seconds; the process gets SIGTERM, then SIGKILL 2 s later.
    ///   - maxOutputBytes: cap per stream; output beyond it is dropped and `truncated` is set.
    public static func run(_ executable: String, _ arguments: [String] = [], timeout: TimeInterval = 30, maxOutputBytes: Int = 8 * 1024 * 1024, environment: [String: String]? = nil, stdin: Data? = nil, currentDirectory: URL? = nil) async -> CommandResult
    /// Blocking variant for code that is already off the main thread.
    public static func runSync(_ executable: String, _ arguments: [String] = [], timeout: TimeInterval = 30, maxOutputBytes: Int = 8 * 1024 * 1024, environment: [String: String]? = nil, stdin: Data? = nil, currentDirectory: URL? = nil) -> CommandResult
    /// Streams stdout line by line (for long tools: diskutil verifyVolume, log show, traceroute).
    /// Cancelling the consuming task terminates the process. The stream ends when the process exits.
    public static func stream(_ executable: String, _ arguments: [String] = [], timeout: TimeInterval = 600, mergeStderr: Bool = true) -> AsyncStream<String>
    /// Quotes one argument for /bin/sh (single quotes, embedded quotes escaped).
    public static func shellQuote(_ s: String) -> String
    /// Builds a shell command line from an executable and arguments, quoting each part.
    public static func shellCommand(_ executable: String, _ arguments: [String]) -> String
    /// Escapes text for use inside an AppleScript string literal.
    public static func appleScriptQuote(_ s: String) -> String
    /// Runs ONE shell script as root through the standard macOS password dialog
    /// (`do shell script … with administrator privileges`). Batch all privileged steps of a user
    /// action into one script so there is one prompt. Build the script with `shellCommand`/`shellQuote`.
    /// Never put passwords or secrets in the script. The exact script must have been shown to or
    /// confirmed by the user before calling this.
    public static func runAdmin(script: String, prompt: String? = nil, timeout: TimeInterval = 300) async -> CommandResult
    /// Runs AppleScript source without elevation (Finder / System Events automation; may show a consent prompt).
    public static func runAppleScript(_ source: String, timeout: TimeInterval = 60) async -> CommandResult
    /// True when the current user is in the admin group (needed for `log show`, system DiagnosticReports).
    public static let isAdminUser: Bool =
```

## Sources/CheckupCore/Foundation/AppLog.swift

```swift
/// Rolling daily file log (Logs/maccheckup-YYYY-MM-DD.log, 7 files kept) mirrored to os.Logger.
/// Line format: `2026-12-06 14:03:11.123 [INF] (tid:1234) message`.
public enum AppLog
    public enum Level: Int, Sendable { case debug = 0, info, warning, error, fatal
    public static var minimumLevel: Level = .debug
    public static var currentLogURL: URL
    public static func debug(_ m: @autoclosure () -> String)
    public static func info(_ m: @autoclosure () -> String)
    public static func warning(_ m: @autoclosure () -> String)
    public static func error(_ m: @autoclosure () -> String)
    public static func fatal(_ m: @autoclosure () -> String)
    /// Logs an intentionally ignored error at most 3 times per call site and counts it (self-test reads the counters).
    public static func swallowed(_ error: Error, file: String = #fileID, line: Int = #line)
    public static func swallowed(_ message: String, file: String = #fileID, line: Int = #line)
    /// Call-site -> count of swallowed errors in this session.
    public static var swallowedSummary: [String: Int] { queue.sync { swallowedCounts } }
    /// Writes a titled block of key/value fields.
    public static func section(_ title: String, _ fields: [(String, String)])
    /// Last `n` lines of today's log (for the Developer panel).
    public static func recentLines(_ n: Int) -> [String]
    /// First line of a session: version, macOS, model, data folder.
    public static func logStartup()
```

## Sources/CheckupCore/Foundation/AppPaths.swift

```swift
/// Every file the app writes lives under one data folder.
/// Default: ~/Library/Application Support/Mac Checkup. Portable: a writable "Mac Checkup Data"
/// folder next to the .app. Tests/tools can override with the MACCHECKUP_DATA_DIR environment variable.
public enum AppPaths
    public static let appName = "Mac Checkup"
    public static let bundleID = "com.maccheckup.app"
    public private(set) static var isPortable = false
    public static let dataRoot: URL =
    public static func isWritableDirectory(_ url: URL) -> Bool
    /// Returns (and creates) a sub-folder of the data root, e.g. `folder("Logs")`.
    public static func folder(_ name: String) -> URL
    /// A file directly in the data root, e.g. `file("settings.json")`.
    public static func file(_ name: String) -> URL
    public static var logs: URL
    public static var reportsDefault: URL
    public static var screenshots: URL
    public static var snapshots: URL
    public static var smartHistory: URL
    public static var benchmark: URL
    public static var languages: URL
    public static var backups: URL
    /// Cache folder keyed by machine id so data from another Mac is never reused (portable mode).
    public static var cache: URL
    /// Report folder chosen in Settings, falling back to the default when missing or not writable.
    public static var reportsEffective: URL
    /// Timestamp for file names: yyyyMMdd_HHmm (invariant locale).
    public static func fileStamp(_ date: Date = Date(), seconds: Bool = false) -> String
    /// Atomic JSON write (temp file + rename).
    public static func writeJSON<T: Encodable>(_ value: T, to url: URL) throws
    public static func readJSON<T: Decodable>(_ type: T.Type, from url: URL) -> T?
```

## Sources/CheckupCore/Foundation/AppVersion.swift

```swift
/// Single source for the version string shown in About, Settings, reports and the log.
public enum AppVersion
    public static let fallbackVersion = "0.1.2"
    public static var version: String
    public static var build: String
    public static var buildDate: String?
    public static var display: String
    /// True when running from a real .app bundle (needed for notifications, login item, TCC prompts).
    public static var isBundled: Bool
    /// GitHub repository used by "Check for updates" ("owner/name"); empty = unconfigured, the check refuses to run.
    public static let updateRepository = "iamandiradu/mac-checkup"
    /// Compares two semantic versions ignoring a pre-release suffix. Returns <0, 0, >0.
    public static func compare(_ a: String, _ b: String) -> Int
```

## Sources/CheckupCore/Foundation/Format.swift

```swift
/// Display formatting shared by all pages and reports. Values that cannot be read are nil upstream
/// and the row is hidden; these helpers never invent a dash.
public enum Format
    public static func bytes(_ v: UInt64) -> String
    public static func bytes(_ v: Double) -> String
    /// Bytes per second with auto unit ("12.4 MB/s").
    public static func rate(_ bytesPerSecond: Double) -> String
    public static func percent(_ v: Double, decimals: Int = 0) -> String
    public static func watts(_ v: Double) -> String
    public static func frequency(mhz: Double) -> String
    public static func number(_ v: Double, decimals: Int) -> String
    /// "34 min", "5 h 12 min", "3 d 4 h".
    public static func duration(_ seconds: TimeInterval) -> String
    /// Stopwatch style "04:12" / "1:04:12".
    public static func clock(_ seconds: TimeInterval) -> String
    public static func date(_ d: Date, time: Bool = false) -> String
    /// Temperature in the unit chosen in Settings. Data always stays in Celsius.
    public static func temperature(_ celsius: Double, decimals: Int = 0) -> String
```

## Sources/CheckupCore/Foundation/JSONValue.swift

```swift
/// Loosely typed JSON value. Used for module-owned settings and journal payloads so that
/// feature modules can persist their own data without changing core types.
public enum JSONValue: Codable, Equatable, Sendable
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])
    public init(from decoder: Decoder) throws
    public func encode(to encoder: Encoder) throws
    public var stringValue: String? { if case .string(let s) = self { return s }; return nil }
    public var doubleValue: Double? { if case .number(let n) = self { return n }; return nil }
    public var boolValue: Bool? { if case .bool(let b) = self { return b }; return nil }
    public var arrayValue: [JSONValue]? { if case .array(let a) = self { return a }; return nil }
    public var objectValue: [String: JSONValue]? { if case .object(let o) = self { return o }; return nil }
    public subscript(key: String) -> JSONValue?
    /// Converts any Encodable into a JSONValue (nil when encoding fails).
    public static func from<T: Encodable>(_ value: T) -> JSONValue?
    /// Decodes this value into a concrete Decodable type.
    public func decode<T: Decodable>(_ type: T.Type) -> T?
```

## Sources/CheckupCore/Foundation/MachineInfo.swift

```swift
/// Static facts about this Mac that many modules need. Read once (cheap sysctl/IORegistry calls only).
public struct MachineInfo: Sendable
    public enum FormFactor: String, Sendable
    public let modelIdentifier: String      // "Mac16,1"
    public let chipName: String             // "Apple M4 Pro"
    public let marketingName: String?       // IODeviceTree product-name when present
    public let physicalMemoryBytes: UInt64
    public let performanceCores: Int        // hw.perflevel0.logicalcpu
    public let efficiencyCores: Int         // hw.perflevel1.logicalcpu (0 when the chip has one level)
    public let logicalCores: Int
    public let hasBattery: Bool
    public let formFactor: FormFactor
    /// SHA-256 (first 16 hex chars) of IOPlatformUUID. Never the raw UUID or serial.
    public let machineID: String
    public let bootTime: Date?
    public static let current = MachineInfo.read()
    public var isLaptop: Bool
    public var hasFans: Bool
    public var uptime: TimeInterval { bootTime.map { Date().timeIntervalSince($0) } ?? ProcessInfo.processInfo.systemUptime }
    /// Pure helper (unit-tested): derives the form factor from the model identifier / marketing name.
    public static func formFactor(model: String, product: String?, hasBattery: Bool) -> FormFactor
/// Small sysctl helpers.
public enum Sysctl
    public static func string(_ name: String) -> String?
    public static func int64(_ name: String) -> Int64?
    public static func int(_ name: String) -> Int?
/// Small IORegistry helpers shared by modules (read-only).
public enum IORegistry
    public static func serviceExists(className: String) -> Bool
    /// All properties of the first service matching an IOKit class name.
    public static func properties(className: String) -> [String: Any]?
    /// Properties of every service matching a class name.
    public static func allProperties(className: String) -> [[String: Any]]
    /// Properties of every service whose registry NAME matches (e.g. "pmgr").
    public static func allProperties(named name: String) -> [[String: Any]]
    public static func properties(of entry: io_registry_entry_t) -> [String: Any]?
    /// Property of a registry path such as "IODeviceTree:/product". Data values are decoded as C strings.
    public static func stringProperty(path: String, key: String) -> String?
    public static func platformExpertString(_ key: String) -> String?
```

## Sources/CheckupCore/Foundation/Severity.swift

```swift
/// Shared status scale used by pills, health checks, problems and reports.
public enum Severity: Int, Codable, Comparable, CaseIterable, Sendable
    case notTested = 0
    case ok = 1
    case info = 2
    case warning = 3
    case critical = 4
    public static func < (a: Severity, b: Severity) -> Bool
    /// Worst (highest) severity of a list; `.notTested` for an empty list.
    public static func worst(_ list: [Severity]) -> Severity
/// What a problem row or a health-check row can jump to.
public enum JumpAction: Codable, Equatable, Sendable
    /// Navigate to an in-app page (PageID raw value) with an optional target (e.g. a tab name or host).
    case page(String, target: String?)
    /// Open a URL (System Settings deep link, web page, file URL).
    case url(String)
    /// Open an auxiliary window by id.
    case window(String)
/// One plain-language problem, shown problems-first on pages and in "Needs attention" lists.
public struct Problem: Identifiable, Codable, Equatable, Sendable
    public var id: String
    public var severity: Severity
    public var title: String
    public var explanation: String
    public var actionTitle: String?
    public var action: JumpAction?
    public init(id: String, severity: Severity, title: String, explanation: String = "", actionTitle: String? = nil, action: JumpAction? = nil)
/// Generic load state for page sections. Every screen must handle all five.
public enum LoadState<Value>
    case loading
    case loaded(Value)
    case empty(String)
    case failed(String)
    /// The data needs a permission the user has not granted; `hint` says which and `action` opens the right pane.
    case noPermission(hint: String, action: JumpAction?)
    public var value: Value? { if case .loaded(let v) = self { return v }; return nil }
```

## Sources/CheckupCore/Foundation/TestSupport.swift

```swift
/// The core target's own resource bundle (language packs).
public enum CoreResources
    public static let bundle: Bundle = .module
/// Helpers for unit tests of core and feature modules.
public enum TestSupport
    /// Points the data folder at a fresh temporary directory so tests never touch the user's real data.
    /// Call from `override class func setUp()` of EVERY XCTestCase (it must run before the first AppPaths access).
    public static func useTemporaryDataFolder()
    /// A unique temporary file URL inside the test data folder.
    public static func temporaryFile(_ name: String) -> URL
```

## Sources/CheckupCore/Journal/ChangeJournal.swift

```swift
/// One revertible system change. `original` is what was there BEFORE Mac Checkup first touched the
/// setting and is never overwritten by later changes to the same `key`.
public struct ChangeRecord: Codable, Identifiable, Equatable, Sendable
    public var id: UUID
    /// Unique identity of the changed thing, e.g. "pmset.ac.displaysleep" or "launchd.system/com.vendor.agent".
    public var key: String
    /// Module id that owns the change and knows how to revert it.
    public var module: String
    /// Handler name registered by that module with `ChangeJournal.registerReverter`.
    public var kind: String
    public var title: String
    public var detail: String
    public var date: Date
    public var original: JSONValue
    public var applied: JSONValue
    /// Temporary changes ("only while open") are reverted at quit and, after a crash, at next launch.
    public var temporary: Bool
    public var needsAdmin: Bool
    public init(key: String, module: String, kind: String, title: String, detail: String = "", original: JSONValue, applied: JSONValue, temporary: Bool = false, needsAdmin: Bool = false)
/// Journal of revertible changes (change-journal.json). Modules record a change BEFORE applying it,
/// and register a reverter per `kind`. The Tools > History card and Undo links read from here.
public final class ChangeJournal: ObservableObject
    public static let shared = ChangeJournal(url: AppPaths.file("change-journal.json"))
    public typealias Reverter = @Sendable (ChangeRecord) async -> Bool
    @Published public private(set) var records: [ChangeRecord] = []
    public init(url: URL)
    /// Registers how to undo changes of one kind ("<module>.<name>"). Call from the module's onLaunch.
    public func registerReverter(kind: String, _ reverter: @escaping Reverter)
    public func record(_ change: ChangeRecord) -> ChangeRecord
    /// Removes a record without reverting (e.g. the user made the change permanent, or the value is back to original).
    public func forget(key: String)
    public func record(forKey key: String) -> ChangeRecord? { records.first { $0.key == key } }
    public func records(module: String) -> [ChangeRecord] { records.filter { $0.module == module } }
    public var temporaryRecords: [ChangeRecord] { records.filter { $0.temporary } }
    public func revert(_ id: UUID) async -> Bool
/// "What was run from here" history (tool-activity.json, newest first, last 30 entries).
public final class ActivityLog: ObservableObject
    public static let shared = ActivityLog(url: AppPaths.file("tool-activity.json"))
    public enum Kind: String, Codable, Sendable
    public struct Entry: Codable, Identifiable, Equatable, Sendable
        public var id: UUID = UUID()
        public var tool: String
        public var note: String
        public var kind: Kind
        public var date: Date = Date()
    public static let limit = 30
    @Published public private(set) var entries: [Entry] = []
    public init(url: URL)
    public func add(tool: String, note: String, kind: Kind = .ok)
    /// Date of the newest entry for a tool name (e.g. last diagnostic export).
    public func last(tool: String) -> Date? { entries.first { $0.tool == tool }?.date }
```

## Sources/CheckupCore/Localization/L10n.swift

```swift
/// Runtime localisation with JSON packs (flat `{ "key": "text" }`, plus `"_meta": {"name","code"}`).
/// Each target ships Resources/Languages/{en,ro,de,fr}.json and registers its bundle once.
/// User packs in <data>/Languages/<code>.json are merged on top. Missing keys fall back to English,
/// then to the fallback text given in code, so the UI never shows a raw key.
public final class LanguageStore: ObservableObject
    public static let shared = LanguageStore()
    public static let builtIn = ["en", "ro", "de", "fr"]
    /// Current language code. Changing it re-renders the UI (the app root observes this store).
    @Published public private(set) var current: String = "en"
    public var locale: Locale
    /// First match of Locale.preferredLanguages among the built-in languages, else "en".
    public static func preferredSystemLanguage() -> String
    /// Feature modules call this once from their module descriptor: `LanguageStore.shared.register(bundle: .module)`.
    public func register(bundle: Bundle)
    /// Loads user packs from the data folder. Called at launch and after an import.
    public func loadUserPacks()
    /// (code, display name) of every language that has a pack, built-ins first.
    public var available: [(code: String, name: String)]
    public func setLanguage(_ code: String)
    public func text(_ key: String, fallback: String) -> String
    /// All keys of a language (LanguageAudit tests use this).
    public func keys(for code: String) -> Set<String>
    public func rawText(_ key: String, language code: String) -> String?
/// Short call-site API: `L.s("storage.title", "Storage")`, `L.s("net.hops", "{0} hops · {1} ms", n, ms)`.
public enum L
    /// Looks up `key`; `fallback` is the English text (also what en.json must contain). Placeholders: {0}, {1}…
    public static func s(_ key: String, _ fallback: String, _ args: Any...) -> String
    /// Text keyed by its own English wording (for long sentences where inventing a key adds nothing).
    public static func t(_ english: String, _ args: Any...) -> String
    public static func format(_ template: String, _ args: [Any]) -> String
    /// Placeholders ({0}, {1}…) used in a template. LanguageAudit compares these across languages.
    public static func placeholders(in template: String) -> Set<String>
/// Reusable audit used by every module's LanguageAudit test.
public enum LanguageAudit
    public struct Issue: Equatable, CustomStringConvertible
        public var language: String, key: String, problem: String
        public var description: String
    /// Checks one bundle's four packs: every English key exists in ro/de/fr, and placeholders match.
    public static func audit(bundle: Bundle) -> [Issue]
```

## Sources/CheckupCore/Module/AppRouter.swift

```swift
/// Sidebar badge of a page.
public struct PageBadge: Equatable, Sendable
    public var text: String?          // e.g. "2"; nil = dot only
    public var severity: Severity
    public init(text: String? = nil, severity: Severity)
/// App-wide navigation and cross-module signalling. Modules never import each other; they talk through this.
public final class AppRouter: ObservableObject
    public static let shared = AppRouter()
    @Published public var selectedPage: PageID = .dashboard
    /// Text of the sidebar search field (the Settings page also filters by it).
    @Published public var searchText = ""
    /// Incremented by Cmd-R / F5; the visible page reloads when it changes.
    @Published public private(set) var refreshToken = 0
    /// Incremented by Esc / Cmd-.; running benchmarks and scans on the visible page stop.
    @Published public private(set) var cancelToken = 0
    @Published public private(set) var badges: [PageID: PageBadge] = [:]
    /// Pages with a test in progress (animated sidebar badge).
    @Published public private(set) var runningTests: Set<PageID> = []
    /// Published so pages can react when a target arrives while they are already visible.
    @Published public private(set) var targetToken = 0
    /// Installed by the app shell: opens an auxiliary window.
    public var windowOpener: (@MainActor (_ id: String, _ value: String?) -> Void)?
    public func navigate(to page: PageID, target: String? = nil)
    /// Returns and clears the pending deep-link target of a page. Pages call this in onAppear and on targetToken changes.
    public func consumeTarget(for page: PageID) -> String?
    public func openWindow(id: String, value: String? = nil)
    public func requestRefresh() { onMain { self.refreshToken += 1 } }
    public func requestCancel() { onMain { self.cancelToken += 1 } }
    public func setBadge(_ badge: PageBadge?, for page: PageID)
    public func setTestRunning(_ running: Bool, on page: PageID)
    /// Performs a JumpAction (page navigation, URL, auxiliary window).
    public func perform(_ action: JumpAction)
    /// Opens the default browser with a search for `query` using the provider from Settings.
    /// Callers must strip user names, home paths and serial numbers from the query first.
    public func searchOnline(_ query: String)
/// Well-known System Settings deep links (they change between macOS releases: on failure fall back to opening System Settings).
public enum SettingsPane
    public static let softwareUpdate = "x-apple.systempreferences:com.apple.Software-Update-Settings.extension"
    public static let network = "x-apple.systempreferences:com.apple.Network-Settings.extension"
    public static let wifi = "x-apple.systempreferences:com.apple.wifi-settings-extension"
    public static let firewall = "x-apple.systempreferences:com.apple.Network-Settings.extension?Firewall"
    public static let battery = "x-apple.systempreferences:com.apple.Battery-Settings.extension"
    public static let loginItems = "x-apple.systempreferences:com.apple.LoginItems-Settings.extension"
    public static let sharing = "x-apple.systempreferences:com.apple.Sharing-Settings.extension"
    public static let timeMachine = "x-apple.systempreferences:com.apple.Time-Machine-Settings.extension"
    public static let fullDiskAccess = "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"
    public static let automation = "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation"
    public static let appManagement = "x-apple.systempreferences:com.apple.preference.security?Privacy_AppBundles"
    public static let locationServices = "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices"
    public static let localNetwork = "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork"
    public static let notifications = "x-apple.systempreferences:com.apple.Notifications-Settings.extension"
    public static let accessibilityDisplay = "x-apple.systempreferences:com.apple.Accessibility-Settings.extension?Display"
    public static let privacySecurity = "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension"
    public static func open(_ link: String)
/// Probes for optional permissions. Results are hints for the UI, never hard failures.
public enum Permissions
    /// Full Disk Access probe: tries to list a TCC-protected folder.
    public static var hasFullDiskAccess: Bool
    public static var isAdminUser: Bool
```

## Sources/CheckupCore/Module/ModuleDescriptor.swift

```swift
/// Stable page ids. The sidebar, deep links, badges and JumpAction.page use these raw values.
public enum PageID: String, CaseIterable, Sendable
    case dashboard, systemInfo = "system-info", thermal, benchmark
    case storage, memory, power, network
    case applications, backgroundItems = "background-items", processes, loginItems = "login-items", tools
    case log, crashes, extensions
    case settings
public enum SidebarGroup: Int, CaseIterable, Sendable
    case overview, hardware, system, diagnostics, pinned
    public var title: String
/// One sidebar page contributed by a module.
public struct PageDescriptor: Identifiable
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
    public init<V: View>(id: PageID, group: SidebarGroup, order: Int, symbol: String, title: @escaping () -> String, keywords: @escaping () -> [String] = { [] }, @ViewBuilder view: @escaping @MainActor () -> V)
/// Auxiliary window (Health Check, About, Process Analyzer…). Opened with `AppRouter.shared.openWindow(id:value:)`.
public struct WindowDescriptor: Identifiable
    public var id: String
    public var title: () -> String
    public var defaultSize: CGSize
    /// `value` is the optional string passed to openWindow (e.g. a PID).
    public var makeView: @MainActor (_ value: String?) -> AnyView
    public init<V: View>(id: String, title: @escaping () -> String, defaultSize: CGSize = CGSize(width: 760, height: 620), @ViewBuilder view: @escaping @MainActor (String?) -> V)
/// Item in the main window toolbar (Health Check button, Screenshot, Notifications bell).
public struct ToolbarEntry: Identifiable
    public var id: String
    public var order: Int
    public var makeView: @MainActor () -> AnyView
    public init<V: View>(id: String, order: Int, @ViewBuilder view: @escaping @MainActor () -> V)
/// One file (or folder) a module adds to the diagnostic package ZIP.
public struct DiagnosticContribution: Identifiable, Sendable
    public var id: String
    public var title: @Sendable () -> String
    public var detail: @Sendable () -> String
    public var needsAdmin: Bool
    /// Writes its files into `folder`. `redact` = remove serial numbers / MAC addresses / SSID.
    public var produce: @Sendable (_ folder: URL, _ redact: Bool) async -> Void
    public init(id: String, title: @escaping @Sendable () -> String, detail: @escaping @Sendable () -> String, needsAdmin: Bool = false, produce: @escaping @Sendable (URL, Bool) async -> Void)
/// Everything a feature module plugs into the app. The app shell never references feature types directly:
/// it only reads descriptors, so a module is implemented entirely inside its own directories.
public struct ModuleDescriptor: Identifiable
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
    public init(id: String)
/// Registry filled by the app at launch with every module descriptor.
public final class ModuleRegistry
    public static let shared = ModuleRegistry()
    public private(set) var modules: [ModuleDescriptor] = []
    public func register(_ list: [ModuleDescriptor])
    public var pages: [PageDescriptor]
    public func pages(in group: SidebarGroup) -> [PageDescriptor] { pages.filter { $0.group == group } }
    public func page(_ id: PageID) -> PageDescriptor? { modules.flatMap(\.pages).first { $0.id == id } }
    public var windows: [WindowDescriptor]
    public func window(_ id: String) -> WindowDescriptor? { windows.first { $0.id == id } }
    public var toolbar: [ToolbarEntry] { modules.flatMap(\.toolbar).sorted { $0.order < $1.order } }
    public var healthChecks: [HealthCheckDefinition]
    public var diagnostics: [DiagnosticContribution]
    /// Report sections of every module, in module registration order.
    public func collectReportSections() async -> [ReportSection]
public enum HealthGroup: Int, CaseIterable, Codable, Sendable
    case security, storage, hardware, system
    public var title: String
public struct HealthCheckResult: Identifiable, Codable, Equatable, Sendable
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
    public init(id: String, group: HealthGroup, title: String, severity: Severity, summary: String, advice: String? = nil, actionTitle: String? = nil, action: JumpAction? = nil, tag: String? = nil)
/// A read-only check contributed by a module. `run` must never change the system and must finish
/// within `timeout` seconds (the runner reports "not tested" otherwise).
public struct HealthCheckDefinition: Identifiable, Sendable
    public var id: String
    public var group: HealthGroup
    public var order: Int
    public var title: @Sendable () -> String
    public var timeout: TimeInterval
    public var run: @Sendable () async -> HealthCheckResult
    public init(id: String, group: HealthGroup, order: Int, title: @escaping @Sendable () -> String, timeout: TimeInterval = 20, run: @escaping @Sendable () async -> HealthCheckResult)
/// Stored result of the last stress / memory / benchmark runs so the Health Check reads them
/// instead of re-running tests (test-results.json, keyed by machine id).
public struct TestRecord: Codable, Equatable, Sendable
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
    public init(kind: String, date: Date = Date(), durationSeconds: Double, passed: Bool, integrityErrors: Int = 0, maxTemperature: Double? = nil, averageTemperature: Double? = nil, throttledPercent: Double? = nil, note: String? = nil)
public final class TestResultStore
    public static let shared = TestResultStore(url: AppPaths.file("test-results.json"))
    public init(url: URL)
    public func save(_ record: TestRecord)
    /// Latest record of a kind for THIS Mac (results from another machine are never returned).
    public func latest(kind: String) -> TestRecord?
/// Builds and dispatches privileged helper runs of the app's own binary (see `ModuleDescriptor.helperMain`).
public enum PrivilegedHelper
    public static let flag = "--helper"
    /// Shell command line that re-runs this executable in helper mode, safely quoted for `runAdmin`.
    public static func command(module: String, arguments: [String]) -> String
    /// Parses a process argument list. Returns the module id and its arguments for a helper run, else nil.
    public static func parse(_ arguments: [String]) -> (module: String, arguments: [String])?
    /// Runs the helper of the addressed module. Exit code 64 = unknown module or no helper.
    public static func dispatch(_ call: (module: String, arguments: [String]), modules: [ModuleDescriptor]) -> Int32
```

## Sources/CheckupCore/Module/NotificationHub.swift

```swift
/// Kinds of alerts; each kind has its own cooldown.
public enum AlertKind: String, Codable, CaseIterable, Sendable
    case cpuTemperature, gpuTemperature, thermalThrottling, driveHealth, lowDiskSpace, internetLost
    case batteryService, pingLost, networkAlert, testFinished, general
public struct AppNotification: Identifiable, Codable, Equatable, Sendable
    public var id: UUID = UUID()
    public var kind: AlertKind
    public var severity: Severity
    public var title: String
    public var body: String
    public var date: Date = Date()
    /// PageID raw value to open when the notification is clicked.
    public var page: String?
    public var read: Bool = false
    public init(kind: AlertKind, severity: Severity, title: String, body: String, page: PageID? = nil)
/// In-app notification centre (bell) + macOS notifications with per-kind cooldown.
/// Any module posts with `NotificationHub.shared.post(...)`; the shell module renders the bell.
public final class NotificationHub: ObservableObject
    public static let shared = NotificationHub()
    public static let historyLimit = 100
    @Published public private(set) var items: [AppNotification] = []
    /// nil = not asked yet / not bundled.
    @Published public private(set) var systemAuthorized: Bool?
    public var unreadCount: Int { items.filter { !$0.read }.count }
    public var highestUnreadSeverity: Severity { Severity.worst(items.filter { !$0.read }.map(\.severity)) }
    /// Cooldown per kind: 2 minutes (5 for network kinds), or 1 hour with "Hide repeated notifications".
    public static func cooldown(for kind: AlertKind, hideRepeated: Bool) -> TimeInterval
    /// Pure cooldown decision (unit-tested).
    public static func shouldPost(kind: AlertKind, last: Date?, now: Date, hideRepeated: Bool) -> Bool
    public func post(_ n: AppNotification, dedupeKey: String? = nil, force: Bool = false) -> Bool
    public func markAllRead()
    public func clear()
    public func dismiss(_ id: UUID) { items.removeAll { $0.id == id }; persist() }
    /// Asks for notification permission (only from a real .app bundle; the bare binary must not crash).
    public func requestSystemAuthorization()
```

## Sources/CheckupCore/Reports/HTMLReport.swift

```swift
/// Self-contained HTML report (inline CSS, print rules, inline SVG marks instead of emoji).
public enum HTMLReport
    public static func escape(_ s: String) -> String
    public static func render(_ doc: ReportDocument) -> String
```

## Sources/CheckupCore/Reports/PDFReport.swift

```swift
/// Core Graphics PDF writer with the shared header / footer / pagination, so every report looks the same.
/// Always renders with light colours.
public enum PDFReport
    /// A4, or US Letter where the locale uses it.
    public static var pageSize: CGSize
    public enum RenderError: Error
    public static func render(_ doc: ReportDocument, to url: URL, author: String = "Mac Checkup") throws
/// Save helpers shared by every exporting page.
public enum ReportExporter
    public enum Kind: String
    /// "MacCheckup_<name>_yyyyMMdd_HHmm.<ext>" in the effective report folder.
    public static func defaultURL(name: String, kind: Kind, date: Date = Date()) -> URL
    public static func askDestination(name: String, kind: Kind) -> URL?
    public static func write(_ doc: ReportDocument, kind: Kind, to url: URL) throws
    public static func reveal(_ url: URL)
    /// CSV line with RFC 4180 quoting.
    public static func csvLine(_ fields: [String]) -> String
```

## Sources/CheckupCore/Reports/ReportModel.swift

```swift
public struct ReportRow: Sendable
    public var label: String
    public var value: String
    public var severity: Severity?
    public init(_ label: String, _ value: String, severity: Severity? = nil)
public struct ReportTable: Sendable
    public var headers: [String]
    public var rows: [[String]]
    public init(headers: [String], rows: [[String]])
/// Vector drawing embedded in a PDF section (illustration, chart). Drawn with Core Graphics in a
/// flipped-free PDF coordinate space: origin bottom-left of `rect`. HTML output skips figures unless `svg` is set.
public struct ReportFigure: @unchecked Sendable
    public var height: CGFloat
    public var draw: (CGContext, CGRect) -> Void
    public var svg: String?
    public init(height: CGFloat, svg: String? = nil, draw: @escaping (CGContext, CGRect) -> Void)
/// One block of a report. Every module contributes sections through its ModuleDescriptor.
public struct ReportSection: Identifiable, Sendable
    public var id: String
    public var title: String
    public var severity: Severity?
    public var summary: String?
    public var rows: [ReportRow]
    public var table: ReportTable?
    public var notes: [String]
    public var figure: ReportFigure?
    public var duration: TimeInterval?
    public init(id: String, title: String, severity: Severity? = nil, summary: String? = nil, rows: [ReportRow] = [], table: ReportTable? = nil, notes: [String] = [], figure: ReportFigure? = nil, duration: TimeInterval? = nil)
public struct ReportDocument: Sendable
    public var title: String
    public var subtitle: String?
    public var generated: Date
    public var overall: (text: String, severity: Severity)?
    public var sections: [ReportSection]
    public init(title: String, subtitle: String? = nil, generated: Date = Date(), overall: (text: String, severity: Severity)? = nil, sections: [ReportSection])
    /// Plain-text version ("Copy report", diagnostic package files).
    public var plainText: String
/// Workshop branding (Settings > "Include service details in reports"). Empty name = unbranded.
public enum ReportBranding
    public static func headerLine(settings s: AppSettings) -> String?
    public static var headerLine: String?
    public static func footer(settings s: AppSettings) -> String
    public static var footer: String
```

## Sources/CheckupCore/Sensors/HostStats.swift

```swift
/// Public-API readers (safe mode uses only these): CPU load, memory, network and disk counters.
public final class HostStats
    public init()
    /// Forget rate baselines (after wake from sleep) so the next read does not show a false spike or zero.
    public func resetBaselines()
    /// Per-core load in percent since the previous call (empty on the first call).
    public func cpuLoadPerCore() -> [Double]
    /// Pure: load % from two tick arrays [user, system, idle, nice] (wrap-safe).
    public static func load(current: [UInt32], previous: [UInt32]) -> Double
    /// Splits per-core load into (efficiency average, performance average). Efficiency cores come first
    /// in the logical CPU order on Apple silicon.
    public static func clusterLoads(perCore: [Double], efficiencyCores: Int) -> (e: Double?, p: Double?)
    public func memory() -> MemoryStats
    /// Interfaces excluded from the physical total.
    public static func isVirtualInterface(_ name: String) -> Bool
    /// (download, upload) bytes per second since the previous call.
    public func networkRates() -> (down: Double, up: Double)
    public func diskRates() -> (read: Double, write: Double)
    public func gpuStats() -> (utilization: Double?, memoryBytes: UInt64?)
/// AppleSmartBattery reader (nil on desktop Macs).
public enum BatteryReader
    public static func read() -> BatteryState?
    /// Pure parser of the AppleSmartBattery property dictionary (unit-tested).
    public static func parse(_ p: [String: Any]) -> BatteryState?
```

## Sources/CheckupCore/Sensors/IOReportSampler.swift

```swift
/// One flattened IOReport delta channel.
public struct IOReportChannel: Sendable
    public var group: String
    public var subgroup: String
    public var name: String
    public var unit: String
    public var value: Int64?
    public var states: [(name: String, residency: Int64)]
/// Result of one IOReport interval.
public struct IOReportReading: Sendable
    public var interval: TimeInterval = 0
    public var cpuPower: Double?
    public var gpuPower: Double?
    public var anePower: Double?
    public var dramPower: Double?
    public var clusters: [ClusterFrequency] = []
    public var cores: [CoreFrequency] = []
    public var gpuMHz: Double?
    public var gpuActiveRatio: Double?
/// DVFS frequency tables from the `pmgr` node (IODeviceTree:/arm-io/pmgr).
public struct DVFSTables: Sendable
    public var efficiency: [Double] = []   // MHz, ascending
    public var performance: [Double] = []
    public var gpu: [Double] = []
    public var all: [[Double]] = []
    public static let current = DVFSTables.read()
    /// Entries are (frequency, voltage) UInt32 pairs. Frequency is Hz on M1–M3 and kHz on M4+: normalise by magnitude.
    public static func parse(_ data: Data) -> [Double]
    public static func normalizeToMHz(_ raw: Double) -> Double
    /// Table for a channel with `activeStates` non-idle states. Prefers the kind's own table, else any
    /// table with the same length (lowest max for efficiency, highest for performance).
    public func table(for kind: CoreKind, activeStates: Int) -> [Double]
/// Unprivileged power / frequency / residency source (private libIOReport).
public final class IOReportSampler
    public var isAvailable: Bool
    public init?(dvfs: DVFSTables = .current)
    /// Reading since the previous call. nil on the first failure.
    public func read() -> IOReportReading?
    public static func channels(from raw: [[String: Any]]) -> [IOReportChannel]
    /// Joules per unit for an "Energy Model" unit label.
    public static func joules(perUnit label: String) -> Double?
    public static func isIdleState(_ name: String) -> Bool
    /// (average MHz while active, active ratio) from state residencies and a frequency table.
    public static func effectiveFrequency(states: [(name: String, residency: Int64)], table: [Double]) -> (mhz: Double, activeRatio: Double)
    /// Core kind from a channel name: "ECPU0" → efficiency; "PCPU3"/"SCPU1"/"MCPU0" → performance.
    public static func coreKind(channel: String) -> CoreKind?
    /// Pure interpretation of delta channels (unit-tested with fixtures).
    public static func interpret(_ channels: [IOReportChannel], interval dt: TimeInterval, dvfs: DVFSTables) -> IOReportReading
    /// Inventory of every IOReport channel on this Mac (Developer panel; slow).
    public static func allChannelNames() -> [(group: String, subgroup: String, channel: String, unit: String)]
/// HID temperature sensors (private IOHIDEventSystemClient). Unprivileged.
public enum HIDTemperature
    public static func read() -> [TemperatureReading]
```

## Sources/CheckupCore/Sensors/ProcessSampler.swift

```swift
public struct ProcessSample: Identifiable, Sendable
    public var pid: Int32
    public var parentPID: Int32
    public var uid: UInt32
    public var name: String
    public var path: String
    /// Percent of ONE core (can exceed 100), like Activity Monitor. nil when not readable (other users' processes).
    public var cpuPercent: Double?
    public var footprintBytes: UInt64?
    public var diskReadBytes: UInt64?
    public var diskWriteBytes: UInt64?
    /// Cumulative billed energy in nJ (RUSAGE_INFO_V4 ri_billed_energy).
    public var energyNJ: UInt64?
    public var startTime: Date?
    public var id: Int32
/// One row after grouping helpers under their app.
public struct ProcessGroup: Identifiable, Sendable
    public var name: String
    public var bundlePath: String?
    public var pids: [Int32]
    public var cpuPercent: Double
    public var footprintBytes: UInt64
    public var id: String
/// libproc-based process list. Same-user processes give full detail; for others rusage fails (EPERM)
/// and the optional fields stay nil. Keep one instance per consumer so CPU deltas stay consistent.
public final class ProcessSampler
    public init()
    public func sample() -> [ProcessSample]
    /// ".app" bundle path that contains an executable path, if any (outermost bundle, so helpers fold into their app).
    public static func appBundlePath(for executablePath: String) -> String?
    /// Groups processes by owning app bundle (or by name) and sums CPU and memory. Pure, unit-tested.
    public static func group(_ samples: [ProcessSample]) -> [ProcessGroup]
    public static func top(_ groups: [ProcessGroup], by keyPath: KeyPath<ProcessGroup, Double>, count: Int) -> [ProcessGroup]
```

## Sources/CheckupCore/Sensors/RingBuffer.swift

```swift
/// Fixed-capacity ring buffer (oldest values are overwritten). Pure, unit-tested.
public struct RingBuffer<Element>
    public private(set) var count = 0
    public let capacity: Int
    public init(capacity: Int)
    public mutating func append(_ value: Element)
    public mutating func removeAll()
    /// Oldest → newest.
    public var elements: [Element]
    /// Newest `n` values, oldest → newest.
    public func suffix(_ n: Int) -> [Element]
    public var last: Element?
/// Chart scale rules ported from SMD Win (pure, unit-tested).
public enum ChartScale
    /// "Nice" upper bound for a rate/value axis: 1, 2, 2.5, 5 × 10ⁿ at or above `value`, never below `floor`.
    public static func niceMax(_ value: Double, floor: Double = 0) -> Double
    /// Steady temperature scale: ends are multiples of 5 °C, at least 10 °C apart, 2 °C margin.
    public static func temperatureRange(min lo: Double, max hi: Double) -> ClosedRange<Double>
    /// Keeps a scale steady over time: grows at once, shrinks only after the data has stayed inside the
    /// smaller range for `shrinkDelay` seconds.
    public struct SteadyRange
        public private(set) var range: ClosedRange<Double>?
        public var shrinkDelay: TimeInterval = 20
        public init()
        public mutating func update(min lo: Double, max hi: Double, now: Date = Date()) -> ClosedRange<Double>
    /// Downsamples to at most `maxPoints` buckets keeping each bucket's maximum (peaks survive).
    public static func bucketMax(_ values: [Double?], maxPoints: Int) -> [Double?]
```

## Sources/CheckupCore/Sensors/SMC.swift

```swift
/// AppleSMC user client. Reading is unprivileged. Writing needs root: call `write` only from a
/// privileged helper run (see `ModuleDescriptor.helperMain`).
public final class SMC
    public static let shared = SMC()
    public init()
    public var isAvailable: Bool
    public static func fourCC(_ s: String) -> UInt32
    public static func string(fourCC v: UInt32) -> String
    public struct Value: Sendable
        public var key: String
        public var type: String
        public var bytes: [UInt8]
        /// Numeric interpretation, nil for unknown types.
        public var double: Double?
    /// Writes raw bytes to a key. Returns false without root, for unknown keys or when SMC rejects the value.
    public func write(_ key: String, bytes: [UInt8]) -> Bool
    public func read(_ key: String) -> Value?
    public func double(_ key: String) -> Double?
    /// Number of keys (#KEY).
    public var keyCount: Int
    /// Enumerates every key name (a few thousand calls, ~50 ms; cache the result).
    public func allKeys() -> [String]
    /// Pure decoder for SMC data types (unit-tested).
    public static func decode(type: String, bytes: [UInt8]) -> Double?
    /// Fans from FNum / F{i}Ac / F{i}Mn / F{i}Mx. Empty on fanless Macs.
    public func fans() -> [FanReading]
    /// Whole-system power in W (PSTR), when the key exists and is plausible.
    public func systemPower() -> Double? { double("PSTR").flatMap { $0 > 0 && $0 < 1000 ? $0 : nil } }
    /// CPU (processor cores) power in W (PHPC). Fallback for when IOReport's "CPU Energy"
    /// reads zero for unprivileged processes. Not present on every model.
    public func cpuPower() -> Double? { double("PHPC").flatMap { $0 > 0 && $0 < 500 ? $0 : nil } }
    /// DC-in (adapter) power in W (PDTR).
    public func adapterPower() -> Double? { double("PDTR").flatMap { $0 >= 0 && $0 < 1000 ? $0 : nil } }
```

## Sources/CheckupCore/Sensors/SensorHub.swift

```swift
/// Which sensor sources answered on this Mac (Settings > Advanced "Sensor access", Developer panel).
public struct SensorSources: Equatable, Sendable
    public var ioReport = false
    public var hidTemperatureSensors = 0
    public var smc = false
    public var fans = 0
    public var battery = false
    /// True after a start that crashed inside private-API init: only public APIs are used.
    public var safeMode = false
/// Crash guard around the first use of private sensor APIs. A marker file is written before init and
/// removed after the first successful read; if it is still there at the next launch, sensors start in safe mode.
public enum SensorStartGuard
    public static var previousStartCrashed: Bool
    public static func begin()
    public static func end()
    /// "Try sensors again": clears the marker so the next start uses all sources.
    public static func reset()
/// The shared 1 Hz sensor bus. One instance samples every shared source on a utility queue, keeps
/// 60-minute histories and publishes the latest snapshot on the main thread. Feature modules READ
/// from it (`latest`, `history`, `subscribe`) and never sample these sources themselves.
public final class SensorHub: ObservableObject
    public static let shared = SensorHub()
    public static let historyCapacity = 3600
    /// Latest snapshot (main thread). nil until the first read finishes.
    @Published public private(set) var latest: SensorSnapshot?
    /// Number of samples taken so far; views that only need "something changed" observe this.
    @Published public private(set) var sampleCount = 0
    @Published public private(set) var sources = SensorSources()
    public private(set) var isRunning = false
    /// Starts sampling. Safe to call more than once.
    public func start()
    public func stop()
    /// The app shell reports window visibility so background monitoring (Full / Reduced / Off) can apply.
    public func setWindowVisible(_ visible: Bool)
    /// While a stress test or benchmark runs, modules ask for a steady 1 s rate regardless of settings.
    /// Balanced calls: beginBoost() / endBoost().
    public func beginBoost()
    public func endBoost()
    /// Re-reads settings and applies the effective interval. Call after changing update speed.
    public func reschedule()
    /// Pure rule for the sampling interval; nil = paused.
    public static func effectiveInterval(speed: UpdateSpeed, reduceOnBattery: Bool, onBattery: Bool, windowVisible: Bool, background: BackgroundMonitoring, boosted: Bool) -> TimeInterval?
    public static func isOnBattery() -> Bool
    /// History of a standard metric, oldest → newest, nil = no reading at that tick. `last` limits the count.
    public func history(_ key: MetricKey, last: Int = SensorHub.historyCapacity) -> [Double?]
    /// History of one temperature sensor by its name ("PMU tdie3").
    public func temperatureHistory(sensor name: String, last: Int = SensorHub.historyCapacity) -> [Double?]
    /// Clears min/max/charts (Temp & Stress "Reset Min/Max").
    public func resetHistories()
    /// Every new snapshot, delivered off the main thread (benchmarks, loggers, stress safety checks).
    public func subscribe() -> AsyncStream<SensorSnapshot>
    /// Developer panel: every SMC key with decoded value where the type is known.
    public func smcDump() -> [(key: String, type: String, value: Double?)]
/// Min / max / average over a history window, ignoring gaps. Pure.
public struct SeriesStats: Equatable, Sendable
    public var min: Double, max: Double, average: Double, last: Double
    public init?(_ values: [Double?])
/// Holds a power assertion so the Mac does not idle-sleep during a test, benchmark or "Keep awake".
public final class KeepAwake
    public private(set) var isActive = false
    public init(reason: String)
    /// - Parameter display: also keep the display on.
    public func begin(display: Bool = false)
    public func end()
```

## Sources/CheckupCore/Sensors/SensorSnapshot.swift

```swift
public enum TemperatureGroup: String, Codable, Sendable, CaseIterable
    case cpuPerformance, cpuEfficiency, cpu, gpu, storage, battery, ambient, other
public struct TemperatureReading: Codable, Equatable, Sendable, Identifiable
    public var name: String          // sensor's own name, e.g. "PMU tdie3", "NAND CH0 temp"
    public var celsius: Double
    public var group: TemperatureGroup
    public var id: String
    public init(name: String, celsius: Double, group: TemperatureGroup)
public enum CoreKind: String, Codable, Sendable
public struct ClusterFrequency: Codable, Equatable, Sendable
    public var kind: CoreKind
    /// Average frequency of the cluster's cores while they were active, MHz.
    public var mhz: Double
    /// Share of time the cores were running (0…1).
    public var activeRatio: Double
    /// Highest frequency in the cluster's DVFS table, MHz.
    public var maxMHz: Double
    /// Fastest core's active frequency in this interval, MHz.
    public var fastestCoreMHz: Double
public struct CoreFrequency: Codable, Equatable, Sendable
    public var channel: String       // "ECPU0", "PCPU3"
    public var kind: CoreKind
    public var mhz: Double           // 0 when the core was idle for the whole interval
    public var activeRatio: Double
public enum MemoryPressure: Int, Codable, Sendable { case normal = 1, warning = 2, critical = 4
    public var severity: Severity
public struct MemoryStats: Codable, Equatable, Sendable
    public var totalBytes: UInt64 = 0
    /// Activity Monitor's "Memory Used": app + wired + compressed.
    public var usedBytes: UInt64 = 0
    public var appBytes: UInt64 = 0
    public var wiredBytes: UInt64 = 0
    public var compressedBytes: UInt64 = 0
    public var cachedBytes: UInt64 = 0
    public var freeBytes: UInt64 = 0
    public var swapUsedBytes: UInt64 = 0
    public var swapTotalBytes: UInt64 = 0
    public var pressure: MemoryPressure = .normal
    public var pageInsPerSecond: Double = 0
    public var swapInsPerSecond: Double = 0
    public var usedPercent: Double
public struct BatteryState: Codable, Equatable, Sendable
    public var percent: Double
    public var isCharging: Bool
    public var externalConnected: Bool
    public var fullyCharged: Bool
    /// Positive = charging, negative = discharging (W).
    public var watts: Double?
    public var voltage: Double?
    public var cycleCount: Int?
    public var designCycleCount: Int?
    /// AppleRawMaxCapacity ÷ DesignCapacity × 100.
    public var healthPercent: Double?
    public var temperatureCelsius: Double?
    public var minutesRemaining: Int?
    public var adapterWatts: Int?
    public var adapterName: String?
public struct FanReading: Codable, Equatable, Sendable, Identifiable
    public var index: Int
    public var rpm: Double
    public var minRPM: Double?
    public var maxRPM: Double?
    public var id: Int
public enum ThermalPressure: Int, Codable, Sendable { case nominal = 0, fair, serious, critical
    public var severity: Severity { switch self { case .nominal: .ok; case .fair: .info; case .serious: .warning; case .critical: .critical } }
/// One reading of every shared sensor. Optional = this Mac/source does not provide it: hide the row.
public struct SensorSnapshot: Sendable
    public var time = Date()
    public var cpuLoad: Double = 0                 // 0…100, all cores
    public var perCoreLoad: [Double] = []          // index = logical CPU (efficiency cores first)
    public var eClusterLoad: Double?
    public var pClusterLoad: Double?
    public var temperatures: [TemperatureReading] = []
    public var cpuTemp: Double?                    // hottest CPU die sensor
    public var gpuTemp: Double?
    public var ssdTemp: Double?
    public var batteryTemp: Double?
    public var clusters: [ClusterFrequency] = []
    public var cores: [CoreFrequency] = []
    public var gpuMHz: Double?
    public var cpuPower: Double?
    public var gpuPower: Double?
    public var anePower: Double?
    public var dramPower: Double?
    public var systemPower: Double?                // SMC PSTR, measured whole-system power
    public var adapterPower: Double?               // SMC PDTR
    public var gpuLoad: Double?                    // 0…100
    public var gpuMemoryBytes: UInt64?
    public var memory = MemoryStats()
    public var diskReadBps: Double = 0
    public var diskWriteBps: Double = 0
    public var netDownBps: Double = 0
    public var netUpBps: Double = 0
    public var battery: BatteryState?
    public var fans: [FanReading] = []
    public var thermalPressure: ThermalPressure = .nominal
    public var lowPowerMode = false
    public var onBattery = false
    public init()
    public func cluster(_ kind: CoreKind) -> ClusterFrequency? { clusters.first { $0.kind == kind } }
    /// True when the snapshot is older than `maxAge` seconds (show "—"/hide instead of stale numbers).
    public func isStale(maxAge: TimeInterval, now: Date = Date()) -> Bool
/// Keys of the histories SensorHub records (1 point per read, 3600 points).
public enum MetricKey: String, CaseIterable, Sendable
    case cpuLoad, eClusterLoad, pClusterLoad, cpuTemp, gpuTemp, ssdTemp, batteryTemp
    case pClusterMHz, eClusterMHz, gpuMHz
    case cpuPower, gpuPower, anePower, systemPower
    case gpuLoad, memoryUsedPercent, swapUsedBytes
    case diskReadBps, diskWriteBps, netDownBps, netUpBps
    case batteryPercent, batteryWatts, fan0RPM
    public func value(in s: SensorSnapshot) -> Double?
/// Pure classification of a HID/SMC temperature sensor name into a group (unit-tested).
/// Names differ per chip generation, so this matches prefixes/fragments and never a fixed list.
public enum SensorNaming
    public static func group(for name: String) -> TemperatureGroup
    /// Plausibility filter: sensors report 0 or absurd values when unpowered.
    public static func isPlausible(_ celsius: Double) -> Bool
```

## Sources/CheckupCore/Settings/AppSettings.swift

```swift
public enum TemperatureUnit: String, Codable, CaseIterable, Sendable
public enum ThemeChoice: String, Codable, CaseIterable, Sendable
public enum DensityChoice: String, Codable, CaseIterable, Sendable
public enum UpdateSpeed: String, Codable, CaseIterable, Sendable
    case saver, normal, fast
    /// Seconds between sensor reads.
    public var sensorInterval: TimeInterval { switch self { case .saver: 3; case .normal: 1; case .fast: 0.5 } }
    public var networkInterval: TimeInterval { switch self { case .saver: 5; case .normal: 2; case .fast: 1 } }
    public var powerInterval: TimeInterval { switch self { case .saver: 30; case .normal: 10; case .fast: 5 } }
public enum BackgroundMonitoring: String, Codable, CaseIterable, Sendable
public enum CloseAction: String, Codable, CaseIterable, Sendable
public enum SearchProvider: String, Codable, CaseIterable, Sendable
    case google, duckDuckGo
    public func url(for query: String) -> URL?
public enum ChartColorMode: String, Codable, CaseIterable, Sendable
/// All shared settings. Module-private settings go into `module` (see SettingsStore.value/setValue),
/// so feature modules never need to change this type.
public struct AppSettings: Codable, Equatable, Sendable
    public static let currentSchema = 1
    public static let marker = "com.maccheckup.settings"
    public var appID: String = AppSettings.marker
    public var schemaVersion: Int = AppSettings.currentSchema
    public var language: String = "en"
    public var languageManuallySet: Bool = false
    public var temperatureUnit: TemperatureUnit = .celsius
    public var closeAction: CloseAction = .quit
    public var backgroundMonitoring: BackgroundMonitoring = .full
    public var snapshotAfterStress: Bool = false
    public var theme: ThemeChoice = .system
    /// "system" or one of AccentPreset raw values or "#RRGGBB".
    public var accent: String = "system"
    public var translucency: Double = 0.5
    public var density: DensityChoice = .auto
    public var animations: Bool = true
    public var sounds: Bool = true
    public var backgroundReactsToProblems: Bool = true
    public var chartColorMode: ChartColorMode = .accent
    public var chartFill: Bool = true
    public var chartGridlines: Bool = false
    public var notificationsEnabled: Bool = true
    public var hideRepeatedNotifications: Bool = false
    /// nil = Auto (see ThermalLimits).
    public var cpuTempLimit: Int? = nil
    public var gpuTempLimit: Int? = nil
    public var updateSpeed: UpdateSpeed = .normal
    public var reduceOnBattery: Bool = true
    public var searchProvider: SearchProvider = .google
    public var sensorLogging: Bool = false
    public var sensorSharing: Bool = false
    public var reportFolder: String? = nil
    public var workshopMode: Bool = false
    public var workshopName: String = ""
    public var workshopPhone: String = ""
    public var workshopAddress: String = ""
    public var pingHost: String = "8.8.8.8"
    public var pingBackgroundTracking: Bool = false
    public var electricityPrice: Double = 0.25
    public var currency: String = "EUR"
    public var welcomeShown: Bool = false
    public var healthLastSeverity: Severity = .notTested
    public var healthLastRun: Date? = nil
    /// Module-owned values, keyed "<module>.<name>".
    public var module: [String: JSONValue] = [:]
    public init()
    /// Tolerant decoding: unknown keys are ignored, missing or invalid keys keep their defaults.
    public init(from decoder: Decoder) throws
    /// Puts out-of-range values back to their defaults. Never wipes user choices that are valid.
    public mutating func validate()
    public static func isHexColor(_ s: String) -> Bool
public enum AccentPreset: String, CaseIterable, Sendable
    case blue, purple, teal, green, orange, red
    public var hex: String
/// Resolved temperature limits. Apple silicon runs hotter than PC parts by design, so Auto is
/// warn 95 °C / critical 105 °C for CPU and GPU die sensors. A manual limit L gives warn L-10 / critical L.
public struct ThermalLimits: Equatable, Sendable
    public static let autoCritical = 105.0
    public var warning: Double
    public var critical: Double
    public static func resolve(manual: Int?) -> ThermalLimits
    public static var cpu: ThermalLimits
    public static var gpu: ThermalLimits
    public func severity(for celsius: Double) -> Severity
```

## Sources/CheckupCore/Settings/SettingsStore.swift

```swift
/// Observable settings store backed by settings.json in the data folder (atomic writes, tolerant load).
/// Feature modules read shared values from `settings` and keep their own values through `value(_:default:)`.
public final class SettingsStore: ObservableObject
    public static let shared = SettingsStore(url: AppPaths.file("settings.json"))
    @Published public private(set) var settings: AppSettings
    public let url: URL
    public init(url: URL)
    /// Changes settings and saves. Call on the main thread from UI code.
    public func update(_ change: (inout AppSettings) -> Void)
    public func save()
    /// Blocks until pending writes are on disk (used before relaunch and in tests).
    public func flush() { writeQueue.sync {} }
    public func value<T: Codable>(_ key: String, default defaultValue: T) -> T
    public func setValue<T: Codable>(_ key: String, _ value: T?)
    public func export(to destination: URL) throws
    public enum ImportError: Error
    /// Validates that the file really is a Mac Checkup settings file, then replaces the current settings.
    public func importSettings(from source: URL) throws
    public func resetToDefaults()
```

## Sources/CheckupCore/UI/Components.swift

```swift
/// Small coloured state word ("Normal", "Hot", "Needs attention").
public struct StatusPill: View
    public init(_ text: String, severity: Severity)
    public var body: some View
/// Status dot (LED).
public struct StatusDot: View
    public init(_ severity: Severity, size: CGFloat = 8)
    public var body: some View
/// Card with a title, optional subtitle and trailing accessory. `alert` outlines the card in a status colour.
public struct SectionCard<Accessory: View, Content: View>: View
    public init(_ title: String? = nil, subtitle: String? = nil, alert: Severity? = nil, @ViewBuilder accessory: () -> Accessory, @ViewBuilder content: () -> Content)
    public var body: some View
public extension SectionCard where Accessory == EmptyView
/// Label + value line used in detail columns. Rows whose value is nil are not rendered at all.
public struct FactRow: View
    public init(_ label: String, _ value: String?, severity: Severity? = nil)
    public var body: some View
/// One metric line: label, big value, sparkline and optional status pill.
public struct MetricRow: View
    public init(label: String, value: String, history: [Double?] = [], range: ClosedRange<Double>? = nil, pill: (text: String, severity: Severity)? = nil)
    public var body: some View
/// Problems-first list. Empty list shows the "all good" line instead.
public struct ProblemList: View
    public init(_ problems: [Problem], allGoodText: String, limit: Int? = nil)
    public var body: some View
/// Standard rendering of loading / empty / error / no-permission states.
public struct StateView: View
    public enum Kind
    public init(_ kind: Kind)
    public var body: some View
public extension LoadState
/// Page header: title, subtitle and trailing buttons. Every page starts with one.
public struct PageHeader<Trailing: View>: View
    public init(_ title: String, subtitle: String? = nil, @ViewBuilder trailing: () -> Trailing)
    public var body: some View
public extension PageHeader where Trailing == EmptyView
/// Segmented block bar (SMD Win style) for a 0…1 fraction.
public struct BlockBar: View
    public init(fraction: Double, blocks: Int = 10, color: Color = .accentColor)
    public var body: some View
/// Confirmation used before EVERY system change: lists exactly what will change, default button is Cancel.
public enum Confirm
    public static func ask(title: String, message: String, details: [String] = [], confirmTitle: String, destructive: Bool = false) -> Bool
    public static func inform(title: String, message: String)
```

## Sources/CheckupCore/UI/ScaffoldPlaceholder.swift

```swift
/// Placeholder body used by the scaffold until a module is implemented. Implementers replace the
/// page body; this view stays in core for pages that are intentionally informational.
public struct ScaffoldPlaceholder: View
    public init(title: String, schema: String)
    public var body: some View
```

## Sources/CheckupCore/UI/Sparkline.swift

```swift
/// Canvas line chart for 1 Hz histories: smooth line, optional fill, gaps where values are nil,
/// optional gridlines and hover read-out. Cheap enough for many charts refreshing every second.
public struct Sparkline: View
    /// - Parameters:
    ///   - range: fixed Y range; nil = auto from data (never flatter than 1 unit).
    ///   - hoverFormat: when set, hovering shows the value and its age ("-12s" / "now").
    public init(values: [Double?], range: ClosedRange<Double>? = nil, color: Color? = nil, fill: Bool = true, gridlines: Bool = false, hoverFormat: ((Double) -> String)? = nil)
    public var body: some View
    /// Pure: Y range used for drawing.
    public static func resolvedRange(values: [Double?], fixed: ClosedRange<Double>?) -> ClosedRange<Double>
    /// Pure: point runs split at nil gaps. Newest value sits at the right edge.
    public static func segments(values: [Double?], size: CGSize, range: ClosedRange<Double>) -> [[CGPoint]]
    /// Catmull-Rom spline through the points.
    public static func smoothPath(_ pts: [CGPoint]) -> Path
/// 270° dial gauge with a value in the middle.
public struct DialGauge: View
    public init(fraction: Double, label: String, severity: Severity? = nil)
    public var body: some View
```

## Sources/CheckupCore/UI/Theme.swift

```swift
/// Colour tokens defined in code (no asset catalog: SwiftPM CLI builds do not compile .xcassets).
public struct Palette: Sendable
    public var ok: Color
    public var info: Color
    public var warning: Color
    public var critical: Color
    public var muted: Color
    public var cardBackground: Color
    public var cardBorder: Color
    public var chartBlue: Color
    public var chartLightBlue: Color
    public var chartGray: Color
    public static let light = Palette( ok: Color(hex: "#1E9E52"), info: Color(hex: "#2F7BF6"), warning: Color(hex: "#D98200"), critical: Color(hex: "#D92D20"), muted: Color(hex: "#6B7280"), cardBackground: Color.white.opacity(0.78), cardBorder: Color.black.opacity(0.08), chartBlue: Color(hex: "#2F7BF6"), chartLightBlue: Color(hex: "#5AA9F8"), chartGray: Color(hex: "#8A8F98"))
    public static let dark = Palette( ok: Color(hex: "#34C76F"), info: Color(hex: "#5B9CFF"), warning: Color(hex: "#F5A524"), critical: Color(hex: "#FF5A4F"), muted: Color(hex: "#9AA1AC"), cardBackground: Color.white.opacity(0.06), cardBorder: Color.white.opacity(0.10), chartBlue: Color(hex: "#5B9CFF"), chartLightBlue: Color(hex: "#7CC0FF"), chartGray: Color(hex: "#9AA1AC"))
    public static func current(_ scheme: ColorScheme) -> Palette
    public func color(for severity: Severity) -> Color
public extension Color
/// Theme values derived from settings; injected by the app root with `.environment(\.theme, …)`.
public struct Theme: Equatable
    public var accent: Color
    /// Colour for charts: the accent, unless it looks like a status colour (then charts stay blue).
    public var chart: Color
    /// 0.9 for compact density, 1.0 standard. Multiply paddings and font sizes by it.
    public var scale: CGFloat
    public var animations: Bool
    public init(accent: Color = .accentColor, chart: Color = Color(hex: "#2F7BF6"), scale: CGFloat = 1, animations: Bool = true)
    public static func resolve(settings s: AppSettings, scheme: ColorScheme, screenHeight: CGFloat?, reduceMotion: Bool) -> Theme
    /// Pure: red / orange / yellow / green hues read as status colours (unit-tested).
    public static func looksLikeStatusColor(hex: String) -> Bool
public extension EnvironmentValues
/// Vibrancy background (analog of Mica); alpha from the "Window translucency" setting.
public struct VisualEffectBackground: NSViewRepresentable
    public var material: NSVisualEffectView.Material
    public init(material: NSVisualEffectView.Material = .underWindowBackground)
    public func makeNSView(context: Context) -> NSVisualEffectView
    public func updateNSView(_ v: NSVisualEffectView, context: Context)
```
