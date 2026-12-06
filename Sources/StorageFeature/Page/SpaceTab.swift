import SwiftUI
import AppKit
import CheckupCore

struct SpaceTab: View {
    @ObservedObject private var scanner = SpaceScanner.shared
    @ObservedObject private var store = StorageStore.shared
    @ObservedObject private var cleanup = CleanupStore.shared
    @State private var mode = 0
    @State private var filter: LargestFiles.Filter = .all
    @State private var path: [SpaceNode] = []
    @State private var selected: SpaceNode?
    @State private var selectedFile: LargeFile?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            volumeBar
            kpis
            HStack(alignment: .top, spacing: 14) {
                VStack(alignment: .leading, spacing: 8) { mainArea }
                    .frame(maxWidth: .infinity)
                RecommendationsPanel().frame(width: 300)
            }
        }
        .onAppear {
            if cleanup.items.value == nil { Task { await cleanup.load() } }
        }
        .sheet(isPresented: $cleanup.showSheet) { CleanupSheet() }
    }

    var mountedVolumes: [VolumeInfo] {
        store.loadedDisks.flatMap { $0.volumes }.filter { $0.mountPoint != nil && $0.isUserFacing && !$0.isLocked && !$0.isSealedSystem }
    }

    func scanURL(_ v: VolumeInfo) -> URL {
        let mp = v.mountPoint ?? "/"
        return URL(fileURLWithPath: mp == "/" ? "/System/Volumes/Data" : mp)
    }

    var volumeBar: some View {
        HStack(spacing: 8) {
            ForEach(mountedVolumes) { v in
                Button { path = []; selected = nil; scanner.scan(root: scanURL(v)) } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(v.name).font(.callout.weight(.medium)).lineLimit(1)
                        if let used = v.usedBytes, v.sizeBytes > 0 {
                            BlockBar(fraction: Double(used) / Double(v.sizeBytes), blocks: 10).frame(width: 90, height: 5)
                        }
                        if let f = v.freeBytes { Text(L.s("storage.vol.free", "{0} free", Format.bytes(f))).font(.caption2).foregroundStyle(.secondary) }
                    }
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 8).fill(scanner.root == scanURL(v) ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.08)))
                }
                .buttonStyle(.plain)
                .disabled(scanner.scanning)
            }
            Button(L.s("storage.space.folder", "Choose folder…")) { chooseFolder() }.disabled(scanner.scanning)
            Spacer()
            if scanner.scanning {
                Button(L.s("storage.stop", "Stop")) { scanner.cancel() }
            } else if let r = scanner.root {
                Button(L.s("storage.space.again", "Scan again")) { path = []; selected = nil; scanner.scan(root: r) }
            }
            if case .loaded(let res) = scanner.state {
                Text(L.s("storage.space.status", "{0} files · {1}", Format.number(Double(res.files), decimals: 0), Format.duration(max(1, res.duration))))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    func chooseFolder() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false; p.allowsMultipleSelection = false
        if p.runModal() == .OK, let u = p.url { path = []; selected = nil; scanner.scan(root: u) }
    }

    var kpis: some View {
        let t = Recommendations.totals(cleanup.items.value ?? [])
        let volume = mountedVolumes.first { scanURL($0) == scanner.root }
        return HStack(spacing: 12) {
            kpi(L.s("storage.space.kpi.free-after", "Free after clean-up"), volume?.freeBytes.map { Format.bytes($0 + t.safe) })
            kpi(L.s("storage.space.kpi.safe", "Safe to remove"), Format.bytes(t.safe))
            kpi(L.s("storage.space.kpi.check", "Check first"), Format.bytes(t.checkFirst))
            kpi(L.s("storage.space.kpi.scanned", "Scanned"), scanned)
        }
    }

    var scanned: String {
        if case .loaded(let r) = scanner.state { return Format.bytes(r.root.size) }
        return L.s("storage.space.not-yet", "not yet")
    }

    func kpi(_ title: String, _ value: String?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value ?? "").font(.title3.weight(.semibold))
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.07)))
    }

    @ViewBuilder var mainArea: some View {
        switch scanner.state {
        case .empty(let t):
            StateView(.empty(t.isEmpty ? L.s("storage.space.pick", "Choose a volume or a folder to see what takes the space.") : t))
        case .loading:
            VStack(spacing: 8) {
                ProgressView()
                Text(L.s("storage.space.scanning", "Scanning… {0} files", Format.number(Double(scanner.filesSeen), decimals: 0)))
                Text(scanner.currentFolder).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, minHeight: 300)
        case .failed(let t):
            VStack { StateView(.failed(t)); if let r = scanner.root { Button(L.s("storage.retry", "Retry")) { scanner.scan(root: r) } } }
        case .noPermission(let hint, let action):
            StateView(.noPermission(hint: hint, action: action))
        case .loaded(let res):
            Picker("", selection: $mode) {
                Text(L.s("storage.space.mode.folders", "Folders")).tag(0)
                Text(L.s("storage.space.mode.largest", "Largest files")).tag(1)
            }
            .pickerStyle(.segmented).labelsHidden().frame(width: 260)
            if res.unreadableFolders > 0 && !Permissions.hasFullDiskAccess {
                HStack {
                    Image(systemName: "lock").foregroundStyle(.secondary)
                    Text(L.s("storage.space.fda", "{0} folders could not be read. Full Disk Access gives complete results (Mail, Messages, other apps' data).", res.unreadableFolders)).font(.caption)
                    Button(L.s("storage.space.fda-open", "Open settings")) { SettingsPane.open(SettingsPane.fullDiskAccess) }.controlSize(.small)
                }
            }
            if mode == 0 { folders(res) } else { largest(res) }
        }
    }

    @ViewBuilder func folders(_ res: SpaceScanResult) -> some View {
        let current = path.last ?? res.root
        HStack(spacing: 4) {
            Button(res.root.name) { path = []; selected = nil }.buttonStyle(.accentLink)
            ForEach(Array(path.enumerated()), id: \.offset) { i, n in
                Text("›").foregroundStyle(.secondary)
                Button(n.name) { path = Array(path.prefix(i + 1)); selected = nil }.buttonStyle(.accentLink)
            }
            Spacer()
        }
        .font(.caption)
        let volume = StorageStore.shared.loadedDisks.flatMap(\.volumes).first(where: { $0.mountPoint.map { URL(fileURLWithPath: $0 == "/" ? "/System/Volumes/Data" : $0) } == scanner.root })
        let extras = path.isEmpty ? SpaceExtras.blocks(usedBytes: volume?.usedBytes, scannedBytes: res.root.size, purgeableBytes: volume?.purgeableBytes) : []
        TreemapView(node: current, extras: extras, onOpen: { n in
            if n.isDirectory && !n.children.isEmpty { path.append(n); selected = nil } else { selected = n }
        }, onSelect: { selected = $0 })
        .frame(minHeight: 320)
        if let sys = extras.first(where: { $0.kind == .system }) {
            Text(L.s("storage.space.system-diff", "System & snapshots (not in the map): {0}. That is space used by macOS, local snapshots and files you cannot read.", Format.bytes(sys.bytes)))
                .font(.caption).foregroundStyle(.secondary)
        }
        if let purge = extras.first(where: { $0.kind == .purgeable }) {
            Text(L.s("storage.space.purgeable-x", "Purgeable: {0}. Space macOS can free on its own when it is needed (iCloud copies, caches, snapshots).", Format.bytes(purge.bytes)))
                .font(.caption).foregroundStyle(.secondary)
        }
        if let s = selected { SelectedItemPanel(url: s.url, size: s.size, modified: s.modified, category: s.category, isDirectory: s.isDirectory, files: s.fileCount) }
    }

    @ViewBuilder func largest(_ res: SpaceScanResult) -> some View {
        Picker("", selection: $filter) { ForEach(LargestFiles.Filter.allCases) { Text($0.title).tag($0) } }
            .pickerStyle(.segmented).labelsHidden()
        let list = LargestFiles.apply(filter, to: res.largest)
        if list.isEmpty {
            StateView(.empty(L.s("storage.space.none-filter", "No large files of this kind.")))
        } else {
            List(list, selection: Binding(get: { selectedFile?.id }, set: { id in selectedFile = list.first { $0.id == id } })) { f in
                HStack {
                    Circle().fill(StorageUI.color(f.category, dark: scheme == .dark)).frame(width: 8, height: 8)
                    Text(f.url.lastPathComponent).lineLimit(1)
                    Text((f.url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    if let a = LargestFiles.age(f.modified) { Text(a).font(.caption).foregroundStyle(.secondary) }
                    Text(Format.bytes(f.size)).font(.callout.monospacedDigit())
                }
                .tag(f.id)
            }
            .frame(minHeight: 300)
            if let f = selectedFile { SelectedItemPanel(url: f.url, size: f.size, modified: f.modified, category: f.category, isDirectory: false, files: 1) }
        }
    }
}

/// Blocks drawn next to the scanned folders at the top level of a volume: space the scan cannot see.
struct SpaceExtra: Equatable {
    enum Kind: String { case system, purgeable }
    var kind: Kind
    var bytes: UInt64
    var id: String { "__" + kind.rawValue }
    var title: String {
        switch kind {
        case .system: return L.s("storage.space.block.system", "System & snapshots")
        case .purgeable: return L.s("storage.space.block.purgeable", "Purgeable")
        }
    }
}

enum SpaceExtras {
    /// Pure: purgeable space and the rest of the used space the scan did not see (macOS, local snapshots, unreadable
    /// files). Hard links and clones can make the scan larger than the used space; then there is no system block.
    static func blocks(usedBytes: UInt64?, scannedBytes: UInt64, purgeableBytes: UInt64?) -> [SpaceExtra] {
        var out: [SpaceExtra] = []
        let purge = purgeableBytes ?? 0
        if let used = usedBytes, used > scannedBytes {
            let hidden = used - scannedBytes
            let system = hidden > purge ? hidden - purge : 0
            if system > 0 { out.append(SpaceExtra(kind: .system, bytes: system)) }
        }
        if purge > 0 { out.append(SpaceExtra(kind: .purgeable, bytes: purge)) }
        return out
    }
}

struct TreemapView: View {
    let node: SpaceNode
    var extras: [SpaceExtra] = []
    var onOpen: (SpaceNode) -> Void
    var onSelect: (SpaceNode) -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        GeometryReader { g in
            let total = Double(max(1, node.size))
            let big = node.children.filter { Double($0.size) / total >= 0.004 }
            let small = node.children.filter { Double($0.size) / total < 0.004 }.reduce(UInt64(0)) { $0 + $1.size } + node.smallBytes
            let items: [(id: String, weight: Double)] = big.map { (id: $0.id, weight: Double($0.size)) } + (small > 0 ? [(id: "__smaller", weight: Double(small))] : [])
                + extras.map { (id: $0.id, weight: Double($0.bytes)) }
            let rects = Treemap.layout(items, in: CGRect(origin: .zero, size: g.size))
            ZStack(alignment: .topLeading) {
                ForEach(rects, id: \.id) { r in
                    let n = big.first { $0.id == r.id }
                    let extra = extras.first { $0.id == r.id }
                    let cat: SpaceCategory = n?.category ?? (extra?.kind == .system ? .macOS : .smaller)
                    let color = StorageUI.color(cat, dark: scheme == .dark)
                    let name = n?.name ?? extra?.title ?? SpaceCategory.smaller.title
                    let bytes = n?.size ?? extra?.bytes ?? small
                    ZStack(alignment: .topLeading) {
                        if extra != nil {
                            Rectangle().fill(color.opacity(0.35))
                            HatchPattern().stroke(color.opacity(0.7), lineWidth: 1)
                        } else {
                            Rectangle().fill(color.opacity(n?.isDirectory == true ? 0.85 : 0.65))
                        }
                        Rectangle().stroke(Color.black.opacity(0.25), lineWidth: 0.5)
                        if r.rect.width > 60 && r.rect.height > 28 {
                            VStack(alignment: .leading, spacing: 0) {
                                Text(name).font(.caption.weight(.medium)).lineLimit(1)
                                Text(Format.bytes(bytes)).font(.caption2)
                            }
                            .foregroundStyle(extra != nil ? Color.primary : Color.white).padding(3)
                        }
                    }
                    .frame(width: r.rect.width, height: r.rect.height)
                    .clipped()
                    .offset(x: r.rect.minX, y: r.rect.minY)
                    .help("\(name) · \(Format.bytes(bytes)) · \(extra == nil ? cat.title : L.s("storage.space.block.not-scanned", "not part of the scan"))")
                    .onTapGesture(count: 2) { if let n { onOpen(n) } }
                    .onTapGesture { if let n { onSelect(n) } }
                    .contextMenu {
                        if let n {
                            Button(L.s("storage.vol.reveal", "Show in Finder")) { StorageUI.reveal(n.url.path) }
                            if n.isDirectory { Button(L.s("storage.space.open-inside", "Show inside")) { onOpen(n) } }
                            Button(L.s("storage.space.copy-path", "Copy path")) { StorageUI.copy(n.url.path) }
                        }
                    }
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }
}

/// Diagonal hatching for blocks that are not folders (purgeable, system & snapshots).
struct HatchPattern: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let step: CGFloat = 8
        var x = -rect.height
        while x < rect.width {
            p.move(to: CGPoint(x: rect.minX + x, y: rect.maxY))
            p.addLine(to: CGPoint(x: rect.minX + x + rect.height, y: rect.minY))
            x += step
        }
        return p
    }
}

struct SelectedItemPanel: View {
    let url: URL
    let size: UInt64
    let modified: Date?
    let category: SpaceCategory
    let isDirectory: Bool
    let files: Int
    @State private var message: String?

    var body: some View {
        SectionCard(url.lastPathComponent, subtitle: (url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 16) {
                    Text(Format.bytes(size)).font(.headline)
                    if isDirectory { Text(L.s("storage.space.files", "{0} files", files)).foregroundStyle(.secondary) }
                    if let a = LargestFiles.age(modified) { Text(L.s("storage.space.changed", "changed {0}", a)).foregroundStyle(.secondary) }
                    Text(category.title).foregroundStyle(.secondary)
                }
                HStack {
                    Button(L.s("storage.vol.reveal", "Show in Finder")) { StorageUI.reveal(url.path) }
                    Button(L.s("storage.space.copy-path", "Copy path")) { StorageUI.copy(url.path) }
                    Button(L.s("storage.space.trash", "Move to Trash…")) { trash() }
                }
                if let message { Text(message).font(.caption) }
            }
        }
    }

    func trash() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        if LargestFiles.isProtected(url, home: home) {
            message = L.s("storage.space.protected", "This folder belongs to macOS or holds your account; it cannot be moved to the Trash from here.")
            return
        }
        var details = [url.path, Format.bytes(size)]
        if isDirectory { details.append(L.s("storage.space.files", "{0} files", files)) }
        if LargestFiles.isProgram(url) { details.append(L.s("storage.space.program-warn", "This belongs to an app. Removing it may break the app; uninstall the app instead if you no longer need it.")) }
        guard Confirm.ask(title: L.s("storage.space.trash.title", "Move “{0}” to the Trash?", url.lastPathComponent),
                          message: L.s("storage.space.trash.msg", "You can restore it from the Trash until you empty it."),
                          details: details, confirmTitle: L.s("storage.space.trash", "Move to Trash…")) else { return }
        do {
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
            ActivityLog.shared.add(tool: "Move to Trash", note: "\(url.lastPathComponent) (\(Format.bytes(size)))")
            SpaceScanner.shared.removed(url)
            message = L.s("storage.space.trashed", "Moved to the Trash.")
        } catch {
            message = L.s("storage.space.trash-failed", "Could not move it to the Trash: {0}", error.localizedDescription)
        }
    }
}

