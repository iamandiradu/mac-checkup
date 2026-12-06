import Foundation
import CheckupCore

/// Health checks of this module (group `system`). Fast, read-only, never prompt.
enum DiagnosticsHealth {
    static let checks: [HealthCheckDefinition] = [
        HealthCheckDefinition(id: "diag.panics", group: .system, order: 10, title: { L.s("diag.hc.panics", "Kernel panics in the last 30 days") }, timeout: 15) {
            let reports = ReportScanner.scan(.thisMac)
            return panicsResult(reports.reports, unreadable: !reports.unreadable.isEmpty, now: Date())
        },
        HealthCheckDefinition(id: "diag.stability", group: .system, order: 11, title: { L.s("diag.hc.stability", "App crashes and hangs (stability)") }, timeout: 15) {
            let reports = ReportScanner.scan(.thisMac).reports
            return stabilityResult(Stability.overview(reports, days: 30, now: Date()))
        },
        HealthCheckDefinition(id: "diag.kexts", group: .system, order: 12, title: { L.s("diag.hc.kexts", "Third-party kernel extensions") }, timeout: 20) {
            let r = await CommandRunner.run("/usr/bin/kmutil", ["showloaded", "--list-only"], timeout: 15)
            guard r.ok else {
                return HealthCheckResult(id: "diag.kexts", group: .system, title: L.s("diag.hc.kexts", "Third-party kernel extensions"), severity: .notTested,
                                         summary: L.s("diag.hc.kexts.na", "The list of loaded extensions could not be read."))
            }
            return kextsResult(ExtensionParsers.loadedKexts(r.stdout).filter(\.isThirdParty))
        },
        HealthCheckDefinition(id: "diag.temporary", group: .system, order: 13, title: { L.s("diag.hc.temp", "Temporary changes still active") }, timeout: 5) {
            let recs = await MainActor.run { ChangeJournal.shared.temporaryRecords }
            return temporaryResult(recs)
        },
    ]

    static func panicsResult(_ reports: [DiagnosticReportFile], unreadable: Bool, now: Date) -> HealthCheckResult {
        let title = L.s("diag.hc.panics", "Kernel panics in the last 30 days")
        let recent = reports.filter { $0.kind == .panic && now.timeIntervalSince($0.date) <= 30 * 86400 }
        if recent.isEmpty {
            if reports.isEmpty && unreadable {
                return HealthCheckResult(id: "diag.panics", group: .system, title: title, severity: .notTested,
                                         summary: L.s("diag.hc.panics.noAccess", "System crash reports could not be read (an administrator account is needed)."))
            }
            return HealthCheckResult(id: "diag.panics", group: .system, title: title, severity: .ok,
                                     summary: L.s("diag.hc.panics.none", "No kernel panics in the last 30 days."))
        }
        let info = recent.first.flatMap { ReportScanner.readFull($0.url) }.flatMap { PanicParser.parse($0) }
        let cause = info.map { PanicCauses.likelyCause($0) }
        return HealthCheckResult(id: "diag.panics", group: .system, title: title, severity: .critical,
                                 summary: L.s("diag.hc.panics.some", "{0} kernel panics; the last on {1}.", recent.count, Format.date(recent[0].date, time: true)),
                                 advice: cause.map { $0.title + ". " + ($0.advice.first ?? "") },
                                 actionTitle: L.s("diag.hc.open", "Open {0}", pageTitle(.crashes)), action: .page(PageID.crashes.rawValue, target: recent[0].id))
    }

