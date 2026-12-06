import SwiftUI
import CheckupCore

/// Module descriptor wired into the app shell. Implementation schema: docs/schemas/thermal-stress.md
public enum ThermalModule {
    public static let id = "thermal-stress"

    public static let descriptor: ModuleDescriptor = {
        LanguageStore.shared.register(bundle: .module)
        var m = ModuleDescriptor(id: id)
        m.pages = [
            PageDescriptor(id: .thermal, group: .overview, order: 2, symbol: "thermometer.medium",
                           title: { L.s("core.page.thermal", "Thermal") },
                           keywords: { [L.s("thermal.kw.stress", "stress test"), L.s("thermal.kw.temp", "temperature"), L.s("thermal.kw.fans", "fans"),
                                        L.s("thermal.kw.throttle", "throttling"), L.s("thermal.kw.energy", "Low Power Mode"), "CPU", "GPU"] }) { ThermalPage() },
        ]
        m.windows = [
            WindowDescriptor(id: "fan-control", title: { L.s("thermal.window.fan-control", "Fan Control") },
                             defaultSize: CGSize(width: 560, height: 620)) { value in FanControlWindow(value: value) },
        ]
        m.healthChecks = ThermalHealth.checks
        m.reportSections = { await ThermalHealth.reportSections() }
        m.diagnostics = ThermalHealth.diagnostics
        m.onLaunch = { onLaunch() }
        m.onTerminate = { onTerminate() }
        m.helperMain = { args in FanHelper.main(args) }
        return m
    }()

    @MainActor
    static func onLaunch() {
        ChangeJournal.shared.registerReverter(kind: EnergyMode.journalKind) { rec in await EnergyMode.revert(rec) }
        ChangeJournal.shared.registerReverter(kind: FanController.journalKind) { _ in
            let r = await CommandRunner.runAdmin(script: FanController.script(for: [["fan", "auto"]]),
                                                 prompt: L.s("thermal.fan.prompt.auto", "Mac Checkup wants to return the fans to automatic control."))
            return r.ok
        }
        DiskLoadWorker.cleanupLeftovers()
        ThermalStore.shared.start()
        _ = StressController.shared
        _ = FanController.shared
        // Temporary changes left by a crash: offer to restore them once the window is up.
        let leftovers = ChangeJournal.shared.records(module: id).filter(\.temporary)
        if !leftovers.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                let ok = Confirm.ask(title: L.s("thermal.restore.title", "Restore settings from the last session?"),
                                     message: L.s("thermal.restore.text", "Mac Checkup stopped without restoring these temporary changes. Restoring asks for an administrator password."),
                                     details: leftovers.map(\.title), confirmTitle: L.s("thermal.restore.confirm", "Restore"))
                guard ok else { return }
                Task { for rec in leftovers { _ = await ChangeJournal.shared.revert(rec.id) } }
            }
        }
    }

    /// Quit: stop tests, then restore fans and temporary energy modes with ONE password prompt.
    @MainActor
    static func onTerminate() {
        StressController.shared.terminate()
        let temps = ChangeJournal.shared.records(module: id).filter(\.temporary)
        guard !temps.isEmpty,
              let script = TemporaryRestore.script(for: temps, customText: CommandRunner.runSync("/usr/bin/pmset", ["-g", "custom"], timeout: 5).stdout) else { return }
        var source = "do shell script \(CommandRunner.appleScriptQuote(script))"
        source += " with prompt \(CommandRunner.appleScriptQuote(L.s("thermal.restore.quitprompt", "Mac Checkup is quitting and wants to restore the fans and energy mode.")))"
        source += " with administrator privileges"
        let r = CommandRunner.runSync("/usr/bin/osascript", ["-e", source], timeout: 120)
        if r.exitCode == 0 && !r.timedOut {
            for rec in temps { ChangeJournal.shared.forget(key: rec.key) }
            ActivityLog.shared.add(tool: L.s("thermal.activity.restore", "Temperatures & Stress"), note: L.s("thermal.restore.done", "Temporary changes restored at quit"))
        } else {
            AppLog.warning("thermal-stress: temporary changes not restored at quit; offered again at next start")
        }
    }
}

