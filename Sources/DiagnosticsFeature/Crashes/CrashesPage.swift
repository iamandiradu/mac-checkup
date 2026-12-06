import SwiftUI
import AppKit
import CheckupCore

/// Entry view of the "crashes" page: stability overview, kernel panics with likely cause, other problems, detail card.
public struct CrashesPage: View {
    @ObservedObject private var store = CrashStore.shared
    @ObservedObject private var router = AppRouter.shared
    @Environment(\.colorScheme) private var scheme
    public init() {}

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                PageHeader(L.s("core.page.crashes", "Crashes & Panics"), subtitle: subtitle) {
                    SourceMenu()
                    Button(L.s("diag.reload", "Reload")) { store.reload() }
                    Button(L.s("diag.crash.openFolder", "Open reports folder")) {
                        NSWorkspace.shared.activateFileViewerSelecting([store.source.reportFolders().first ?? URL(fileURLWithPath: "/Library/Logs/DiagnosticReports")])
                    }
                }
                store.state.view(loadingText: L.s("diag.crash.loading", "Reading crash reports…")) { data in
                    content(data)
                }
            }
            .padding(20)
        }
        .onAppear {
            store.loadIfNeeded()
            if let t = router.consumeTarget(for: .crashes) { store.selectedID = t }
            store.markSeen()
        }
        .onChange(of: router.refreshToken) { _, _ in store.reload() }
        .onChange(of: router.targetToken) { _, _ in if let t = router.consumeTarget(for: .crashes) { store.selectedID = t } }
    }

    private var subtitle: String {
        let src = L.s("diag.source.reading", "Reading: {0}", store.source.displayName)
        guard let d = store.data else { return src }
        return src + " · " + L.s("diag.crash.count", "{0} reports", d.reports.count)
    }

    @ViewBuilder
    private func content(_ data: CrashData) -> some View {
        let ov = Stability.overview(data.reports, days: 30, now: Date(), shutdowns: store.shutdowns.map(\.date))
        if store.source.isThisMac && !CommandRunner.isAdminUser {
            Label(L.s("diag.crash.notAdmin", "Only your own reports are shown: system-wide reports (including kernel panics) need an administrator account."), systemImage: "lock")
                .font(.callout).foregroundStyle(.secondary)
        }
        StabilityCard(overview: ov, selected: $store.selectedID)
        HStack(alignment: .top, spacing: 14) {
            VStack(alignment: .leading, spacing: 14) {
                PanicListCard(data: data, overview: ov, shutdownCount: store.shutdowns.count, selected: $store.selectedID)
                ReportListCard(reports: data.reports.filter { $0.kind != .panic }, selected: $store.selectedID)
            }
            .frame(maxWidth: .infinity)
            if let id = store.selectedID, let f = data.reports.first(where: { $0.id == id }) {
                CrashDetailCard(file: f, panic: data.panics.first { $0.id == id }?.info)
                    .frame(width: 360)
            }
        }
    }
}

/// "This Mac / Other Mac…" selector shared by the Crashes and Log pages.
struct SourceMenu: View {
    @ObservedObject private var store = CrashStore.shared
    var body: some View {
        Menu(store.source.displayName) {
            Button(L.s("diag.source.thisMac", "This Mac")) { store.select(source: .thisMac) }
            if !store.otherVolumes.isEmpty {
                Section(L.s("diag.source.volumes", "Other macOS volumes")) {
                    ForEach(store.otherVolumes) { v in
                        Button("\(v.version ?? v.name) – \(v.name) · " + L.s("diag.source.summary", "{0} panics, {1} crashes", v.panics, v.crashes)) {
                            store.select(source: .volume(v.url))
                        }
                    }
                }
            }
            Divider()
            Button(L.s("diag.source.pick", "Open a .logarchive or sysdiagnose…")) {
                if let s = OtherVolume.pickArchive() { store.select(source: s) }
                else { Confirm.inform(title: L.s("diag.source.notRecognised", "Nothing to read there"), message: L.s("diag.source.notRecognisedX", "Choose a .logarchive, an unpacked sysdiagnose folder or the top of another macOS volume.")) }
            }
        }
        .fixedSize()
        .onAppear { store.detectVolumes() }
    }
}