struct RecommendationsPanel: View {
    @ObservedObject private var cleanup = CleanupStore.shared

    var body: some View {
        SectionCard(L.s("storage.rec.title", "Recommendations")) {
            cleanup.items.view(loadingText: L.s("storage.free.measuring", "Measuring…")) { items in
                VStack(alignment: .leading, spacing: 8) {
                    CleanupList(items: items)
                    HStack {
                        Button(L.s("storage.rec.select-safe", "Select safe")) { cleanup.selection = Recommendations.defaultSelection(items) }
                        Spacer()
                        Button(L.s("storage.clean.confirm.button", "Clean up")) { Task { await cleanup.cleanSelected() } }
                            .buttonStyle(.borderedProminent).disabled(cleanup.selection.isEmpty || cleanup.cleaning)
                    }
                    if let r = cleanup.lastResult {
                        Text(L.s("storage.rec.done", "{0} freed. Scan again to update the map.", Format.bytes(r.freedBytes))).font(.caption)
                        if r.skipped > 0 { Text(L.s("storage.rec.skipped", "{0} items were skipped (in use or no permission).", r.skipped)).font(.caption).foregroundStyle(.secondary) }
                    }
                }
            }
        }
    }
}

struct CleanupList: View {
    let items: [CleanItem]
    @ObservedObject private var cleanup = CleanupStore.shared