/// Builds the one combined restore script for temporary fan and energy records (pure, unit-tested).
enum TemporaryRestore {
    static func script(for records: [ChangeRecord], customText: String) -> String? {
        var parts: [String] = []
        let usesPM = EnergyMode.usesPowerModeKey(custom: customText)
        let current = EnergyMode.parse(pmsetCustom: customText)
        for r in records where r.temporary {
            switch r.kind {
            case FanController.journalKind:
                parts.append(PrivilegedHelper.command(module: ThermalModule.id, arguments: ["fan", "auto"]))
            case EnergyMode.journalKind:
                guard let source = r.original["source"]?.stringValue, let raw = r.original["mode"]?.doubleValue,
                      let mode = EnergyModeValue(rawValue: Int(raw)), current[source] != mode else { continue }
                parts.append(EnergyMode.command(mode, source: source, usesPowerMode: usesPM))
            default: continue
            }
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ; ")
    }
}

/// Health checks, report section and diagnostics contributed by this module.
enum ThermalHealth {
    static let checks: [HealthCheckDefinition] = [
        HealthCheckDefinition(id: "thermal.temps", group: .hardware, order: 10, title: { L.s("thermal.health.temps", "Temperatures now") }, timeout: 8) {
            temperatureCheck(await latestSnapshot(), cpu: ThermalLimits.cpu, gpu: ThermalLimits.gpu)
        },
        HealthCheckDefinition(id: "thermal.stress", group: .hardware, order: 11, title: { L.s("thermal.health.stress", "Last stress test") }, timeout: 5) {
            stressCheck(latestRecord(), now: Date())
        },
        HealthCheckDefinition(id: "thermal.fans", group: .hardware, order: 12, title: { L.s("thermal.health.fans", "Fans") }, timeout: 8) {
            fanCheck(await latestSnapshot(), hasFans: MachineInfo.current.hasFans, limits: ThermalLimits.cpu)
        },
    ]