struct StabilityCard: View {
    var overview: StabilityOverview
    @Binding var selected: String?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let p = Palette.current(scheme)
        SectionCard(L.s("diag.stab.title", "Stability – last 30 days"), alert: overview.verdict >= .warning ? overview.verdict : nil) {
            HStack(spacing: 8) {
                StatusPill(Stability.verdictText(overview), severity: overview.verdict)
                Text(L.s("diag.stab.score", "Score {0}/100", overview.score)).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            }
        } content: {
            VStack(alignment: .leading, spacing: 10) {
                // 30-day strip
                HStack(alignment: .bottom, spacing: 3) {
                    let maxV = max(1, overview.days.map { $0.counts.total }.max() ?? 1)
                    ForEach(overview.days) { d in
                        let c = d.counts
                        let color: Color = c.panics > 0 ? p.critical : c.shutdowns > 0 ? p.warning : c.total > 0 ? p.info : p.muted.opacity(0.25)
                        RoundedRectangle(cornerRadius: 2).fill(color)
                            .frame(height: c.total == 0 ? 4 : 8 + 40 * CGFloat(c.total) / CGFloat(maxV))
                            .help(Format.date(d.day) + ": " + L.s("diag.stab.dayHelp", "{0} panics, {1} unexpected stops, {2} crashes, {3} hangs, {4} system events", c.panics, c.shutdowns, c.crashes, c.hangs, c.systemEvents))
                    }
                }.frame(height: 50)
                HStack(spacing: 6) {
                    Chip(text: L.s("diag.stab.panics", "Panics: {0}", overview.panics), severity: overview.panics > 0 ? .critical : .ok)
                    Chip(text: L.s("diag.stab.shutdowns", "Unexpected stops: {0}", overview.shutdowns), severity: overview.shutdowns > 0 ? .warning : .ok)
                    if overview.crashes > 0 { Chip(text: L.s("diag.stab.crashes", "App crashes: {0}", overview.crashes), severity: .info) }
                    if overview.hangs > 0 { Chip(text: L.s("diag.stab.hangs", "Hangs: {0}", overview.hangs), severity: .info) }
                    if overview.systemEvents > 0 { Chip(text: L.s("diag.stab.system", "System events: {0}", overview.systemEvents), severity: .info) }
                }
                if !overview.topApps.isEmpty {
                    Text(L.s("diag.stab.top", "Apps that crash or freeze most often: {0}", overview.topApps.map { "\($0.name) (\($0.count)×)" }.joined(separator: ", ")))
                        .font(.callout)
                }
                if !overview.otherProblems.isEmpty {
                    Text(L.s("diag.stab.other", "Other problems")).font(.headline).padding(.top, 4)
                    ForEach(overview.otherProblems) { r in
                        Button { selected = r.id } label: {
                            HStack {
                                StatusDot(r.kind.isSystemEvent ? .warning : .info)
                                Text(r.process ?? r.kind.label).lineLimit(1)
                                Text("· " + r.kind.label).foregroundStyle(.secondary).lineLimit(1)
                                Spacer()
                                Text(Format.date(r.date, time: true)).foregroundStyle(.secondary).font(.callout.monospacedDigit())
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }
            }
        }
    }
}

struct PanicListCard: View {
    var data: CrashData
    var overview: StabilityOverview
    var shutdownCount: Int
    @Binding var selected: String?

    var body: some View {
        SectionCard(L.s("diag.panic.title", "Kernel panics"),
                    subtitle: data.panics.isEmpty ? nil : L.s("diag.panic.subtitle", "{0} found – click one to see what happened. Causes are guidance, not a certain diagnosis.", data.panics.count)) {
            if data.panics.isEmpty {
                if shutdownCount > 0 {
                    Text(L.s("diag.panic.noFile", "macOS stopped unexpectedly {0} times in the last 30 days but left no panic report. Power loss, a forced shut down or a hard freeze can do this.", shutdownCount))
                        .font(.callout)
                } else {
                    Label(L.s("diag.panic.none", "No kernel panics. The Mac has not crashed at the system level."), systemImage: "checkmark.seal").foregroundStyle(.secondary)
                }
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    if let pattern = PanicCauses.pattern(data.panics.compactMap(\.info)) { Text(patternText(pattern)).font(.callout.weight(.medium)) }
                    ForEach(data.panics) { p in
                        let cause = p.info.map(PanicCauses.likelyCause)
                        Button { selected = p.id } label: {
                            HStack(alignment: .top) {
                                StatusDot(cause?.severity ?? .warning).padding(.top, 5)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(cause?.title ?? L.s("diag.panic.unreadable", "Panic report could not be decoded")).fontWeight(.medium)
                                    Text(p.info?.shortReason ?? p.file.id).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer()
                                VStack(alignment: .trailing) {
                                    Text(Format.date(p.file.date, time: true)).font(.callout.monospacedDigit())
                                    Text(cause?.area ?? "").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            .padding(6)
                            .background(RoundedRectangle(cornerRadius: 6).fill(selected == p.id ? Color.accentColor.opacity(0.12) : .clear))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .onTapGesture(count: 2) { AppRouter.shared.openWindow(id: "crash-detail", value: p.id) }
                    }
                }
            }
        }
    }

    private func patternText(_ p: PanicCauses.Pattern) -> String {
        switch p {
        case .sameKext(let k, let n, let m): return L.s("diag.panic.patternKext", "{0} appears in {1} of {2} panics – most likely cause.", k, n, m)
        case .sameArea(let a, let n, let m):
            let area = PanicCauses.likelyCause(PanicParser.parseString("panic(cpu 0 caller 0x0): " + Self.sample(a))).area
            return L.s("diag.panic.patternArea", "{0} of {1} point to: {2}.", n, m, area)
        case .mixed(let m): return L.s("diag.panic.patternMixed", "{0} panics with different causes – often memory, power or overheating.", m)
        }
    }

    static func sample(_ rule: String) -> String {
        ["watchdog-graphics": "watchdog timeout WindowServer", "watchdog": "watchdog timeout", "sleep-wake": "Sleep transition timed out",
         "storage": "AppleNVMe", "sep": "SEP Panic", "graphics": "AGX", "hardware": "thermal", "peripherals": "AppleThunderbolt",
         "system-files": "initproc exited", "memory": "Kernel data abort", "manual": "NMI"][rule] ?? ""
    }
}

struct ReportListCard: View {
    var reports: [DiagnosticReportFile]
    @Binding var selected: String?
    @State private var showMinor = false

    var body: some View {
        let shown = reports.filter { showMinor || !$0.kind.isMinor }
        SectionCard(L.s("diag.reports.title", "App crashes, hangs and system events"), subtitle: L.s("diag.reports.subtitle", "Newest first")) {
            Toggle(L.s("diag.reports.minor", "Show minor reports"), isOn: $showMinor).toggleStyle(.checkbox).font(.callout)
        } content: {
            if shown.isEmpty {
                Text(L.s("diag.reports.none", "No app crashes or hangs were recorded.")).foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(shown.prefix(150)) { r in
                        Button { selected = r.id } label: {
                            HStack {
                                Text(Format.date(r.date, time: true)).font(.callout.monospacedDigit()).frame(width: 150, alignment: .leading)
                                Text(r.kind.label).frame(width: 170, alignment: .leading).foregroundStyle(.secondary)
                                Text(r.process ?? r.id).lineLimit(1)
                                Spacer()
                            }
                            .padding(.vertical, 3).padding(.horizontal, 4)
                            .background(RoundedRectangle(cornerRadius: 5).fill(selected == r.id ? Color.accentColor.opacity(0.12) : .clear))
                            .contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                    if shown.count > 150 { Text(L.s("core.more", "+{0} more", shown.count - 150)).font(.caption).foregroundStyle(.secondary) }
                }
            }
        }
    }
}

/// Right-hand "What happened" card.
struct CrashDetailCard: View {
    var file: DiagnosticReportFile
    var panic: PanicInfo?
    @State private var detail: ReportDetail?

    var body: some View {
        SectionCard(L.s("diag.detail.title", "What happened")) {
            VStack(alignment: .leading, spacing: 10) {
                if let p = panic ?? detail?.panic {
                    let c = PanicCauses.likelyCause(p)
                    HStack { StatusDot(c.severity); Text(c.title).font(.headline) }
                    Text(c.explanation).font(.callout).fixedSize(horizontal: false, vertical: true)
                    Text(L.s("diag.detail.try", "What to try")).font(.subheadline.weight(.semibold))
                    NumberedSteps(steps: c.advice)
                    Divider()
                    FactRow(L.s("diag.crash.reason", "Panic reason"), p.shortReason)
                    FactRow(L.s("diag.crash.task", "Panicked task"), p.panickedTask)
                    FactRow(L.s("diag.crash.kexts", "Extensions in backtrace"), p.kextsInBacktrace.isEmpty ? nil : p.kextsInBacktrace.map(\.bundleID).joined(separator: ", "))
                    FactRow(L.s("diag.crash.os", "macOS build"), p.osVersion ?? p.productVersion)
                    FactRow(L.s("diag.crash.file", "File"), file.id)
                    HStack {
                        if let page = c.page {
                            Button(L.s("diag.open", "Open {0}", pageTitle(page))) { AppRouter.shared.navigate(to: page, target: c.pageTarget) }
                        }
                        Button(L.s("diag.search", "Search online")) {
                            AppRouter.shared.searchOnline("macOS panic " + LogExport.searchQuery(process: "", message: p.shortReason) + " " + (p.osVersion ?? ""))
                        }
                    }
                } else {
                    HStack { StatusDot(file.kind.isSystemEvent ? .warning : .info); Text(file.process ?? file.kind.label).font(.headline) }
                    Text(kindExplanation(file.kind)).font(.callout).fixedSize(horizontal: false, vertical: true)
                    if let i = detail?.ips {
                        FactRow(L.s("diag.crash.exception", "Exception"), i.exceptionType.map { [$0, i.signal].compactMap { $0 }.joined(separator: " ") })
                        FactRow(L.s("diag.crash.termination", "Termination"), i.terminationIndicator)
                        FactRow(L.s("diag.crash.version", "App version"), i.appVersion)
                        if !i.crashedFrames.isEmpty {
                            Text(L.s("diag.crash.frames", "Crashed thread")).font(.subheadline.weight(.semibold))
                            MonoBox(text: i.crashedFrames.prefix(5).joined(separator: "\n"), maxHeight: 100)
                        }
                    }
                    FactRow(L.s("diag.crash.summary", "Details"), file.summary)
                    FactRow(L.s("diag.crash.file", "File"), file.id)
                    HStack {
                        if let b = file.bundleID { Button(L.s("diag.crash.openApp", "Open in Applications")) { AppRouter.shared.navigate(to: .applications, target: b) } }
                        Button(L.s("diag.search", "Search online")) { AppRouter.shared.searchOnline("macOS \(file.process ?? "") \(file.kind == .crash ? "crash" : "hang") \(detail?.ips?.exceptionType ?? "")") }
                    }
                }
                HStack {
                    Button(L.s("diag.detail.more", "More info…")) { AppRouter.shared.openWindow(id: "crash-detail", value: file.id) }
                    Button(L.s("diag.copy", "Copy")) { if let d = detail { Pasteboard.copy(d.plainText()) } }.disabled(detail == nil)
                }
            }
        }
        .task(id: file.id) {
            let f = file
            detail = await Task.detached { ReportDetail.load(f) }.value
        }
    }

    func kindExplanation(_ k: ReportKind) -> String {
        switch k {
        case .crash: return L.s("diag.kindx.crash", "The app quit unexpectedly. Once is not a concern; if it repeats, update or reinstall the app.")
        case .fault: return L.s("diag.kindx.fault", "The app hit an internal error but kept running. Usually nothing to do.")
        case .hang, .spin: return L.s("diag.kindx.hang", "The app stopped responding for a while (spinning wait cursor). Frequent hangs point to a slow disk, too little memory or an app bug.")
        case .jetsam: return L.s("diag.kindx.jetsam", "macOS ran low on memory and closed background apps to recover. Frequent events mean the Mac needs more memory for how it is used.")
        case .gpuRestart: return L.s("diag.kindx.gpu", "The graphics chip was reset after it stopped responding. Repeated resets point to a display, adapter or app problem.")
        case .sleepWake: return L.s("diag.kindx.sleep", "Sleep or wake did not complete. Connected devices are the usual cause.")
        case .shutdownStall: return L.s("diag.kindx.stall", "Shutting down took unusually long because a process did not quit.")
        case .cpuResource: return L.s("diag.kindx.cpu", "An app used a lot of processor time for a long period. Not an error, but it costs battery and heat.")
        case .diskWrites: return L.s("diag.kindx.disk", "An app wrote a lot of data to the disk in a day. Not an error; worth knowing for SSD wear.")
        case .wakeups: return L.s("diag.kindx.wakeups", "An app woke the processor very often, which costs battery.")
        case .panic: return ""
        case .other: return L.s("diag.kindx.other", "A diagnostic report written by macOS.")
        }
    }
}
