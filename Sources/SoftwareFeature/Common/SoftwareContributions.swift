import Foundation
import AppKit
import CheckupCore

// MARK: - Health checks

enum RunawayDetector {
    /// Pure: a process uses more than 90 % of a core now AND has averaged more than 90 % over at least 3 minutes.
    static func isRunaway(cpuNow: Double?, cpuSeconds: Double?, age: TimeInterval) -> Bool {
        guard let now = cpuNow, let total = cpuSeconds, age >= 180 else { return false }
        return now > 90 && total / age > 0.9
    }
}

enum SoftwareHealth {
    static let checks: [HealthCheckDefinition] = [
        HealthCheckDefinition(id: "software.login-items", group: .system, order: 40,
                              title: { L.s("soft.hc.login", "Login items") }, timeout: 15) { await loginItems() },
        HealthCheckDefinition(id: "software.background-failing", group: .system, order: 41,
                              title: { L.s("soft.hc.bg", "Background items failing") }, timeout: 15) { await backgroundFailing() },
        HealthCheckDefinition(id: "software.apps", group: .system, order: 42,
                              title: { L.s("soft.hc.apps", "Apps needing Rosetta or unsigned") }, timeout: 20) { await apps() },
        HealthCheckDefinition(id: "software.runaway", group: .system, order: 43,
                              title: { L.s("soft.hc.runaway", "Runaway process") }, timeout: 15) { await runaway() },
    ]

    static func loginItems() async -> HealthCheckResult {
        let items = await LaunchdCollector.collect(includeSystem: false)
        let entries = LoginItemsCollector.launchdEntries(items: items)
        let broken = entries.filter(\.broken).count
        let on = entries.filter(\.enabled).count
        let title = L.s("soft.hc.login", "Login items")
        let action = JumpAction.page(PageID.loginItems.rawValue, target: nil)
        if broken > 0 {
            return HealthCheckResult(id: "software.login-items", group: .system, title: title, severity: .warning,
                                     summary: L.s("soft.hc.login.broken", "{0} startup entries point to files that no longer exist.", broken),
                                     advice: L.s("soft.hc.login.brokenA", "Remove them on the Startup page; they start nothing."),
                                     actionTitle: L.s("soft.prob.show", "Show"), action: action)
        }
        if on > 15 {
            return HealthCheckResult(id: "software.login-items", group: .system, title: title, severity: .info,
                                     summary: L.s("soft.hc.login.many", "{0} background items start by themselves.", on),
                                     advice: L.s("soft.hc.login.manyA", "Turning off the ones you do not need makes login faster. It is reversible."),
                                     actionTitle: L.s("soft.prob.show", "Show"), action: action)
        }
        return HealthCheckResult(id: "software.login-items", group: .system, title: title, severity: .ok,
                                 summary: L.s("soft.hc.login.ok", "{0} background items start by themselves; none is broken.", on))
    }

    static func backgroundFailing() async -> HealthCheckResult {
        let items = await LaunchdCollector.collect(includeSystem: false)
        let fm = FileManager.default
        let problems = items.flatMap { ServiceProblems.evaluate($0, fileExists: fm.fileExists(atPath:)) }.filter { $0.severity >= .warning }
        let title = L.s("soft.hc.bg", "Background items failing")
        if problems.isEmpty {
            return HealthCheckResult(id: "software.background-failing", group: .system, title: title, severity: .ok,
                                     summary: L.s("soft.hc.bg.ok", "No background service is crashing or missing its program."))
        }
        return HealthCheckResult(id: "software.background-failing", group: .system, title: title, severity: .warning,
                                 summary: L.s("soft.hc.bg.bad", "{0} background services keep crashing or miss their program.", problems.count),
                                 advice: problems.first?.title,
                                 actionTitle: L.s("soft.prob.show", "Show"), action: .page(PageID.backgroundItems.rawValue, target: nil))
    }

    static func apps() async -> HealthCheckResult {
        let list = await Task.detached { AppScanner.scan() }.value.filter { !$0.isSystem }
        let intel = list.filter { $0.arch == .intel }.count
        let dead = list.filter { $0.arch == .intel32 }.count
        let unsigned = list.filter { $0.source == .unsigned }.count
        let title = L.s("soft.hc.apps", "Apps needing Rosetta or unsigned")
        let action = JumpAction.page(PageID.applications.rawValue, target: nil)
        if intel + dead + unsigned == 0 {
            return HealthCheckResult(id: "software.apps", group: .system, title: title, severity: .ok,
                                     summary: L.s("soft.hc.apps.ok", "All {0} apps are made for Apple silicon and signed.", list.count))
        }
        return HealthCheckResult(id: "software.apps", group: .system, title: title, severity: dead > 0 ? .warning : .info,
                                 summary: L.s("soft.hc.apps.some", "Intel-only: {0} · cannot open (32-bit): {1} · unsigned: {2}", intel, dead, unsigned),
                                 advice: L.s("soft.hc.apps.advice", "Look for Apple silicon versions of Intel-only apps; remove apps that cannot open."),
                                 actionTitle: L.s("soft.prob.show", "Show"), action: action)
    }

