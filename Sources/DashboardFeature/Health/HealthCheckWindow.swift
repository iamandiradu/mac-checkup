import SwiftUI
import CheckupCore

/// Auxiliary window "health-check": problems-first verdict over every module's checks.
/// `value == "run"` starts a run when the window opens.
public struct HealthCheckWindow: View {
    let value: String?
    @ObservedObject private var runner = HealthRunner.shared
    @Environment(\.colorScheme) private var scheme
    @State private var showAllProblems = false

    public init(value: String? = nil) { self.value = value }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            if runner.results.isEmpty && !runner.running {
                beforeFirstRun
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        ViewThatFits(in: .horizontal) {
                            HStack(alignment: .top, spacing: 14) { verdictCard.frame(width: 320); attentionCard }
                            VStack(spacing: 14) { verdictCard; attentionCard }
                        }
                        groupsGrid
                    }
                    .padding(.bottom, 8)
                }
            }
        }
        .padding(18)
        .frame(minWidth: 560, minHeight: 480)
        .onAppear { if value == "run" { runner.start(force: false) } }
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: "checkmark.shield").font(.system(size: 26)).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(L.s("dash.window.health-check", "System Health Check")).font(.title2.weight(.semibold))
                Text(statusLine).font(.callout).foregroundStyle(.secondary)
                    .help(L.s("dash.health.nothingChanged", "Nothing is changed on the Mac. Right-click a row to copy it."))
            }
            Spacer()
            if !runner.results.isEmpty && !runner.running {
                Button(L.s("dash.health.copy", "Copy report")) { HealthReport.copy(HealthScore.plainText(runner.results, date: runner.lastRun)) }
                    .help(L.s("dash.health.copyHelp", "Copies every check and its result as text"))
                Menu(L.s("dash.health.save", "Save")) {
                    Button(L.s("dash.health.saveHTML", "Save as HTML…")) { if let r = runner.lastRecord { HealthReport.export(r, kind: .html) } }
                    Button(L.s("dash.health.savePDF", "Save as PDF…")) { if let r = runner.lastRecord { HealthReport.export(r, kind: .pdf) } }
                }
                .fixedSize()
            }
            if runner.running {
                Button(L.s("core.cancel", "Cancel")) { runner.cancel() }.keyboardShortcut(.cancelAction)
            } else {
                Button(runner.results.isEmpty ? L.s("dash.health.run", "Run health check") : L.s("dash.health.rerun", "Re-run")) { runner.start(force: true) }
                    .keyboardShortcut("r", modifiers: .command)
                    .buttonStyle(.borderedProminent)
                    .help(L.s("dash.health.rerunHelp", "Run all the checks again"))
            }
        }
    }

    private var statusLine: String {
        if runner.running { return L.s("dash.health.checking", "Checking… this takes a few seconds") }
        guard let last = runner.lastRun else { return L.s("dash.health.notRun", "Not run yet") }
        let took = runner.lastDuration.map { L.s("dash.health.took", " · Took {0} s", Int($0.rounded())) } ?? ""
        return L.s("dash.health.lastRun", "Last run {0}", Format.date(last, time: true)) + took
    }

    private var beforeFirstRun: some View {
        VStack(spacing: 14) {
            Image(systemName: "stethoscope").font(.system(size: 40)).foregroundStyle(.secondary)
            Text(L.s("dash.health.introTitle", "Check the whole Mac in a few seconds")).font(.title3.weight(.semibold))
            Text(L.s("dash.health.intro", "The check reads security settings, disks, batteries, temperatures, crash reports and the results of your last tests, then lists what needs attention first. Nothing is changed on the Mac."))
                .multilineTextAlignment(.center).foregroundStyle(.secondary).frame(maxWidth: 460)
            Button(L.s("dash.health.run", "Run health check")) { runner.start(force: true) }
                .buttonStyle(.borderedProminent).controlSize(.large)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Verdict

    private var verdictCard: some View {
        let results = runner.results
        let c = HealthScore.counts(results)
        let v = HealthScore.verdict(results)
        return SectionCard(L.s("dash.health.verdict", "Verdict")) {
            HStack(alignment: .center, spacing: 14) {
                ZStack {
                    DialGauge(fraction: runner.running ? runner.progress : (c.judged > 0 ? Double(c.ok) / Double(c.judged) : 0),
                              label: runner.running || c.judged == 0 ? "—" : "\(c.ok)/\(c.judged)",
                              severity: runner.running ? nil : v.severity)
                        .frame(width: 84, height: 84)
                    if runner.running { ProgressView().controlSize(.small).offset(y: 26) }
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text(runner.running ? L.s("dash.health.checkingShort", "Checking…") : v.headline).font(.headline)
                    if !runner.running {
                        StatusPill(verdictWord(v.severity), severity: v.severity)
                        Text(L.s("dash.health.scoreLine", "score {0}/100", HealthScore.score(results))).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Text(runner.running ? L.s("dash.health.readingText", "Reading macOS settings, the disks and the last test results.") : HealthScore.verdictDetail(results))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            legend(c)
            if !runner.running, let missing = results.first(where: { $0.severity == .notTested && $0.action != nil }), let action = missing.action {
                Button(L.s("dash.health.runMissing", "Run missing tests")) { AppRouter.shared.perform(action) }
                    .controlSize(.small)
                    .help(L.s("dash.health.runMissingHelp", "Opens the page of the first test that has not been run yet"))
            }
        }
    }

    private func legend(_ c: HealthScore.Counts) -> some View {
        HStack(spacing: 10) {
            legendItem(.ok, c.ok, L.s("dash.health.legend.ok", "OK"))
            legendItem(.warning, c.warning, L.s("dash.health.legend.check", "to check"))
            legendItem(.critical, c.critical, L.s("dash.health.legend.problem", "problems"))
            legendItem(.info, c.info, L.s("dash.health.legend.info", "info"))
            legendItem(.notTested, c.notTested, L.s("dash.health.legend.notTested", "not tested"))
        }
        .font(.caption)
    }

    private func legendItem(_ s: Severity, _ n: Int, _ text: String) -> some View {
        HStack(spacing: 4) { StatusDot(s, size: 7); Text("\(n) \(text)").foregroundStyle(.secondary) }
    }

    private func verdictWord(_ s: Severity) -> String {
        switch s {
        case .critical: L.s("dash.health.word.warning", "Warning")
        case .warning: L.s("dash.health.word.attention", "Needs attention")
        case .ok: L.s("dash.health.word.healthy", "Healthy")
        default: L.s("dash.health.word.notChecked", "Not checked")
        }
    }

    // MARK: Needs attention

    private var attentionCard: some View {
        let problems = HealthScore.problems(runner.results)
        let limit = showAllProblems ? problems.count : 4
        return SectionCard(L.s("dash.health.attention", "Needs attention"), subtitle: L.s("dash.health.attentionSub", "What to do, most important first"),
                           accessory: { if !problems.isEmpty { Text("\(problems.count)").font(.caption.weight(.semibold)).foregroundStyle(.secondary) } }) {
            if problems.isEmpty {
                HStack(spacing: 8) {
                    StatusDot(runner.running ? .notTested : .ok)
                    Text(runner.running ? L.s("dash.health.waiting", "Waiting for results…") : L.s("dash.health.nothing", "Nothing needs attention."))
                        .foregroundStyle(.secondary)
                }
            }
            ForEach(problems.prefix(limit)) { r in
                HStack(alignment: .top, spacing: 8) {
                    StatusDot(r.severity).padding(.top, 5)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(r.title).font(.callout.weight(.medium))
                        Text(r.advice ?? r.summary).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    if let title = r.actionTitle, let action = r.action {
                        Button(title) { AppRouter.shared.perform(action) }.controlSize(.small)
                    }
                }
                .contextMenu { Button(L.s("dash.health.copyRow", "Copy")) { HealthReport.copy(HealthScore.line(r)) } }
            }
            if problems.count > 4 {
                Button(showAllProblems ? L.s("dash.health.less", "Show less") : L.s("core.more", "+{0} more", problems.count - 4)) { showAllProblems.toggle() }
                    .buttonStyle(.accentLink).font(.caption)
            }
        }
    }

    // MARK: Groups

    private var groupsGrid: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 14, alignment: .top)], alignment: .leading, spacing: 14) {
            ForEach(HealthGroup.allCases, id: \.self) { g in
                HealthGroupCard(group: g,
                                results: runner.results.filter { $0.group == g },
                                pending: runner.pending.filter { $0.group == g })
            }
        }
    }
}

