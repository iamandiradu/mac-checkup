import SwiftUI
import AppKit
import CheckupCore

/// Small shared views of this module.
struct Chip: View {
    var text: String
    var severity: Severity?
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let c = severity.map { Palette.current(scheme).color(for: $0) } ?? Color.secondary
        Text(text).font(.caption.weight(.medium)).padding(.horizontal, 7).padding(.vertical, 2)
            .background(Capsule().fill(c.opacity(0.14))).foregroundStyle(c)
    }
}

struct MonoBox: View {
    var text: String
    var maxHeight: CGFloat = 220
    var body: some View {
        ScrollView {
            Text(text.isEmpty ? " " : text).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading).padding(8)
        }
        .frame(maxHeight: maxHeight)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.05)))
    }
}

struct NumberedSteps: View {
    var steps: [String]
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(steps.enumerated()), id: \.offset) { i, s in
                HStack(alignment: .top, spacing: 6) {
                    Text("\(i + 1).").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                    Text(s).font(.callout).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

enum Pasteboard {
    static func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }
}

/// Label of a page for "Open <page>" buttons.
func pageTitle(_ p: PageID) -> String {
    ModuleRegistry.shared.page(p)?.title() ?? L.s("core.page.\(p.rawValue)", p.rawValue)
}

extension Severity {
    var diagWord: String {
        switch self {
        case .critical: return L.s("diag.sev.serious", "Serious")
        case .warning: return L.s("diag.sev.watch", "Worth watching")
        case .ok: return L.s("diag.sev.routine", "Routine")
        case .info: return L.s("diag.sev.info", "Information")
        case .notTested: return L.s("diag.sev.unknown", "Not known")
        }
    }
}