    var body: some View {
        let g = Recommendations.groups(items)
        VStack(alignment: .leading, spacing: 6) {
            Text(L.s("storage.rec.safe", "Safe to remove")).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            ForEach(g.safe) { row($0) }
            if !g.checkFirst.isEmpty {
                Text(L.s("storage.rec.check", "Check first (moved to the Trash)")).font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 4)
                ForEach(g.checkFirst) { row($0) }
            }
        }
    }

    func row(_ i: CleanItem) -> some View {
        Toggle(isOn: Binding(get: { cleanup.selection.contains(i.id) }, set: { on in
            if on { cleanup.selection.insert(i.id) } else { cleanup.selection.remove(i.id) }
        })) {
            VStack(alignment: .leading, spacing: 1) {
                HStack { Text(i.title).font(.callout); Spacer(); if i.bytes > 0 { Text(Format.bytes(i.bytes)).font(.callout.monospacedDigit()) } }
                Text(i.explanation).font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .toggleStyle(.checkbox)
    }
}

/// Shared clean-up preview (Overview "Free up space", volume "Clean up").
struct CleanupSheet: View {
    @ObservedObject private var cleanup = CleanupStore.shared
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L.s("storage.free.title", "Free up space")).font(.title2.weight(.semibold))
            ScrollView {
                cleanup.items.view(loadingText: L.s("storage.free.measuring", "Measuring…")) { CleanupList(items: $0) }
            }
            .frame(minHeight: 300)
            let total = cleanup.selectedItems.reduce(0) { $0 + $1.bytes }
            HStack {
                Text(L.s("storage.clean.total", "Selected: {0}", Format.bytes(total))).font(.headline)
                Spacer()
                Button(L.s("storage.close", "Close")) { cleanup.showSheet = false }
                Button(L.s("storage.clean.confirm.button", "Clean up")) { Task { await cleanup.cleanSelected() } }
                    .buttonStyle(.borderedProminent).disabled(cleanup.selection.isEmpty || cleanup.cleaning)
            }
            if let r = cleanup.lastResult {
                Text(L.s("storage.rec.done", "{0} freed. Scan again to update the map.", Format.bytes(r.freedBytes))).font(.caption)
            }
        }
        .padding(20)
        .frame(width: 560)
    }
}
