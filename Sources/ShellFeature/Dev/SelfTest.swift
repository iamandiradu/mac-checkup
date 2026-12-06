import Foundation
import CheckupCore

struct SelfTestItem: Identifiable, Equatable {
    var id: String
    var title: String
    var severity: Severity
    var detail: String
}

/// Quick self-test (Developer panel, diagnostic package): data folder, settings, sensors, modules,
/// language packs, command runner, swallowed errors and main-thread stalls.
enum SelfTest {
    static func run() async -> [SelfTestItem] {
        var items: [SelfTestItem] = []
        items.append(dataFolder())
        items.append(settingsRoundTrip())
        let sources = await MainActor.run { SensorHub.shared.sources }
        items.append(contentsOf: sensorItems(sources, machine: MachineInfo.current))
        items.append(contentsOf: moduleItems(ModuleRegistry.shared.modules.map(ModuleShape.init)))
        items.append(languageItem())
        items.append(await commandRunner())
        items.append(swallowed(AppLog.swallowedSummary))
        items.append(SelfTestItem(id: "stalls", title: "Main-thread stalls", severity: StallWatchdog.shared.stallCount > 5 ? .info : .ok,
                                  detail: StallWatchdog.shared.stallCount == 0 ? "none this session"
                                  : "\(StallWatchdog.shared.stallCount), longest \(Int(StallWatchdog.shared.longest * 1000)) ms"))
        return items
    }

    /// Worst severity of the items, ignoring "not tested". Pure.
    static func summary(_ items: [SelfTestItem]) -> Severity {
        let list = items.map(\.severity).filter { $0 != .notTested }
        return list.isEmpty ? .notTested : Severity.worst(list)
    }

    /// Counts per severity, for the one-line summary. Pure.
    static func counts(_ items: [SelfTestItem]) -> [Severity: Int] {
        Dictionary(grouping: items, by: \.severity).mapValues(\.count)
    }

    static func text(_ items: [SelfTestItem]) -> String {
        var lines = ["Mac Checkup self-test", "Version \(AppVersion.display) · \(MachineInfo.current.modelIdentifier) · \(MachineInfo.current.chipName)",
                     "Date \(ISO8601DateFormatter().string(from: Date()))", "Result: \(label(summary(items)))", ""]
        for i in items { lines.append("[\(label(i.severity))] \(i.title): \(i.detail)") }
        return lines.joined(separator: "\n")
    }

    static func label(_ s: Severity) -> String {
        switch s { case .notTested: "SKIP"; case .ok: "OK"; case .info: "INFO"; case .warning: "WARN"; case .critical: "FAIL" }
    }

    // MARK: Individual checks

    static func dataFolder() -> SelfTestItem {
        let ok = AppPaths.isWritableDirectory(AppPaths.dataRoot)
        return SelfTestItem(id: "data", title: "Data folder writable", severity: ok ? .ok : .critical,
                            detail: AppPaths.dataRoot.path + (AppPaths.isPortable ? " (portable)" : ""))
    }

    static func settingsRoundTrip() -> SelfTestItem {
        var s = AppSettings()
        s.accent = "#123456"; s.cpuTempLimit = 95; s.module["shell-settings.selftest"] = .bool(true)
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        let ok = (try? dec.decode(AppSettings.self, from: enc.encode(s))) == s
        return SelfTestItem(id: "settings", title: "Settings round-trip", severity: ok ? .ok : .critical,
                            detail: ok ? "encode/decode identical" : "decoded settings differ")
    }

    /// Pure: sensor-source expectations for this kind of Mac.
    static func sensorItems(_ s: SensorSources, machine: MachineInfo) -> [SelfTestItem] {
        sensorItems(s, hasBattery: machine.hasBattery, hasFans: machine.hasFans)
    }

    static func sensorItems(_ s: SensorSources, hasBattery: Bool, hasFans: Bool) -> [SelfTestItem] {
        var out = [
            SelfTestItem(id: "sensor.safe", title: "Sensor safe mode", severity: s.safeMode ? .warning : .ok, detail: s.safeMode ? "on (previous start crashed)" : "off"),
            SelfTestItem(id: "sensor.ioreport", title: "IOReport", severity: s.ioReport ? .ok : .warning, detail: s.ioReport ? "available" : "not available"),
            SelfTestItem(id: "sensor.hid", title: "HID temperature sensors", severity: s.hidTemperatureSensors > 0 ? .ok : .warning, detail: "\(s.hidTemperatureSensors) sensors"),
            SelfTestItem(id: "sensor.smc", title: "SMC", severity: s.smc ? .ok : .info, detail: s.smc ? "readable" : "not readable"),
        ]
        if hasFans { out.append(SelfTestItem(id: "sensor.fans", title: "Fans", severity: s.fans > 0 ? .ok : .warning, detail: "\(s.fans) fans")) }
        if hasBattery { out.append(SelfTestItem(id: "sensor.battery", title: "Battery", severity: s.battery ? .ok : .warning, detail: s.battery ? "readable" : "not readable")) }
        return out
    }