/// One group card: status, block strip (one block per check), rows; OK rows folded.
struct HealthGroupCard: View {
    let group: HealthGroup
    let results: [HealthCheckResult]
    let pending: [HealthRunner.PendingCheck]
    @Environment(\.colorScheme) private var scheme
    @State private var showOK = false

    var body: some View {
        let status = HealthScore.groupStatus(results)
        let ordered = HealthScore.ordered(results)
        let notOK = ordered.filter { $0.severity != .ok }
        let ok = ordered.filter { $0.severity == .ok }
        SectionCard(group.title.uppercased(), subtitle: L.s("dash.health.checksCount", "{0} checks", results.count + pending.count),
                    alert: status.severity >= .warning ? status.severity : nil,
                    accessory: { StatusPill(pending.isEmpty ? status.text : L.s("dash.health.checkingShort", "Checking…"), severity: pending.isEmpty ? status.severity : .notTested) }) {
            strip
            ForEach(notOK) { row($0) }
            ForEach(pending) { p in
                HStack(spacing: 8) {
                    ProgressView().controlSize(.mini)
                    Text(p.title).font(.callout)
                    Spacer()
                    Text(L.s("dash.health.checkingShort", "Checking…")).font(.caption).foregroundStyle(.secondary)
                }
            }
            if !ok.isEmpty {
                DisclosureGroup(isExpanded: $showOK) {
                    ForEach(ok) { row($0) }
                } label: {
                    HStack(spacing: 6) { StatusDot(.ok); Text(L.s("dash.health.allGood", "{0} all good", ok.count)).font(.callout).foregroundStyle(.secondary) }
                }
            }
            if results.isEmpty && pending.isEmpty {
                Text(L.s("dash.health.noChecks", "No checks in this group on this Mac.")).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var strip: some View {
        let p = Palette.current(scheme)
        let all = results.map { Optional($0.severity) } + pending.map { _ in Severity?.none }
        return HStack(spacing: 2) {
            ForEach(Array(all.enumerated()), id: \.offset) { _, s in
                RoundedRectangle(cornerRadius: 2)
                    .fill(s.map { p.color(for: $0) } ?? Color.secondary.opacity(0.2))
                    .opacity(s == .notTested ? 0.35 : 1)
            }
        }
        .frame(height: 6)
    }

    private func row(_ r: HealthCheckResult) -> some View {
        HStack(alignment: .top, spacing: 8) {
            StatusDot(r.severity).padding(.top, 5)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(r.title).font(.callout.weight(.medium))
                    if let tag = r.tag { StatusPill(tag, severity: .notTested) }
                }
                Text(r.summary).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            Spacer(minLength: 6)
            if r.severity != .ok, let title = r.actionTitle, let action = r.action {
                Button(title) { AppRouter.shared.perform(action) }.controlSize(.small)
            }
        }
        .contextMenu { Button(L.s("dash.health.copyRow", "Copy")) { HealthReport.copy(HealthScore.line(r)) } }
    }
}

/// Toolbar item "health": status dot of the last verdict; opens the Health Check window.
public struct HealthToolbarButton: View {
    @ObservedObject private var monitor = HealthMonitor.shared
    @ObservedObject private var runner = HealthRunner.shared
    public init() {}
    public var body: some View {
        Button { AppRouter.shared.openWindow(id: "health-check") } label: {
            ZStack(alignment: .topTrailing) {
                Image(systemName: "stethoscope")
                if monitor.state != .notTested || runner.running {
                    StatusDot(runner.running ? .info : monitor.state, size: 7).offset(x: 3, y: -2)
                }
            }
        }
        .help(helpText)
        .accessibilityLabel(L.s("dash.toolbar.health", "Health"))
    }

    private var helpText: String {
        if runner.running { return L.s("dash.health.checkingShort", "Checking…") }
        guard runner.lastRun != nil || monitor.state != .notTested else {
            return L.s("dash.toolbar.notRun", "System Health Check: not run yet")
        }
        return L.s("dash.toolbar.state", "System Health Check: {0}", HealthScore.verdict(monitor.mergedResults.isEmpty ? runner.results : monitor.mergedResults).headline)
    }
}