    static func stabilityResult(_ o: StabilityOverview) -> HealthCheckResult {
        let sev: Severity = o.crashes + o.hangs > 5 ? .warning : .ok
        let top = o.topApps.first.map { L.s("diag.hc.stab.top", "Most often: {0} ({1}×).", $0.name, $0.count) }
        return HealthCheckResult(id: "diag.stability", group: .system, title: L.s("diag.hc.stability", "App crashes and hangs (stability)"), severity: sev,
                                 summary: L.s("diag.hc.stab.sum", "{0} app crashes and {1} hangs in 30 days. Stability score {2}/100.", o.crashes, o.hangs, o.score),
                                 advice: sev == .warning ? [top, L.s("diag.hc.stab.advice", "Update or reinstall the apps that crash most often.")].compactMap { $0 }.joined(separator: " ") : top,
                                 actionTitle: L.s("diag.hc.open", "Open {0}", pageTitle(.crashes)), action: .page(PageID.crashes.rawValue, target: nil))
    }

    static func kextsResult(_ thirdParty: [LoadedKext]) -> HealthCheckResult {
        let title = L.s("diag.hc.kexts", "Third-party kernel extensions")
        if thirdParty.isEmpty {
            return HealthCheckResult(id: "diag.kexts", group: .system, title: title, severity: .ok,
                                     summary: L.s("diag.hc.kexts.none", "None loaded. This is normal on Apple silicon."))
        }
        return HealthCheckResult(id: "diag.kexts", group: .system, title: title, severity: .info,
                                 summary: L.s("diag.hc.kexts.some", "{0} loaded: {1}", thirdParty.count, thirdParty.prefix(3).map(\.bundleID).joined(separator: ", ")),
                                 advice: L.s("diag.hc.kexts.advice", "Legacy kernel extensions need reduced security on Apple silicon and are a common cause of panics. Keep them updated or replace them with versions that use system extensions."),
                                 actionTitle: L.s("diag.hc.open", "Open {0}", pageTitle(.extensions)), action: .page(PageID.extensions.rawValue, target: nil))
    }

    static func temporaryResult(_ recs: [ChangeRecord]) -> HealthCheckResult {
        let title = L.s("diag.hc.temp", "Temporary changes still active")
        if recs.isEmpty {
            return HealthCheckResult(id: "diag.temporary", group: .system, title: title, severity: .ok, summary: L.s("diag.hc.temp.none", "No temporary changes are active."))
        }
        return HealthCheckResult(id: "diag.temporary", group: .system, title: title, severity: .info,
                                 summary: L.s("diag.hc.temp.some", "{0} temporary changes are active: {1}", recs.count, recs.prefix(3).map(\.title).joined(separator: ", ")),
                                 advice: L.s("diag.hc.temp.advice", "They are undone when Mac Checkup quits. Undo them now in Tools > History if you no longer need them."),
                                 actionTitle: L.s("diag.hc.open", "Open {0}", pageTitle(.tools)), action: .page(PageID.tools.rawValue, target: "history"))
    }
}

/// Report sections: stability overview, last panics with cause, third-party extensions, changes made by the app.
enum DiagnosticsReport {
    static func sections() async -> [ReportSection] {
        let reports = ReportScanner.scan(.thisMac).reports
        let o = Stability.overview(reports, days: 30, now: Date())
        var out: [ReportSection] = [stabilitySection(o), panicSection(reports)]
        out.append(await extensionsSection())
        let recs = await MainActor.run { ChangeJournal.shared.records }
        out.append(changesSection(recs))
        return out
    }

    static func stabilitySection(_ o: StabilityOverview) -> ReportSection {
        var rows = [
            ReportRow(L.s("diag.rep.score", "Stability score"), "\(o.score)/100", severity: o.verdict),
            ReportRow(L.s("diag.rep.kPanics", "Kernel panics"), "\(o.panics)", severity: o.panics > 0 ? .critical : .ok),
            ReportRow(L.s("diag.rep.kShutdowns", "Unexpected shutdowns"), "\(o.shutdowns)", severity: o.shutdowns > 0 ? .warning : .ok),
            ReportRow(L.s("diag.rep.kCrashes", "App crashes"), "\(o.crashes)"),
            ReportRow(L.s("diag.rep.kHangs", "App hangs"), "\(o.hangs)"),
        ]
        if o.systemEvents > 0 { rows.append(ReportRow(L.s("diag.rep.kSystem", "System events"), "\(o.systemEvents)")) }
        var notes: [String] = []
        if !o.topApps.isEmpty {
            notes.append(L.s("diag.rep.top", "Apps that crash or freeze most often: {0}", o.topApps.prefix(3).map { "\($0.name) (\($0.count)×)" }.joined(separator: ", ")))
        }
        return ReportSection(id: "diag.stability", title: L.s("diag.rep.stability", "Stability (last 30 days)"), severity: o.verdict,
                             summary: Stability.verdictText(o), rows: rows, notes: notes)
    }