    static func latestSnapshot() async -> SensorSnapshot? {
        for _ in 0..<6 {
            if let s = await MainActor.run(body: { SensorHub.shared.latest }) { return s }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        return nil
    }

    static func latestRecord() -> TestRecord? {
        ["cpu-stress", "gpu-stress", "system-stress"].compactMap { TestResultStore.shared.latest(kind: $0) }.max { $0.date < $1.date }
    }

    // Pure verdicts (unit-tested).

    static func temperatureCheck(_ s: SensorSnapshot?, cpu: ThermalLimits, gpu: ThermalLimits) -> HealthCheckResult {
        let title = L.s("thermal.health.temps", "Temperatures now")
        guard let s, s.cpuTemp != nil || s.gpuTemp != nil else {
            return HealthCheckResult(id: "thermal.temps", group: .hardware, title: title, severity: .notTested,
                                     summary: L.s("thermal.health.notemps", "This Mac does not report chip temperatures right now."))
        }
        let sev = Severity.worst([s.cpuTemp.map { cpu.severity(for: $0) }, s.gpuTemp.map { gpu.severity(for: $0) }, s.thermalPressure.severity].compactMap { $0 })
        var parts: [String] = []
        if let t = s.cpuTemp { parts.append(L.s("thermal.health.cpu", "processor {0}", Format.temperature(t))) }
        if let t = s.gpuTemp { parts.append(L.s("thermal.health.gpu", "graphics {0}", Format.temperature(t))) }
        let summary = sev >= .warning
            ? L.s("thermal.health.hot", "Running hot: {0}.", parts.joined(separator: ", "))
            : L.s("thermal.health.normal", "Normal: {0}.", parts.joined(separator: ", "))
        return HealthCheckResult(id: "thermal.temps", group: .hardware, title: title, severity: sev, summary: summary,
                                 advice: sev >= .warning ? L.s("thermal.health.hot.advice", "Close heavy apps, keep the vents free and check Top processes on the Temperatures page.") : nil,
                                 actionTitle: L.s("thermal.health.open", "Open Temperatures"), action: .page(PageID.thermal.rawValue, target: "sensors"))
    }

    static func stressCheck(_ r: TestRecord?, now: Date) -> HealthCheckResult {
        let title = L.s("thermal.health.stress", "Last stress test")
        let action = JumpAction.page(PageID.thermal.rawValue, target: "stress")
        let run = L.s("thermal.health.run", "Run a stress test")
        guard let r, now.timeIntervalSince(r.date) <= 90 * 86_400 else {
            return HealthCheckResult(id: "thermal.stress", group: .hardware, title: title, severity: .notTested,
                                     summary: L.s("thermal.health.nostress", "No stress test in the last 90 days."), actionTitle: run, action: action)
        }
        let old = now.timeIntervalSince(r.date) > 30 * 86_400
        let tag = old ? L.s("thermal.health.oldtag", "OLD TEST") : nil
        let when = Format.date(r.date)
        if !r.passed || r.integrityErrors > 0 {
            return HealthCheckResult(id: "thermal.stress", group: .hardware, title: title, severity: .critical,
                                     summary: L.s("thermal.health.stressfail", "The stress test on {0} found {1} calculation errors or a graphics failure.", when, r.integrityErrors),
                                     advice: L.s("thermal.health.stressfail.advice", "Run the test again. If errors repeat, run Apple Diagnostics (hold the power button at start-up) and contact Apple."),
                                     actionTitle: run, action: action, tag: tag)
        }
        if r.note == "stopped-for-safety" {
            return HealthCheckResult(id: "thermal.stress", group: .hardware, title: title, severity: .warning,
                                     summary: L.s("thermal.health.stresssafety", "The stress test on {0} was stopped because the chip got too hot.", when),
                                     advice: L.s("thermal.health.stresssafety.advice", "Check that the vents are free and the fans turn, then test again."),
                                     actionTitle: run, action: action, tag: tag)
        }
        let throttled = r.throttledPercent ?? 0
        let sev: Severity = throttled >= 30 ? .warning : .ok
        var summary = L.s("thermal.health.stressok", "Passed on {0}: {1} without calculation errors.", when, Format.duration(r.durationSeconds))
        if let t = r.maxTemperature { summary += " " + L.s("thermal.health.stressmax", "Highest temperature {0}.", Format.temperature(t)) }
        if throttled >= 1 { summary += " " + L.s("thermal.health.stressthrottle", "Throttled {0} of the time.", Format.percent(throttled)) }
        return HealthCheckResult(id: "thermal.stress", group: .hardware, title: title, severity: sev, summary: summary,
                                 advice: sev == .warning ? L.s("thermal.health.stressthrottle.advice", "The Mac slowed down a lot to stay cool. Keep the vents free; on a fan Mac, dust can be the cause.") : nil,
                                 actionTitle: run, action: action, tag: tag)
    }

    static func fanCheck(_ s: SensorSnapshot?, hasFans: Bool, limits: ThermalLimits) -> HealthCheckResult {
        let title = L.s("thermal.health.fans", "Fans")
        guard let s else {
            return HealthCheckResult(id: "thermal.fans", group: .hardware, title: title, severity: .notTested,
                                     summary: L.s("thermal.health.nofanread", "The fans could not be read."))
        }
        if s.fans.isEmpty {
            return HealthCheckResult(id: "thermal.fans", group: .hardware, title: title, severity: hasFans ? .notTested : .ok,
                                     summary: hasFans ? L.s("thermal.health.nofanread", "The fans could not be read.")
                                                      : L.s("thermal.fans.fanless", "This Mac has no fan; it cools passively and slows down when hot."))
        }
        let hot = (s.cpuTemp ?? 0) >= limits.warning
        if hot, let stopped = s.fans.first(where: { $0.rpm < 1 }) {
            return HealthCheckResult(id: "thermal.fans", group: .hardware, title: title, severity: .warning,
                                     summary: L.s("thermal.health.fanstopped", "Fan {0} reports 0 RPM while the processor is hot ({1}).", stopped.index + 1, Format.temperature(s.cpuTemp ?? 0)),
                                     advice: L.s("thermal.health.fanstopped.advice", "Listen for the fan under load. If it never turns, have the Mac checked."),
                                     actionTitle: L.s("thermal.health.open", "Open Temperatures"), action: .page(PageID.thermal.rawValue, target: "sensors"))
        }
        let list = s.fans.map { SensorUnit.rpm.format($0.rpm) }.joined(separator: ", ")
        return HealthCheckResult(id: "thermal.fans", group: .hardware, title: title, severity: .ok,
                                 summary: L.s("thermal.health.fansok", "{0} fans working: {1}.", s.fans.count, list))
    }

    static func reportSections() async -> [ReportSection] {
        let s = await latestSnapshot()
        var rows: [ReportRow] = []
        if let s {
            if let t = s.cpuTemp { rows.append(ReportRow(L.s("thermal.row.cputemp", "CPU (hottest sensor)"), Format.temperature(t), severity: ThermalLimits.cpu.severity(for: t))) }
            if let t = s.gpuTemp { rows.append(ReportRow(L.s("thermal.row.gputemp", "GPU (hottest sensor)"), Format.temperature(t), severity: ThermalLimits.gpu.severity(for: t))) }
            if let t = s.ssdTemp { rows.append(ReportRow(L.s("thermal.row.ssdtemp", "SSD (hottest sensor)"), Format.temperature(t))) }
            if let w = s.cpuPower { rows.append(ReportRow(L.s("thermal.row.cpupower", "CPU power"), Format.watts(w))) }
            if let w = s.systemPower { rows.append(ReportRow(L.s("thermal.row.syspower", "Whole Mac (measured)"), Format.watts(w))) }
            rows.append(ReportRow(L.s("thermal.fact.pressure", "Thermal pressure"), ThrottleDetector.pressureName(s.thermalPressure), severity: s.thermalPressure.severity))
            for f in s.fans { rows.append(ReportRow(L.s("thermal.row.fan", "Fan {0}", f.index + 1), SensorUnit.rpm.format(f.rpm))) }
            if s.fans.isEmpty && !MachineInfo.current.hasFans { rows.append(ReportRow(L.s("thermal.fans.title", "Fans"), L.s("thermal.report.fanless", "none (passive cooling)"))) }
        }
        let check = temperatureCheck(s, cpu: .cpu, gpu: .gpu)
        var sections = [ReportSection(id: "thermal.now", title: L.s("thermal.report.now", "Temperatures and fans"),
                                      severity: check.severity, summary: check.summary, rows: rows)]
        if let r = StressResultFile.load() {
            var rr = [ReportRow(L.s("thermal.report.test", "Test"), "\(r.plan.kind.label) · \(r.plan.intensity.label)"),
                      ReportRow(L.s("thermal.report.started", "Started"), Format.date(r.started, time: true)),
                      ReportRow(L.s("thermal.report.duration", "Duration"), Format.duration(r.duration)),
                      ReportRow(L.s("thermal.report.errors", "Calculation errors"), String(r.integrityErrors), severity: r.integrityErrors > 0 ? .critical : .ok)]
            if let t = r.maxCPU { rr.append(ReportRow(L.s("thermal.report.maxcpu", "Highest CPU temperature"), Format.temperature(t))) }
            if let t = r.maxGPU { rr.append(ReportRow(L.s("thermal.report.maxgpu", "Highest GPU temperature"), Format.temperature(t))) }
            if let tt = r.throttleText { rr.append(ReportRow(L.s("thermal.report.throttling", "Throttling"), tt)) }
            sections.append(ReportSection(id: "thermal.stress", title: L.s("thermal.result.title", "Last stress test"), severity: r.severity,
                                          summary: r.verdict, rows: rr, duration: r.duration))
        }
        return sections
    }

    static let diagnostics: [DiagnosticContribution] = [
        DiagnosticContribution(id: "thermal.sensors", title: { L.s("thermal.diag.sensors", "Sensor readings") },
                               detail: { L.s("thermal.diag.sensors.detail", "sensors.json: current temperatures, speeds, power, fans and the raw SMC key list") }) { folder, _ in
            let s = await latestSnapshot()
            let dump = SensorHub.shared.smcDump()
            let json = sensorsJSON(s, smc: dump)
            if let data = try? JSONEncoder.pretty.encode(json) { try? data.write(to: folder.appendingPathComponent("sensors.json")) }
        },
        DiagnosticContribution(id: "thermal.stress", title: { L.s("thermal.diag.stress", "Last stress test") },
                               detail: { L.s("thermal.diag.stress.detail", "stress-last.json: result of the last stress test") }) { folder, _ in
            if let r = StressResultFile.load(), let data = try? JSONEncoder.pretty.encode(r) {
                try? data.write(to: folder.appendingPathComponent("stress-last.json"))
            }
        },
    ]

    /// sensors.json content (pure). No serial numbers or personal data are included.
    static func sensorsJSON(_ s: SensorSnapshot?, smc: [(key: String, type: String, value: Double?)]) -> JSONValue {
        var o: [String: JSONValue] = [:]
        func num(_ v: Double?) -> JSONValue { v.map { .number($0) } ?? .null }
        if let s {
            o["time"] = .string(ISO8601DateFormatter().string(from: s.time))
            o["cpuLoad"] = .number(s.cpuLoad)
            o["cpuTemp"] = num(s.cpuTemp); o["gpuTemp"] = num(s.gpuTemp); o["ssdTemp"] = num(s.ssdTemp); o["batteryTemp"] = num(s.batteryTemp)
            o["cpuPower"] = num(s.cpuPower); o["gpuPower"] = num(s.gpuPower); o["anePower"] = num(s.anePower); o["dramPower"] = num(s.dramPower)
            o["systemPower"] = num(s.systemPower); o["adapterPower"] = num(s.adapterPower)
            o["gpuMHz"] = num(s.gpuMHz); o["gpuLoad"] = num(s.gpuLoad)
            o["thermalPressure"] = .number(Double(s.thermalPressure.rawValue))
            o["lowPowerMode"] = .bool(s.lowPowerMode)
            o["temperatures"] = .array(s.temperatures.map { .object(["name": .string($0.name), "celsius": .number($0.celsius), "group": .string($0.group.rawValue)]) })
            o["clusters"] = .array(s.clusters.map { .object(["kind": .string($0.kind.rawValue), "mhz": .number($0.mhz), "active": .number($0.activeRatio), "maxMHz": .number($0.maxMHz)]) })
            o["cores"] = .array(s.cores.map { .object(["channel": .string($0.channel), "mhz": .number($0.mhz), "active": .number($0.activeRatio)]) })
            o["fans"] = .array(s.fans.map { .object(["index": .number(Double($0.index)), "rpm": .number($0.rpm), "min": num($0.minRPM), "max": num($0.maxRPM)]) })
        }
        o["smc"] = .array(smc.map { .object(["key": .string($0.key), "type": .string($0.type), "value": num($0.value)]) })
        return .object(o)
    }
}

extension JSONEncoder {
    static var pretty: JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }
}
