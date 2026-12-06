import Foundation
import CheckupCore

/// Full decode of one report for the detail card and the "More info" window.
struct ReportDetail: Sendable {
    var file: DiagnosticReportFile
    var ips: IPSReport?
    var panic: PanicInfo?
    var raw: String

    static func load(_ f: DiagnosticReportFile) -> ReportDetail {
        let text = ReportScanner.readFull(f.url) ?? ""
        var d = ReportDetail(file: f, ips: IPSParser.parse(text), panic: nil, raw: text)
        if f.kind == .panic { d.panic = PanicParser.parse(text) }
        return d
    }

    /// Plain text for "Copy report" (user paths redacted).
    func plainText() -> String {
        var lines = ["Mac Checkup – \(file.kind.label)", "\(L.s("diag.crash.file", "File")): \(file.id)", "\(L.s("diag.crash.date", "Date")): \(Format.date(file.date, time: true))"]
        if let p = panic {
            let c = PanicCauses.likelyCause(p)
            lines += ["", "\(L.s("diag.crash.likely", "Likely cause")): \(c.title)", c.explanation, ""] + c.advice.map { "- " + $0 }
            lines += ["", "\(L.s("diag.crash.reason", "Panic reason")): \(p.reason)"]
            if let t = p.panickedTask { lines.append("\(L.s("diag.crash.task", "Panicked task")): \(t)") }
            if !p.kextsInBacktrace.isEmpty { lines.append("\(L.s("diag.crash.kexts", "Extensions in backtrace")): " + p.kextsInBacktrace.map { "\($0.bundleID) \($0.version ?? "")" }.joined(separator: ", ")) }
            lines += ["", p.panicString]
        } else if let i = ips {
            if let e = i.exceptionType { lines.append("\(L.s("diag.crash.exception", "Exception")): \(e) \(i.signal ?? "") \(i.exceptionCodes ?? "")") }
            if let t = i.terminationIndicator { lines.append("\(L.s("diag.crash.termination", "Termination")): \(t) (\(i.terminationNamespace ?? ""))") }
            if !i.crashedFrames.isEmpty { lines += ["", L.s("diag.crash.frames", "Crashed thread") + ":"] + i.crashedFrames.map { "  " + $0 } }
        } else {
            lines += ["", String(raw.prefix(8000))]
        }
        return ReportScanner.redact(lines.joined(separator: "\n"))
    }
}

struct PanicEntry: Identifiable, Sendable {
    var file: DiagnosticReportFile
    var info: PanicInfo?
    var id: String { file.id }
}

struct CrashData: Sendable {
    var reports: [DiagnosticReportFile]
    var panics: [PanicEntry]
    var unreadable: [URL]
}

/// Keeps crash data across navigation.
public final class CrashStore: ObservableObject {
    public static let shared = CrashStore()
    static let lastSeenKey = "diagnostics-tools.lastSeenPanic"

    @Published private(set) var state: LoadState<CrashData> = .loading
    @Published var source: AnalysisSource = .thisMac
    @Published private(set) var shutdowns: [ShutdownReader.Event] = []
    @Published var selectedID: String?
    @Published private(set) var otherVolumes: [OtherMacVolume] = []
    private var loadedOnce = false

    var data: CrashData? { state.value }

    func loadIfNeeded() { if !loadedOnce { reload() } }

    func reload() {
        loadedOnce = true
        state = .loading
        let src = source
        Task.detached(priority: .userInitiated) {
            let scan = ReportScanner.scan(src)
            let panics = scan.reports.filter { $0.kind == .panic }.prefix(50).map { f in
                PanicEntry(file: f, info: PanicParser.parse(ReportScanner.readFull(f.url) ?? ""))
            }
            let data = CrashData(reports: scan.reports, panics: Array(panics), unreadable: scan.unreadable)
            if src.isThisMac { DailyHistory.shared.merge(DailyHistory.counts(reports: scan.reports, shutdowns: [])) }
            await MainActor.run {
                if scan.reports.isEmpty && !scan.unreadable.isEmpty {
                    self.state = .noPermission(hint: L.s("diag.crash.noAccess", "The crash report folders could not be read. System-wide reports need an administrator account; some need Full Disk Access."),
                                               action: .url(SettingsPane.fullDiskAccess))
                } else {
                    self.state = .loaded(data)
                }
                if self.selectedID == nil { self.selectedID = data.panics.first?.id ?? data.reports.first { !$0.kind.isMinor }?.id }
                if src.isThisMac { self.updateBadge(panics: data.panics.map(\.file)) }
            }
            let sd = await ShutdownReader.read(days: 30, archive: src.logArchive)
            let unexpected = sd.filter { Stability.isUnexpected(cause: $0.cause) }
            if src.isThisMac, !unexpected.isEmpty {
                DailyHistory.shared.merge(DailyHistory.counts(reports: [], shutdowns: unexpected.map(\.date)))
            }
            await MainActor.run { self.shutdowns = unexpected }
        }
    }

    func detectVolumes() {
        Task.detached {
            let v = OtherVolume.detect()
            await MainActor.run { self.otherVolumes = v }
        }
    }

    func select(source: AnalysisSource) {
        self.source = source
        LogScanner.shared.source = source
        selectedID = nil
        reload()
    }

    /// Cheap check at launch: badge when a panic report is newer than the last visit.
    func refreshBadge() {
        Task.detached(priority: .utility) {
            let panics = ReportScanner.scan(.thisMac).reports.filter { $0.kind == .panic }
            await MainActor.run { self.updateBadge(panics: panics) }
        }
    }

    @MainActor
    private func updateBadge(panics: [DiagnosticReportFile]) {
        let seen = SettingsStore.shared.value(Self.lastSeenKey, default: 0.0)
        let fresh = panics.filter { $0.date.timeIntervalSince1970 > seen }
        AppRouter.shared.setBadge(fresh.isEmpty ? nil : PageBadge(text: String(fresh.count), severity: .critical), for: .crashes)
    }

    @MainActor
    func markSeen() {
        let newest = data?.panics.map(\.file.date).max()?.timeIntervalSince1970 ?? Date().timeIntervalSince1970
        let seen = SettingsStore.shared.value(Self.lastSeenKey, default: 0.0)
        if newest > seen { SettingsStore.shared.setValue(Self.lastSeenKey, newest) }
        AppRouter.shared.setBadge(nil, for: .crashes)
    }

    func report(named name: String) -> DiagnosticReportFile? {
        if let r = data?.reports.first(where: { $0.id == name }) { return r }
        return ReportScanner.scan(.thisMac).reports.first { $0.id == name }
    }
}
