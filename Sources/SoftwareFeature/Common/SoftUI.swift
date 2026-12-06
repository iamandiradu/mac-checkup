import SwiftUI
import AppKit
import CheckupCore

/// Filter chip (SMD Win style) with an optional count.
struct SoftChip: View {
    let title: String
    var count: Int? = nil
    var severity: Severity? = nil
    let selected: Bool
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(title)
                if let count {
                    Text("\(count)").font(.caption.monospacedDigit())
                        .foregroundStyle(severity.map { Palette.current(scheme).color(for: $0) } ?? .secondary)
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 4)
            .background(Capsule().fill(selected ? Color.accentColor.opacity(0.22) : Color.secondary.opacity(0.10)))
            .overlay(Capsule().stroke(selected ? Color.accentColor.opacity(0.6) : Color.clear))
        }
        .buttonStyle(.plain)
    }
}

/// Small summary tile: big value, caption, optional status colour.
struct StatTile: View {
    let value: String
    let caption: String
    var severity: Severity? = nil
    var action: (() -> Void)? = nil
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let content = VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.title3.weight(.semibold).monospacedDigit())
                .foregroundStyle(severity.map { Palette.current(scheme).color(for: $0) } ?? .primary)
            Text(caption).font(.caption).foregroundStyle(.secondary).lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Palette.current(scheme).cardBackground))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Palette.current(scheme).cardBorder))
        if let action {
            Button(action: action) { content }.buttonStyle(.plain)
        } else {
            content
        }
    }
}

/// Search field with a clear button.
struct SoftSearchField: View {
    let prompt: String
    @Binding var text: String
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField(prompt, text: $text).textFieldStyle(.plain)
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.plain)
                    .help(L.s("soft.ui.clear", "Clear"))
            }
        }
        .padding(6)
        .background(RoundedRectangle(cornerRadius: 7).fill(Color.secondary.opacity(0.10)))
        .frame(maxWidth: 260)
    }
}

/// Icon cache (NSWorkspace icons are expensive to create repeatedly).
@MainActor
enum IconCache {
    private static var cache: [String: NSImage] = [:]
    static func icon(_ path: String) -> NSImage {
        if let i = cache[path] { return i }
        let i = NSWorkspace.shared.icon(forFile: path)
        i.size = NSSize(width: 32, height: 32)
        if cache.count > 2000 { cache.removeAll() }
        cache[path] = i
        return i
    }
}

/// Inline message under a section after an action (error, refused, done).
struct OutcomeBanner: View {
    let outcome: ChangeOutcome?
    var body: some View {
        switch outcome {
        case .failed(let t)?:
            Label(L.s("soft.ui.failed", "It did not work: {0}", t), systemImage: "exclamationmark.triangle").foregroundStyle(.orange).font(.callout).textSelection(.enabled)
        case .refused(let t)?:
            Label(t, systemImage: "lock").foregroundStyle(.secondary).font(.callout)
        default:
            EmptyView()
        }
    }
}

/// Finds the hosting NSWindow (for the floating pinned widget).
struct WindowAccessor: NSViewRepresentable {
    let configure: (NSWindow) -> Void
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        DispatchQueue.main.async { if let w = v.window { configure(w) } }
        return v
    }
    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async { if let w = nsView.window { configure(w) } }
    }
}

enum SoftOpen {
    static func activityMonitor() {
        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app"))
    }
    static func reveal(_ path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }
}
