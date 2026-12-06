import Foundation
import CheckupCore

/// Health checks (group hardware). Read-only, fast, no prompts.
enum PowerHealthChecks {
    static func all(hasBattery: Bool) -> [HealthCheckDefinition] {
        var list: [HealthCheckDefinition] = []
        if hasBattery {
            list.append(HealthCheckDefinition(id: "power.batteryHealth", group: .hardware, order: 40,
                                              title: { L.s("power.hc.health", "Battery health") }, timeout: 20) { await batteryHealth() })
            list.append(HealthCheckDefinition(id: "power.batteryService", group: .hardware, order: 41,
                                              title: { L.s("power.hc.service", "Battery service recommended") }, timeout: 20) { await batteryService() })
        }
        list.append(HealthCheckDefinition(id: "power.unexpected", group: .hardware, order: 42,
                                          title: { L.s("power.hc.unexpected", "Unexpected shut-downs in the last 30 days") }, timeout: 20) { await unexpected() })
        list.append(HealthCheckDefinition(id: "power.sleepBlocked", group: .hardware, order: 43,
                                          title: { L.s("power.hc.sleepBlocked", "Sleep prevented by an app for a long time") }, timeout: 15) { await sleepBlocked() })
        return list
    }

    static func batteryHealth() async -> HealthCheckResult {
        let title = L.s("power.hc.health", "Battery health")
        guard let b = BatteryParser.read() else {
            return HealthCheckResult(id: "power.batteryHealth", group: .hardware, title: title, severity: .notTested,
                                     summary: L.s("power.hc.noBattery", "No battery was found."))
        }
        let profile = await SystemPowerProfile.read()
        let pct = profile?.maximumCapacityPercent ?? b.healthPercent
        let v = BatteryVerdict.health(maxCapacityPercent: pct, cycles: b.cycleCount, designCycles: b.designCycleCount,
                                      condition: profile?.condition, temperatureC: b.temperatureC)
        guard let pct else {
            return HealthCheckResult(id: "power.batteryHealth", group: .hardware, title: title, severity: .notTested,
                                     summary: L.s("power.health.unknownText", "The battery does not report its design capacity, so its health cannot be worked out."))
        }
        return HealthCheckResult(id: "power.batteryHealth", group: .hardware, title: title, severity: v.severity,
                                 summary: L.s("power.hc.healthSummary", "{0}: holds {1} of its original charge, {2} cycles.", v.headline, Format.percent(pct), b.cycleCount ?? 0),
                                 advice: v.reasons.first.map { $0.explanation },
                                 actionTitle: L.s("power.batt.history", "Battery history"), action: .page(PageID.power.rawValue, target: "battery"))
    }

    static func batteryService() async -> HealthCheckResult {
        let title = L.s("power.hc.service", "Battery service recommended")
        guard let p = await SystemPowerProfile.read(), let c = p.condition else {
            return HealthCheckResult(id: "power.batteryService", group: .hardware, title: title, severity: .notTested,
                                     summary: L.s("power.hc.noCondition", "macOS did not report the battery condition."))
        }
        if p.serviceRecommended {
            return HealthCheckResult(id: "power.batteryService", group: .hardware, title: title, severity: .warning,
                                     summary: L.s("power.hc.serviceYes", "macOS reports the battery condition as \"{0}\".", c),
                                     advice: L.s("power.health.serviceText", "The battery holds much less charge than when new or reports a fault. An Apple Store or authorised service provider can test and replace it."),
                                     actionTitle: L.s("power.openBatterySettings", "Open Battery settings"), action: .url(SettingsPane.battery))
        }
        return HealthCheckResult(id: "power.batteryService", group: .hardware, title: title, severity: .ok,
                                 summary: L.s("power.hc.serviceNo", "macOS reports the battery condition as \"{0}\": no service needed.", c))
    }

