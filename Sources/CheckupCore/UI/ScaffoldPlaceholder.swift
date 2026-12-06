import SwiftUI

/// Placeholder body used by the scaffold until a module is implemented. Implementers replace the
/// page body; this view stays in core for pages that are intentionally informational.
public struct ScaffoldPlaceholder: View {
    let title: String
    let schema: String
    public init(title: String, schema: String) { self.title = title; self.schema = schema }
    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            PageHeader(title, subtitle: L.s("core.scaffold.subtitle", "This page is not implemented yet."))
            SectionCard {
                Text(L.s("core.scaffold.schema", "Implementation schema: {0}", schema)).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(20)
    }
}
