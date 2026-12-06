import Foundation
import CheckupCore

/// Recommendations panel model and the shared clean-up preview store (used by the Overview "Free up space" card,
/// the per-volume "Clean up" button and the Space usage tab).
public enum Recommendations {
    /// Pure: the two groups, largest first; quick look thumbnails at the end of the safe group.
    public static func groups(_ items: [CleanItem]) -> (safe: [CleanItem], checkFirst: [CleanItem]) {
        let safe = items.filter { $0.safe }.sorted { ($0.bytes, $1.id) > ($1.bytes, $0.id) }
        let check = items.filter { !$0.safe }.sorted { $0.bytes > $1.bytes }
        return (safe, check)
    }

    /// Pure: ids ticked by default ("Select safe" — the safe group only, items with something to free).
    public static func defaultSelection(_ items: [CleanItem]) -> Set<String> {
        Set(items.filter { $0.safe && !$0.optIn && ($0.bytes > 0 || $0.id == "quicklook") }.map(\.id))
    }

    /// Pure: KPI figures (safe to remove, check first).
    public static func totals(_ items: [CleanItem]) -> (safe: UInt64, checkFirst: UInt64) {
        (items.filter(\.safe).reduce(0) { $0 + $1.bytes }, items.filter { !$0.safe }.reduce(0) { $0 + $1.bytes })
    }

    /// Pure: free-space thresholds for the boot volume (health check and notification).
    public static func spaceSeverity(freeFraction f: Double) -> Severity {
        f < 0.05 ? .critical : f < 0.10 ? .warning : .ok
    }
}

@MainActor
public final class CleanupStore: ObservableObject {
    public static let shared = CleanupStore()
    @Published public private(set) var items: LoadState<[CleanItem]> = .empty("")
    @Published public var selection: Set<String> = []
    @Published public private(set) var lastResult: CleanResult?
    @Published public private(set) var cleaning = false
    @Published public var showSheet = false

    public func load() async {
        items = .loading
        let list = await Cleaner.candidates(home: FileManager.default.homeDirectoryForCurrentUser)
        items = .loaded(list)
        selection = Recommendations.defaultSelection(list)
    }

    public var selectedItems: [CleanItem] { (items.value ?? []).filter { selection.contains($0.id) } }

    /// Confirms with the total and the list, then cleans.
    public func cleanSelected() async {
        let chosen = selectedItems
        guard !chosen.isEmpty else { return }
        let total = chosen.reduce(0) { $0 + $1.bytes }
        let permanent = chosen.filter { !$0.toTrash }
        var details = chosen.map { "\($0.title): \(Format.bytes($0.bytes))" + ($0.toTrash ? " → " + L.s("storage.clean.to-trash", "Trash") : "") }
        details += chosen.compactMap(Cleaner.command(for:))
        if !permanent.isEmpty { details.append(L.s("storage.clean.permanent-note", "Caches, logs and the emptied Trash are deleted for good and cannot be undone.")) }
        guard Confirm.ask(title: L.s("storage.clean.confirm.title", "Clean up {0}?", Format.bytes(total)),
                          message: L.s("storage.clean.confirm.msg", "These items will be removed. Files from Downloads, backups and Mail go to the Trash, so you can still restore them."),
                          details: details, confirmTitle: L.s("storage.clean.confirm.button", "Clean up"), destructive: !permanent.isEmpty) else { return }
        cleaning = true
        let r = await Cleaner.clean(chosen)
        cleaning = false
        lastResult = r
        await load()
        Task { await StorageStore.shared.reload() }
    }
}
