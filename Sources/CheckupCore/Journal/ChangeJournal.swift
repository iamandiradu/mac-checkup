import Foundation
import Combine

/// One revertible system change. `original` is what was there BEFORE Mac Checkup first touched the
/// setting and is never overwritten by later changes to the same `key`.
public struct ChangeRecord: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    /// Unique identity of the changed thing, e.g. "pmset.ac.displaysleep" or "launchd.system/com.vendor.agent".
    public var key: String
    /// Module id that owns the change and knows how to revert it.
    public var module: String
    /// Handler name registered by that module with `ChangeJournal.registerReverter`.
    public var kind: String
    public var title: String
    public var detail: String
    public var date: Date
    public var original: JSONValue
    public var applied: JSONValue
    /// Temporary changes ("only while open") are reverted at quit and, after a crash, at next launch.
    public var temporary: Bool
    public var needsAdmin: Bool

    public init(key: String, module: String, kind: String, title: String, detail: String = "",
                original: JSONValue, applied: JSONValue, temporary: Bool = false, needsAdmin: Bool = false) {
        self.id = UUID(); self.key = key; self.module = module; self.kind = kind; self.title = title
        self.detail = detail; self.date = Date(); self.original = original; self.applied = applied
        self.temporary = temporary; self.needsAdmin = needsAdmin
    }
}

/// Journal of revertible changes (change-journal.json). Modules record a change BEFORE applying it,
/// and register a reverter per `kind`. The Tools > History card and Undo links read from here.
public final class ChangeJournal: ObservableObject {
    public static let shared = ChangeJournal(url: AppPaths.file("change-journal.json"))
    public typealias Reverter = @Sendable (ChangeRecord) async -> Bool

    @Published public private(set) var records: [ChangeRecord] = []
    private let url: URL
    private var reverters: [String: Reverter] = [:]
    private let lock = NSLock()

    public init(url: URL) {
        self.url = url
        records = AppPaths.readJSON([ChangeRecord].self, from: url) ?? []
    }

    /// Registers how to undo changes of one kind ("<module>.<name>"). Call from the module's onLaunch.
    public func registerReverter(kind: String, _ reverter: @escaping Reverter) {
        lock.lock(); reverters[kind] = reverter; lock.unlock()
    }

    /// Records a change. If an active record with the same key exists, its ORIGINAL is kept and only
    /// `applied`, `date`, `temporary` are updated. Returns the stored record.
    @discardableResult
    public func record(_ change: ChangeRecord) -> ChangeRecord {
        lock.lock()
        var stored = change
        var list = records
        if let i = list.firstIndex(where: { $0.key == change.key }) {
            stored = list[i]
            stored.applied = change.applied; stored.date = change.date
            stored.temporary = change.temporary; stored.title = change.title; stored.detail = change.detail
            list[i] = stored
        } else {
            list.append(stored)
        }
        lock.unlock()
        publish(list)
        AppLog.info("change recorded: \(stored.key) — \(stored.title)")
        return stored
    }

    /// Removes a record without reverting (e.g. the user made the change permanent, or the value is back to original).
    public func forget(key: String) {
        lock.lock(); let list = records.filter { $0.key != key }; lock.unlock()
        publish(list)
    }

    public func record(forKey key: String) -> ChangeRecord? { records.first { $0.key == key } }
    public func records(module: String) -> [ChangeRecord] { records.filter { $0.module == module } }
    public var temporaryRecords: [ChangeRecord] { records.filter { $0.temporary } }

    /// Reverts one change through its module's reverter; on success the record is removed.
    @discardableResult
    public func revert(_ id: UUID) async -> Bool {
        guard let rec = records.first(where: { $0.id == id }) else { return false }
        guard let reverter = reverter(for: rec.kind) else {
            AppLog.warning("no reverter registered for \(rec.kind)")
            return false
        }
        let ok = await reverter(rec)
        if ok {
            forget(key: rec.key)
            ActivityLog.shared.add(tool: rec.title, note: L.s("core.journal.reverted", "Put back to the original value"), kind: .info)
        }
        return ok
    }

    private func reverter(for kind: String) -> Reverter? {
        lock.lock(); defer { lock.unlock() }
        return reverters[kind]
    }

    private func publish(_ list: [ChangeRecord]) {
        try? AppPaths.writeJSON(list, to: url)
        if Thread.isMainThread { records = list } else { DispatchQueue.main.async { self.records = list } }
    }
}

/// "What was run from here" history (tool-activity.json, newest first, last 30 entries).
public final class ActivityLog: ObservableObject {
    public static let shared = ActivityLog(url: AppPaths.file("tool-activity.json"))
    public enum Kind: String, Codable, Sendable { case ok, warn, info }
    public struct Entry: Codable, Identifiable, Equatable, Sendable {
        public var id: UUID = UUID()
        public var tool: String
        public var note: String
        public var kind: Kind
        public var date: Date = Date()
    }
    public static let limit = 30

    @Published public private(set) var entries: [Entry] = []
    private let url: URL

    public init(url: URL) {
        self.url = url
        entries = AppPaths.readJSON([Entry].self, from: url) ?? []
    }

    public func add(tool: String, note: String, kind: Kind = .ok) {
        let entry = Entry(tool: tool, note: note, kind: kind)
        AppLog.info("activity: \(tool) — \(note)")
        let apply = {
            self.entries = Array(([entry] + self.entries).prefix(ActivityLog.limit))
            try? AppPaths.writeJSON(self.entries, to: self.url)
        }
        if Thread.isMainThread { apply() } else { DispatchQueue.main.async(execute: apply) }
    }

    /// Date of the newest entry for a tool name (e.g. last diagnostic export).
    public func last(tool: String) -> Date? { entries.first { $0.tool == tool }?.date }
}