    static func runaway() async -> HealthCheckResult {
        let title = L.s("soft.hc.runaway", "Runaway process")
        let found: [(String, Int32)] = await Task.detached {
            let s = ProcessSampler()
            _ = s.sample()
            usleep(2_000_000)
            let now = Date()
            let ps = PsParser.timeRss(CommandRunner.runSync("/bin/ps", ["-axo", "pid=,time=,rss="], timeout: 5).stdout)
            return s.sample().compactMap { p in
                guard let start = p.startTime else { return nil }
                let secs = ProcInfo.cpuSeconds(p.pid) ?? ps[p.pid]?.cpu
                return RunawayDetector.isRunaway(cpuNow: p.cpuPercent, cpuSeconds: secs, age: now.timeIntervalSince(start)) ? (p.name, p.pid) : nil
            }
        }.value
        if let first = found.first {
            return HealthCheckResult(id: "software.runaway", group: .system, title: title, severity: .warning,
                                     summary: L.s("soft.hc.runaway.bad", "{0} has been using a full processor core for minutes.", first.0),
                                     advice: L.s("soft.hc.runaway.advice", "If it is not doing work you asked for, quit it on the Processes page."),
                                     actionTitle: L.s("soft.prob.show", "Show"), action: .page(PageID.processes.rawValue, target: String(first.1)))
        }
        return HealthCheckResult(id: "software.runaway", group: .system, title: title, severity: .ok,
                                 summary: L.s("soft.hc.runaway.ok", "No process is stuck at full load."))
    }
}

// MARK: - Report

enum SoftwareReport {
    static func sections() async -> [ReportSection] {
        let apps = await Task.detached { AppScanner.scan() }.value.filter { !$0.isSystem }
        let items = await LaunchdCollector.collect(includeSystem: false)
        var out: [ReportSection] = []
        let now = Date()
        let total = apps.compactMap(\.sizeBytes).reduce(0, +)
        let intel = apps.filter { $0.arch == .intel || $0.arch == .intel32 }
        out.append(ReportSection(
            id: "software.apps", title: L.s("soft.rep.apps", "Installed applications"),
            severity: intel.isEmpty ? .ok : .info,
            summary: L.s("soft.rep.apps.sum", "{0} apps installed; {1} Intel-only; {2} not opened for 90+ days.", apps.count, intel.count, apps.filter { AppInsight.isUnused($0, now: now) }.count),
            rows: total > 0 ? [ReportRow(L.s("soft.apps.stat.size", "Used by apps"), Format.bytes(total))] : [],
            table: ReportTable(headers: [L.s("soft.apps.col.app", "Application"), L.s("soft.apps.col.version", "Version"), L.s("soft.app.arch", "Architecture"),
                                         L.s("soft.rep.source", "Source"), L.s("soft.app.lastOpened", "Last opened")],
                               rows: apps.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }.map {
                                   [$0.name, $0.version ?? "", $0.arch.title, $0.source.title, $0.lastUsed.map { Format.date($0) } ?? ""]
                               })))
        let entries = LoginItemsCollector.launchdEntries(items: items)
        out.append(ReportSection(
            id: "software.login", title: L.s("soft.rep.login", "Startup items"),
            severity: entries.contains(where: \.broken) ? .warning : .ok,
            summary: L.s("soft.rep.login.sum", "{0} items start by themselves; {1} are turned off; {2} are broken.", entries.count, entries.filter { !$0.enabled }.count, entries.filter(\.broken).count),
            table: ReportTable(headers: [L.s("soft.login.col.program", "Program"), L.s("soft.login.col.where", "Where"), L.s("soft.login.f.status", "Status")],
                               rows: entries.map { [$0.name, $0.kind.whereText, $0.broken ? L.s("soft.login.missing", "missing") : ($0.enabled ? L.s("soft.login.on", "On at login") : L.s("soft.login.off", "Off"))] })))
        let fm = FileManager.default
        let nonApple = items.filter { !$0.isApple }
        let problems = nonApple.flatMap { ServiceProblems.evaluate($0, fileExists: fm.fileExists(atPath:)) }
        out.append(ReportSection(
            id: "software.launchd", title: L.s("soft.rep.launchd", "Background services of other developers"),
            severity: Severity.worst(problems.map(\.severity) + [.ok]),
            summary: L.s("soft.bg.othersN", "{0} services not part of macOS · {1} running", nonApple.count, nonApple.filter(\.isRunning).count),
            table: ReportTable(headers: [L.s("soft.bg.col.service", "Service"), L.s("soft.bg.col.status", "Status"), L.s("soft.bg.col.starts", "Starts"), L.s("soft.bg.f.developer", "Developer")],
                               rows: nonApple.map { [$0.label, ServiceCard.status($0).0, ServiceCard.startMode($0), $0.vendor ?? ""] }),
            notes: problems.map(\.title)))
        let top: [ProcessSample] = await Task.detached {
            let s = ProcessSampler()
            _ = s.sample()
            usleep(1_000_000)
            return s.sample()
        }.value
        let byCPU = top.sorted { ($0.cpuPercent ?? 0) > ($1.cpuPercent ?? 0) }.prefix(10)
        out.append(ReportSection(
            id: "software.processes", title: L.s("soft.rep.proc", "Top processes"),
            summary: L.s("soft.rep.proc.sum", "{0} processes running.", top.count),
            table: ReportTable(headers: [L.s("soft.proc.col.process", "Process"), L.s("soft.proc.col.pid", "PID"), L.s("soft.proc.col.cpu", "CPU %"), L.s("soft.proc.col.mem", "Memory")],
                               rows: byCPU.map { [$0.name, String($0.pid), $0.cpuPercent.map { Format.number($0, decimals: 1) } ?? "", $0.footprintBytes.map { Format.bytes($0) } ?? ""] })))
        return out
    }
}