    /// Minimal shape of a module descriptor (so the sanity check is pure and testable).
    struct ModuleShape {
        var id: String
        var pages: [String]
        var windows: [String]
        var toolbar: [String]
        var healthChecks: [String]
        init(id: String, pages: [String], windows: [String], toolbar: [String], healthChecks: [String]) {
            self.id = id; self.pages = pages; self.windows = windows; self.toolbar = toolbar; self.healthChecks = healthChecks
        }
        init(_ d: ModuleDescriptor) {
            self.init(id: d.id, pages: d.pages.map(\.id.rawValue), windows: d.windows.map(\.id), toolbar: d.toolbar.map(\.id), healthChecks: d.healthChecks.map(\.id))
        }
    }

    /// Pure: unique module ids, page ids, window ids, toolbar ids and health-check ids.
    static func moduleItems(_ modules: [ModuleShape]) -> [SelfTestItem] {
        func dupes(_ list: [String]) -> [String] {
            Dictionary(grouping: list, by: { $0 }).filter { $0.value.count > 1 }.keys.sorted()
        }
        let checks: [(String, String, [String])] = [
            ("modules.ids", "Module ids unique", modules.map(\.id)),
            ("modules.pages", "Page ids unique", modules.flatMap(\.pages)),
            ("modules.windows", "Window ids unique", modules.flatMap(\.windows)),
            ("modules.toolbar", "Toolbar ids unique", modules.flatMap(\.toolbar)),
            ("modules.health", "Health check ids unique", modules.flatMap(\.healthChecks)),
        ]
        var out = checks.map { id, title, list -> SelfTestItem in
            let d = dupes(list)
            return SelfTestItem(id: id, title: title, severity: d.isEmpty ? .ok : .critical,
                                detail: d.isEmpty ? "\(list.count) registered" : "duplicates: " + d.joined(separator: ", "))
        }
        out.append(SelfTestItem(id: "modules.count", title: "Modules registered", severity: modules.isEmpty ? .warning : .ok, detail: "\(modules.count)"))
        return out
    }

    static func languageItem() -> SelfTestItem {
        let store = LanguageStore.shared
        let en = store.keys(for: "en")
        var parts: [String] = []
        var worst = Severity.ok
        for code in LanguageStore.builtIn where code != "en" {
            let missing = en.subtracting(store.keys(for: code)).count
            var mismatch = 0
            for k in en {
                guard let a = store.rawText(k, language: "en"), let b = store.rawText(k, language: code) else { continue }
                if L.placeholders(in: a) != L.placeholders(in: b) { mismatch += 1 }
            }
            if missing > 0 || mismatch > 0 { worst = max(worst, .info) }
            parts.append("\(code): \(missing) missing, \(mismatch) placeholder mismatches")
        }
        return SelfTestItem(id: "languages", title: "Language packs complete", severity: worst, detail: "\(en.count) keys; " + parts.joined(separator: "; "))
    }

    static func commandRunner() async -> SelfTestItem {
        let r = await CommandRunner.run("/usr/bin/true", [], timeout: 5)
        return SelfTestItem(id: "commands", title: "Command runner", severity: r.ok ? .ok : .critical,
                            detail: r.ok ? "/usr/bin/true exited 0" : "exit \(r.exitCode)\(r.launchFailed ? ", launch failed" : "")\(r.timedOut ? ", timed out" : "")")
    }

    /// Pure: swallowed-error counters → one item.
    static func swallowed(_ summary: [String: Int]) -> SelfTestItem {
        let total = summary.values.reduce(0, +)
        let top = summary.sorted { $0.value > $1.value }.prefix(5).map { "\($0.key) ×\($0.value)" }
        return SelfTestItem(id: "swallowed", title: "Ignored errors", severity: total > 50 ? .info : .ok,
                            detail: total == 0 ? "none this session" : "\(total) in \(summary.count) places: " + top.joined(separator: ", "))
    }
}
