import Foundation
import CheckupCore

/// Free-text technician notes per app (app-notes.json), keyed by bundle id, else name + developer, so a note
/// survives app updates. Empty text deletes the note. Atomic writes.
final class AppNotesStore: ObservableObject {
    static let shared = AppNotesStore(url: SoftFiles.appNotes)

    @Published private(set) var notes: [String: String] = [:]
    private let url: URL

    init(url: URL) {
        self.url = url
        notes = AppPaths.readJSON([String: String].self, from: url) ?? [:]
    }

    /// Pure: key for an app.
    static func key(bundleID: String?, name: String, developer: String?) -> String {
        if let id = bundleID, !id.isEmpty { return id }
        return name.lowercased() + "|" + (developer ?? "").lowercased()
    }

    static func key(_ app: InstalledApp) -> String { key(bundleID: app.bundleID, name: app.name, developer: app.developer) }

    func note(for app: InstalledApp) -> String { notes[Self.key(app)] ?? "" }
    func hasNote(_ app: InstalledApp) -> Bool { !(notes[Self.key(app)] ?? "").isEmpty }

    func set(_ text: String, for app: InstalledApp) {
        let k = Self.key(app)
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if (notes[k] ?? "") == t { return }
        if t.isEmpty { notes.removeValue(forKey: k) } else { notes[k] = t }
        do { try AppPaths.writeJSON(notes, to: url) } catch { AppLog.swallowed(error) }
    }
}
