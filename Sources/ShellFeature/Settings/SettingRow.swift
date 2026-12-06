import SwiftUI
import CheckupCore

/// Ids of rows matching the current search (nil = no search active).
private struct SettingsFilterKey: EnvironmentKey { static let defaultValue: Set<String>? = nil }
extension EnvironmentValues {
    var settingsFilter: Set<String>? {
        get { self[SettingsFilterKey.self] }
        set { self[SettingsFilterKey.self] = newValue }
    }
}

/// One settings row: icon tile, title, optional description, trailing control, "changed from default" dot
/// with a "Default" link, optional "Recommended" badge, and optional content below.
struct SettingRow<Control: View, Below: View>: View {
    @Environment(\.settingsFilter) private var filter
    @Environment(\.theme) private var theme
    let id: String
    var symbol: String
    var subtitle: String?
    var changed: Bool
    var recommended: Bool
    var onReset: (() -> Void)?
    let control: Control
    let below: Below

    init(_ id: String, symbol: String, subtitle: String? = nil, changed: Bool = false, recommended: Bool = false,
         onReset: (() -> Void)? = nil, @ViewBuilder control: () -> Control, @ViewBuilder below: () -> Below) {
        self.id = id; self.symbol = symbol; self.subtitle = subtitle; self.changed = changed
        self.recommended = recommended; self.onReset = onReset
        self.control = control(); self.below = below()
    }

    var title: String {
        guard let e = SettingsIndex.entry(id) else { return id }
        return LanguageStore.shared.text(e.titleKey, fallback: e.fallback)
    }

    var body: some View {
        if filter == nil || filter!.contains(id) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .center, spacing: 10) {
                    Image(systemName: symbol)
                        .font(.system(size: 13 * theme.scale, weight: .medium))
                        .foregroundStyle(.tint)
                        .frame(width: 28 * theme.scale, height: 28 * theme.scale)
                        .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(title).font(.body.weight(.medium))
                            if recommended {
                                Text(L.s("shell.settings.recommended", "Recommended"))
                                    .font(.caption2.weight(.semibold)).padding(.horizontal, 5).padding(.vertical, 1)
                                    .foregroundStyle(.tint).background(Color.accentColor.opacity(0.12), in: Capsule())
                            }
                            if changed {
                                Circle().fill(Color.accentColor).frame(width: 6, height: 6)
                                    .help(L.s("shell.settings.changedHelp", "Changed from the default"))
                                if let onReset {
                                    Button(L.s("shell.settings.default", "Default"), action: onReset)
                                        .buttonStyle(.accentLink).font(.caption)
                                        .help(L.s("shell.settings.defaultHelp", "Restore the default value"))
                                }
                            }
                        }
                        if let subtitle { Text(subtitle).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                    }
                    Spacer(minLength: 8)
                    control
                }
                below
            }
            .padding(.vertical, 4)
            .id("row-\(id)")
        }
    }
}

extension SettingRow where Below == EmptyView {
    init(_ id: String, symbol: String, subtitle: String? = nil, changed: Bool = false, recommended: Bool = false,
         onReset: (() -> Void)? = nil, @ViewBuilder control: () -> Control) {
        self.init(id, symbol: symbol, subtitle: subtitle, changed: changed, recommended: recommended, onReset: onReset,
                  control: control, below: { EmptyView() })
    }
}

/// Card for one settings section; hidden while a search matches none of its rows.
struct SettingsSectionCard<Content: View>: View {
    @Environment(\.settingsFilter) private var filter
    let section: SettingsSection
    var subtitle: String?
    let content: Content

    init(_ section: SettingsSection, subtitle: String? = nil, @ViewBuilder content: () -> Content) {
        self.section = section; self.subtitle = subtitle; self.content = content()
    }

    var body: some View {
        let ids = Set(SettingsIndex.entries.filter { $0.section == section }.map(\.id))
        if filter == nil || !filter!.isDisjoint(with: ids) {
            SectionCard(section.title, subtitle: subtitle) {
                VStack(alignment: .leading, spacing: 6) { content }
            }
            .id(section.id)
        }
    }
}

/// Chip-style single choice (Auto / 90 / 95 …, Saver / Normal / Fast).
struct ChoiceChips<T: Hashable>: View {
    let options: [T]
    let selection: T
    let label: (T) -> String
    let onSelect: (T) -> Void

    var body: some View {
        HStack(spacing: 4) {
            ForEach(options, id: \.self) { o in
                let on = o == selection
                Button { onSelect(o) } label: {
                    Text(label(o)).font(.callout).padding(.horizontal, 9).padding(.vertical, 4)
                        .foregroundStyle(on ? Color.white : Color.primary)
                        .background(on ? Color.accentColor : Color.secondary.opacity(0.12), in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
    }
}

/// Multi-select chips for metrics (keeps the order of `all`).
struct MetricChips: View {
    let all: [MenuBarMetric]
    let selected: [MenuBarMetric]
    var limit: Int = 8
    let onChange: ([MenuBarMetric]) -> Void

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 6, alignment: .leading)], alignment: .leading, spacing: 6) {
            ForEach(all, id: \.self) { m in
                let on = selected.contains(m)
                Button {
                    var next = selected
                    if on { next.removeAll { $0 == m } } else if next.count < limit { next.append(m) }
                    onChange(all.filter { next.contains($0) })
                } label: {
                    Label(m.title, systemImage: m.symbol).font(.caption).lineLimit(1)
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .foregroundStyle(on ? Color.white : Color.primary)
                        .background(on ? Color.accentColor : Color.secondary.opacity(0.12), in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
    }
}