    static func panicSection(_ reports: [DiagnosticReportFile]) -> ReportSection {
        let panics = reports.filter { $0.kind == .panic }.prefix(5)
        let title = L.s("diag.rep.panics", "Last kernel panics")
        if panics.isEmpty {
            return ReportSection(id: "diag.panics", title: title, severity: .ok, summary: L.s("diag.rep.noPanics", "No kernel panics were found."))
        }
        let rows: [[String]] = panics.map { f in
            let info = ReportScanner.readFull(f.url).flatMap { PanicParser.parse($0) }
            let cause = info.map { PanicCauses.likelyCause($0).title } ?? L.s("diag.rep.unreadable", "Could not be read")
            return [Format.date(f.date, time: true), cause, String((info?.reason ?? "").prefix(90)), f.id]
        }
        return ReportSection(id: "diag.panics", title: title, severity: .critical,
                             summary: L.s("diag.rep.panicsSum", "{0} panic reports found.", reports.filter { $0.kind == .panic }.count),
                             table: ReportTable(headers: [L.s("diag.crash.date", "Date"), L.s("diag.crash.likely", "Likely cause"), L.s("diag.crash.reason", "Panic reason"), L.s("diag.crash.file", "File")], rows: rows),
                             notes: [L.s("diag.rep.guidance", "This is guidance, not a certain diagnosis.")])
    }

    static func extensionsSection() async -> ReportSection {
        let inv = await ExtensionCollector.collect()
        let title = L.s("diag.rep.ext", "Third-party extensions")
        if inv.extensions.isEmpty && inv.loadedThirdPartyKexts.isEmpty {
            return ReportSection(id: "diag.extensions", title: title, severity: .ok, summary: L.s("diag.rep.noExt", "No third-party system or kernel extensions are installed."))
        }
        let rows = inv.extensions.map { [$0.name, $0.bundleID, $0.version, $0.kindLabel, $0.statusText] }
            + inv.loadedThirdPartyKexts.filter { k in !inv.extensions.contains { $0.bundleID == k.bundleID } }
                .map { [$0.bundleID, $0.bundleID, $0.version, L.s("diag.ext.kind.kext", "Kernel extension (legacy)"), L.s("diag.ext.status.active", "Active")] }
        let sev = Severity.worst(inv.extensions.map(\.severity) + [.ok])
        return ReportSection(id: "diag.extensions", title: title, severity: sev,
                             summary: inv.problems.isEmpty ? L.s("diag.rep.extOK", "All extensions are working.") : L.s("diag.rep.extProblems", "{0} need attention.", inv.problems.count),
                             table: ReportTable(headers: [L.s("diag.ext.name", "Name"), L.s("diag.ext.bundle", "Bundle ID"), L.s("diag.ext.version", "Version"), L.s("diag.ext.type", "Type"), L.s("diag.ext.state", "State")], rows: rows))
    }

    static func changesSection(_ recs: [ChangeRecord]) -> ReportSection {
        let title = L.s("diag.rep.changes", "Changes made by Mac Checkup")
        if recs.isEmpty { return ReportSection(id: "diag.changes", title: title, summary: L.s("diag.rep.noChanges", "Mac Checkup has not changed any setting.")) }
        return ReportSection(id: "diag.changes", title: title, severity: .info,
                             summary: L.s("diag.rep.changesSum", "{0} changed settings, each can be undone in Tools > History.", recs.count),
                             table: ReportTable(headers: [L.s("diag.crash.date", "Date"), L.s("diag.rep.setting", "Setting"), L.s("diag.rep.module", "Area")],
                                                rows: recs.sorted { $0.date > $1.date }.map { [Format.date($0.date, time: true), $0.title, $0.module] }))
    }
}