// MARK: - Diagnostics

enum SoftwareDiagnostics {
    static let contributions: [DiagnosticContribution] = [
        DiagnosticContribution(id: "software.apps", title: { L.s("soft.diag.apps", "Installed applications") }, detail: { "apps.json" }) { folder, redact in
            let apps = AppScanner.scan().map { a -> InstalledApp in var a = a; if redact { a.id = SoftText.scrubHome(a.id); a.executablePath = a.executablePath.map(SoftText.scrubHome) }; return a }
            write(apps, folder.appendingPathComponent("apps.json"))
        },
        DiagnosticContribution(id: "software.launchd", title: { L.s("soft.diag.launchd", "Background services") }, detail: { "launchd-items.json" }) { folder, redact in
            let items = await LaunchdCollector.collect(includeSystem: true).map { i -> DiagLaunchItem in DiagLaunchItem(i, redact: redact) }
            write(items, folder.appendingPathComponent("launchd-items.json"))
        },
        DiagnosticContribution(id: "software.login", title: { L.s("soft.diag.login", "Startup items") }, detail: { "login-items.json" }) { folder, redact in
            let items = await LaunchdCollector.collect(includeSystem: false)
            var entries = LoginItemsCollector.launchdEntries(items: items)
            if redact { entries = entries.map { var e = $0; e.path = e.path.map(SoftText.scrubHome); e.program = e.program.map(SoftText.scrubHome); e.plistPath = e.plistPath.map(SoftText.scrubHome); e.arguments = e.arguments.map(SoftText.scrubHome); return e } }
            write(entries, folder.appendingPathComponent("login-items.json"))
            let boot = AppPaths.readJSON([BootRecord].self, from: SoftFiles.bootHistory) ?? []
            write(boot, folder.appendingPathComponent("boot-history.json"))
        },
        DiagnosticContribution(id: "software.processes", title: { L.s("soft.diag.proc", "Running processes") }, detail: { "processes.txt" }) { folder, redact in
            let s = ProcessSampler()
            _ = s.sample()
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            let list = s.sample().sorted { ($0.cpuPercent ?? 0) > ($1.cpuPercent ?? 0) }
            var text = "PID\tPPID\tUID\tCPU%\tMEMORY\tPATH\n"
            for p in list {
                let path = redact ? SoftText.scrubHome(p.path) : p.path
                text += "\(p.pid)\t\(p.parentPID)\t\(p.uid)\t\(p.cpuPercent.map { String(format: "%.1f", $0) } ?? "-")\t\(p.footprintBytes.map { String($0) } ?? "-")\t\(path.isEmpty ? p.name : path)\n"
            }
            try? text.write(to: folder.appendingPathComponent("processes.txt"), atomically: true, encoding: .utf8)
        },
    ]

    /// launchd item without arguments (they can hold tokens) and with optional home scrubbing.
    struct DiagLaunchItem: Encodable {
        var label: String, domain: String, plist: String?, program: String?, runAtLoad: Bool, keepAlive: Bool
        var disabled: Bool, pid: Int32?, lastExitStatus: Int32?, vendor: String?, isApple: Bool
        init(_ i: LaunchItem, redact: Bool) {
            label = i.label; domain = i.domain.rawValue
            plist = i.plistURL.map { redact ? SoftText.scrubHome($0.path) : $0.path }
            program = i.executable.map { redact ? SoftText.scrubHome($0) : $0 }
            runAtLoad = i.runAtLoad; keepAlive = i.keepAlive; disabled = i.disabled; pid = i.pid
            lastExitStatus = i.lastExitStatus; vendor = i.vendor; isApple = i.isApple
        }
    }

    static func write<T: Encodable>(_ value: T, _ url: URL) {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        if let d = try? enc.encode(value) { try? d.write(to: url) }
    }
}