    static func unexpected() async -> HealthCheckResult {
        let title = L.s("power.hc.unexpected", "Unexpected shut-downs in the last 30 days")
        let since = Date().addingTimeInterval(-30 * 86400)
        // Fast sources only: stored history, the power log and panic reports (no unified-log query).
        let r = await PowerEnvironment.shell.run(Pmset.path, ["-g", "log"], timeout: 15)
        let logEvents = r.ok ? Pmset.parseLog(r.stdout.components(separatedBy: .newlines).filter(Pmset.isEventLine).joined(separator: "\n")) : []
        let events = PowerTimeline.merge([PowerHistoryLoader.loadStored(), logEvents, PowerHistoryLoader.panicEvents()])
        let n = PowerTimeline.unexpectedCount(events, since: since)
        let sev: Severity = n == 0 ? .ok : n >= 3 ? .critical : .warning
        return HealthCheckResult(id: "power.unexpected", group: .hardware, title: title, severity: sev,
                                 summary: n == 0 ? L.s("power.hist.noCrash", "No unexpected shut-downs in 30 days") : L.s("power.hist.crashes", "{0} unexpected shut-downs in 30 days", n),
                                 advice: n == 0 ? nil : L.s("power.recent.unexpectedText", "The Mac stopped without shutting down properly: power loss, a forced power-off or a crash. Repeated cases point to a hardware, battery or heat problem."),
                                 actionTitle: n == 0 ? nil : L.s("power.recent.open", "Power History"), action: n == 0 ? nil : .window("power-history"))
    }

    static func sleepBlocked() async -> HealthCheckResult {
        let title = L.s("power.hc.sleepBlocked", "Sleep prevented by an app for a long time")
        guard let report = await Pmset.readAssertions() else {
            return HealthCheckResult(id: "power.sleepBlocked", group: .hardware, title: title, severity: .notTested,
                                     summary: L.s("power.awake.unreadable", "The list of sleep requests could not be read (pmset -g assertions did not answer)."))
        }
        let long = longBlockers(report.processes)
        if let first = long.first {
            return HealthCheckResult(id: "power.sleepBlocked", group: .hardware, title: title, severity: .info,
                                     summary: L.s("power.hc.blocked", "{0} has stopped sleep for {1}.", AppNaming.friendly(first.process), Format.duration(first.ageSeconds ?? 0)),
                                     advice: L.s("power.hc.blockedAdvice", "Quit the app when you do not need it, or check what it is doing."),
                                     actionTitle: L.s("power.awake.cardTitle", "What keeps the Mac awake"), action: .page(PageID.power.rawValue, target: "awake"))
        }
        return HealthCheckResult(id: "power.sleepBlocked", group: .hardware, title: title, severity: .ok,
                                 summary: L.s("power.hc.notBlocked", "No app has stopped sleep for more than an hour."))
    }

    /// Pure: non-system sleep blockers held for at least an hour, longest first.
    static func longBlockers(_ list: [PowerAssertion]) -> [PowerAssertion] {
        list.filter { ($0.category == .sleep || $0.category == .screen) && !$0.isRoutineSystem
                      && !PowerCheck.systemProcesses.contains($0.process) && ($0.ageSeconds ?? 0) >= PowerCheck.longHold }
            .sorted { ($0.ageSeconds ?? 0) > ($1.ageSeconds ?? 0) }
    }
}

/// Files added to the diagnostic package.
enum PowerDiagnostics {
    static var all: [DiagnosticContribution] {
        [
            DiagnosticContribution(id: "power.pmset", title: { L.s("power.diag.pmset", "Energy settings and sleep requests") },
                                   detail: { "pmset-custom.txt, pmset-assertions.txt" }) { folder, _ in
                for (file, args) in [("pmset-custom.txt", ["-g", "custom"]), ("pmset-assertions.txt", ["-g", "assertions"])] {
                    let r = await PowerEnvironment.shell.run(Pmset.path, args, timeout: 20)
                    try? (r.stdout + r.stderr).write(to: folder.appendingPathComponent(file), atomically: true, encoding: .utf8)
                }
            },
            DiagnosticContribution(id: "power.events", title: { L.s("power.diag.events", "Starts, stops, sleep and wake history") },
                                   detail: { "power-events.json" }) { folder, redact in
                var events = PowerHistoryLoader.loadStored()
                if redact { events = events.map { e in var e = e; if e.kind == .login || e.kind == .logout { e.detail = "" }; return e } }
                try? AppPaths.writeJSON(events, to: folder.appendingPathComponent("power-events.json"))
            },
            DiagnosticContribution(id: "power.battery", title: { L.s("power.diag.battery", "Battery history") },
                                   detail: { "battery-history.json" }) { folder, _ in
                try? AppPaths.writeJSON(BatteryHistoryStore.shared.all, to: folder.appendingPathComponent("battery-history.json"))
            },
        ]
    }
}