/// Files contributed to the diagnostic package.
enum DiagnosticsPackage {
    static let contributions: [DiagnosticContribution] = [
        DiagnosticContribution(id: "diag.reports", title: { L.s("diag.pkg.reports", "Crash and panic reports") },
                               detail: { L.s("diag.pkg.reports.x", "Copies of the last 10 panic and crash reports (user paths removed when redacting)") }) { folder, redact in
            let dir = folder.appendingPathComponent("crash-reports", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            for f in pick(ReportScanner.scan(.thisMac).reports) {
                guard let text = ReportScanner.readFull(f.url, maxBytes: 4 * 1024 * 1024) else { continue }
                try? (redact ? ReportScanner.redact(text) : text).write(to: dir.appendingPathComponent(f.id), atomically: true, encoding: .utf8)
            }
        },
        DiagnosticContribution(id: "diag.extensions", title: { L.s("diag.pkg.ext", "Extensions list") },
                               detail: { L.s("diag.pkg.ext.x", "Third-party system and kernel extensions (extensions.json)") }) { folder, redact in
            let inv = await ExtensionCollector.collect()
            var list = inv.extensions
            if redact { for i in list.indices { list[i].path = list[i].path.map(ReportScanner.redact); list[i].ownerApp = list[i].ownerApp.map(ReportScanner.redact) } }
            try? AppPaths.writeJSON(ExtensionsExport(macOS: inv.macOSVersion, extensions: list, loadedThirdPartyKexts: inv.loadedThirdPartyKexts.map { "\($0.bundleID) \($0.version)" }),
                                    to: folder.appendingPathComponent("extensions.json"))
        },
        DiagnosticContribution(id: "diag.journal", title: { L.s("diag.pkg.journal", "Change journal and tool history") },
                               detail: { L.s("diag.pkg.journal.x", "change-journal.json and tool-activity.json") }) { folder, redact in
            for name in ["change-journal.json", "tool-activity.json"] {
                let src = AppPaths.file(name)
                guard let text = try? String(contentsOf: src, encoding: .utf8) else { continue }
                try? (redact ? ReportScanner.redact(text) : text).write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8)
            }
        },
        DiagnosticContribution(id: "diag.log", title: { L.s("diag.pkg.log", "System log errors (last hour)") },
                               detail: { L.s("diag.pkg.log.x", "Errors and faults from the unified log; skipped for standard accounts") }) { folder, redact in
            guard CommandRunner.isAdminUser else { return }
            let r = await CommandRunner.run("/usr/bin/log", ["show", "--last", "1h", "--style", "syslog", "--predicate", "messageType == 16 OR messageType == 17"],
                                            timeout: 120, maxOutputBytes: 20 * 1024 * 1024)
            guard !r.stdout.isEmpty else { return }
            try? (redact ? ReportScanner.redact(r.stdout) : r.stdout).write(to: folder.appendingPathComponent("log-errors-1h.txt"), atomically: true, encoding: .utf8)
        },
    ]

    /// Pure: the newest 10 panic/crash/hang reports (panics first).
    static func pick(_ reports: [DiagnosticReportFile]) -> [DiagnosticReportFile] {
        let important = reports.filter { $0.kind == .panic || !$0.kind.isMinor }
        let panics = important.filter { $0.kind == .panic }
        let others = important.filter { $0.kind != .panic }
        return Array((panics + others).prefix(10))
    }

    struct ExtensionsExport: Codable {
        var macOS: String
        var extensions: [ExtensionItem]
        var loadedThirdPartyKexts: [String]
    }
}
