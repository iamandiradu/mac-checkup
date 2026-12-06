import SwiftUI
import CheckupCore

/// One row of the History card: a revertible change (any module) or a tool run.
struct HistoryRow: Identifiable, Equatable {
    enum Source: Equatable { case change(UUID), activity(ActivityLog.Kind) }
    var id: String
    var date: Date
    var title: String
    var note: String
    var source: Source
    var needsAdmin = false
}

enum History {
    /// Pure merge, newest first. Change records carry an Undo; activity rows do not.
    static func merge(changes: [ChangeRecord], activity: [ActivityLog.Entry]) -> [HistoryRow] {
        var rows = changes.map { r in
            HistoryRow(id: "c-" + r.id.uuidString, date: r.date, title: r.title, note: r.detail, source: .change(r.id), needsAdmin: r.needsAdmin)
        }
        rows += activity.map { e in HistoryRow(id: "a-" + e.id.uuidString, date: e.date, title: e.tool, note: e.note, source: .activity(e.kind)) }
        return rows.sorted { $0.date > $1.date }
    }

    static let collapsedCount = 3
}

struct HistoryCard: View {
    @ObservedObject private var journal = ChangeJournal.shared
    @ObservedObject private var activity = ActivityLog.shared
    @State private var showAll = false
    @State private var busy: String?
    @State private var message: String?

    var body: some View {
        let rows = History.merge(changes: journal.records, activity: activity.entries)
        SectionCard(L.s("diag.hist.title", "History"), subtitle: L.s("diag.hist.subtitle", "Changes made by Mac Checkup (with Undo) and everything run from Tools, newest first")) {
            VStack(alignment: .leading, spacing: 8) {
                if rows.isEmpty {
                    Text(L.s("diag.hist.empty", "Nothing run from here yet.")).foregroundStyle(.secondary)
                } else {
                    ForEach(showAll ? rows : Array(rows.prefix(History.collapsedCount))) { r in row(r) }
                    if rows.count > History.collapsedCount {
                        Button(showAll ? L.s("diag.hist.less", "Show less") : L.s("diag.hist.all", "Show all ({0})", rows.count)) { showAll.toggle() }
                            .buttonStyle(.accentLink)
                    }
                }
                if let m = message { Text(m).font(.callout).foregroundStyle(.secondary) }
            }
        }
    }

    @ViewBuilder private func row(_ r: HistoryRow) -> some View {
        HStack(alignment: .top, spacing: 8) {
            switch r.source {
            case .change: StatusDot(.info)
            case .activity(let k): StatusDot(k == .ok ? .ok : k == .warn ? .warning : .info)
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(r.title).font(.callout.weight(.medium))
                    if case .change = r.source { Chip(text: L.s("diag.hist.changed", "Changed setting"), severity: .info) }
                    if r.needsAdmin { Chip(text: L.s("diag.chip.admin", "Needs admin"), severity: nil) }
                }
                if !r.note.isEmpty { Text(r.note).font(.caption).foregroundStyle(.secondary).lineLimit(3).textSelection(.enabled) }
            }
            Spacer()
            Text(Format.date(r.date, time: true)).font(.caption).foregroundStyle(.secondary)
            if case .change(let id) = r.source {
                Button(L.s("diag.hist.undo", "Undo")) { undo(id, title: r.title) }.disabled(busy != nil)
            }
        }
    }

    private func undo(_ id: UUID, title: String) {
        guard Confirm.ask(title: L.s("diag.hist.undoTitle", "Undo '{0}'?", title),
                          message: L.s("diag.hist.undoMsg", "The setting is put back to the value it had before Mac Checkup changed it."),
                          confirmTitle: L.s("diag.hist.undo", "Undo")) else { return }
        busy = id.uuidString
        Task {
            let ok = await ChangeJournal.shared.revert(id)
            await MainActor.run {
                busy = nil
                message = ok ? L.s("diag.hist.undone", "'{0}' was put back.", title)
                             : L.s("diag.hist.undoFailed", "'{0}' could not be put back. If a password prompt was cancelled, nothing changed; try again.", title)
                ActivityLog.shared.add(tool: L.s("diag.hist.undo", "Undo"), note: title, kind: ok ? .ok : .warn)
            }
        }
    }
}
