import SwiftUI
import CheckupCore

/// One grouped problem: plain-language headline, severity, count, meaning, steps, raw occurrences.
struct EventCard: View {
    var group: EventGroup
    var expanded: Bool
    var occurrences: [LogEvent]
    var toggle: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let kb = KnowledgeBase.entry(id: group.kbID)
        let sev = KnowledgeBase.severity(of: group)
        let p = Palette.current(scheme)
        VStack(alignment: .leading, spacing: 6) {
            Button(action: toggle) {
                HStack(alignment: .top, spacing: 8) {
                    StatusDot(sev).padding(.top, 5)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(Headline.forGroup(group)).font(.callout.weight(.medium)).lineLimit(expanded ? nil : 1)
                        HStack(spacing: 6) {
                            Text(group.process).font(.caption.weight(.medium))
                            if let s = group.subsystem { Text(s).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                            Text("ID \(group.shortID)").font(.caption.monospaced()).foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 8)
                    VStack(alignment: .trailing, spacing: 2) {
                        Chip(text: group.count == 1 ? group.level.label : L.s("diag.log.times", "{0}×", group.count), severity: sev)
                        Text(Format.date(group.last, time: true)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    Image(systemName: expanded ? "chevron.down" : "chevron.right").foregroundStyle(.secondary).padding(.top, 3)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if expanded {
                VStack(alignment: .leading, spacing: 8) {
                    if let kb {
                        Text(sev.diagWord).font(.caption.weight(.semibold)).foregroundStyle(p.color(for: sev))
                        if !kb.meaning.isEmpty { Text(kb.meaning).font(.callout).fixedSize(horizontal: false, vertical: true) }
                        if !kb.steps.isEmpty {
                            Text(L.s("diag.detail.try", "What to try")).font(.caption.weight(.semibold))
                            NumberedSteps(steps: kb.steps)
                        }
                    } else {
                        Text(L.s("diag.log.unknown", "Mac Checkup has no explanation for this message. A single occurrence is rarely a problem; search online if it repeats often.")).font(.callout).foregroundStyle(.secondary)
                    }
                    if group.count > 1 {
                        Text(L.s("diag.log.span", "{0} times between {1} and {2}", group.count, Format.date(group.first, time: true), Format.date(group.last, time: true)))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    MonoBox(text: occurrences.map { "\(Format.date($0.date, time: true))  [\($0.pid ?? 0)]  \($0.message)" }.joined(separator: "\n"), maxHeight: 160)
                    HStack {
                        if let kb, let page = kb.page {
                            Button(L.s("diag.open", "Open {0}", pageTitle(page))) { AppRouter.shared.navigate(to: page, target: kb.pageTarget) }
                        }
                        Button(L.s("diag.search", "Search online")) {
                            AppRouter.shared.searchOnline(LogExport.searchQuery(process: group.process, message: group.newest.message))
                        }
                        Button(L.s("diag.copy", "Copy")) {
                            Pasteboard.copy(([Headline.forGroup(group), "\(group.process) \(group.subsystem ?? "") ID \(group.shortID)"] + occurrences.map { "\(Format.date($0.date, time: true)) \($0.message)" }).joined(separator: "\n"))
                        }
                    }
                    .controlSize(.small)
                }
                .padding(.leading, 16)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(p.cardBackground))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(sev == .critical ? p.color(for: .critical).opacity(0.6) : p.cardBorder))
    }
}
