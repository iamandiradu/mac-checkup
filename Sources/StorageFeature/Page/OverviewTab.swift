import SwiftUI
import CheckupCore

struct OverviewTab: View {
    @ObservedObject private var store = StorageStore.shared
    @ObservedObject private var cleanup = CleanupStore.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                let disks = store.loadedDisks
                if disks.count >= 3 {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)], spacing: 14) {
                        ForEach(disks) { DiskCard(disk: $0) }
                    }
                } else {
                    ForEach(disks) { DiskCard(disk: $0) }
                }
                AllDrivesActivityCard()
                MaintenanceSection()
                FreeSpaceCard()
            }
            .padding(.bottom, 20)
        }
        .sheet(isPresented: $cleanup.showSheet) { CleanupSheet() }
    }
}

struct DiskCard: View {
    let disk: PhysicalDisk
    @ObservedObject private var store = StorageStore.shared
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let v = store.verdict(for: disk)
        let p = Palette.current(scheme)
        SectionCard(nil, alert: v.severity >= .warning ? v.severity : nil) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: disk.kind.symbol).font(.system(size: 30)).foregroundStyle(p.color(for: v.severity == .notTested ? .info : v.severity))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(disk.model).font(.headline).lineLimit(2).help(disk.model)
                        Text(identityLine).font(.caption).foregroundStyle(.secondary)
                        if let link = disk.linkSpeed {
                            Text(link).font(.caption).foregroundStyle(disk.linkSlow ? p.warning : .secondary)
                        }
                        if disk.busProtocol.lowercased().contains("usb") {
                            Text(L.s("storage.card.usb-serial", "USB adapters often report their own serial number, not the drive's."))
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 4) {
                        StatusPill(v.word, severity: v.severity)
                        Text(Format.bytes(disk.sizeBytes)).font(.title3.weight(.semibold))
                        if let s = disk.serial { Text(s).font(.caption2.monospaced()).foregroundStyle(.secondary).textSelection(.enabled) }
                    }
                }
                if !v.reasons.isEmpty {
                    ProblemList(v.reasons, allGoodText: "", limit: 3)
                }
                HealthStrip(disk: disk, verdict: v, forecast: SmartHistory.forecast(store.history(for: disk)))
                VolumeMap(disk: disk)
                let extra = store.extraProblems(for: disk)
                if !extra.isEmpty {
                    DisclosureGroup(L.s("storage.extra.title", "Why the drive may feel slow ({0})", extra.count)) {
                        ProblemList(extra, allGoodText: "")
                    }
                }
                DiskActivityView(diskID: disk.id)
            }
        }
    }

    var identityLine: String {
        var parts = [disk.isInternal ? L.s("storage.card.internal", "Internal") : L.s("storage.card.external", "External"),
                     disk.busProtocol.isEmpty ? nil : disk.busProtocol,
                     disk.isSolidState ? "SSD" : (disk.isRotational ? L.s("storage.card.hdd", "Hard disk") : nil),
                     disk.partitionScheme, disk.firmware.map { "FW " + $0 }].compactMap { $0 }
        parts.append(disk.id)
        return parts.joined(separator: " · ")
    }
}

/// Container / partition map and one row per volume.
struct VolumeMap: View {
    let disk: PhysicalDisk
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let p = Palette.current(scheme)
        let vols = disk.volumes.filter { $0.isUserFacing || $0.mountPoint != nil && !$0.isOSInternal }
        let containers = Dictionary(grouping: vols.filter { $0.containerID != nil }, by: { $0.containerID! })
        VStack(alignment: .leading, spacing: 8) {
            ForEach(containers.keys.sorted(), id: \.self) { cid in
                let list = containers[cid] ?? []
                let all = disk.volumes.filter { $0.containerID == cid }
                if let first = list.first {
                    let size = Double(max(1, first.sizeBytes))
                    VStack(alignment: .leading, spacing: 4) {
                        GeometryReader { g in
                            HStack(spacing: 1) {
                                ForEach(all.sorted { ($0.usedBytes ?? 0) > ($1.usedBytes ?? 0) }, id: \.id) { v in
                                    let w = max(2, g.size.width * CGFloat(Double(v.usedBytes ?? 0) / size))
                                    Rectangle().fill(v.isUserFacing ? p.chartBlue : p.chartGray).frame(width: w)
                                        .help("\(v.name): \(Format.bytes(v.usedBytes ?? 0))")
                                }
                                Rectangle().fill(p.cardBorder)
                            }
                        }
                        .frame(height: 12).clipShape(RoundedRectangle(cornerRadius: 3))
                        Text(L.s("storage.apfs.shared", "APFS container {0}: its volumes share {1} free of {2}.", cid, Format.bytes(first.freeBytes ?? 0), Format.bytes(first.sizeBytes)))
                            .font(.caption).foregroundStyle(.secondary)
                        if let purge = list.compactMap(\.purgeableBytes).max(), purge > 0 {
                            Text(L.s("storage.apfs.purgeable", "Another {0} is purgeable (macOS frees it when needed).", Format.bytes(purge)))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    ForEach(list) { VolumeRow(volume: $0, shared: true) }
                }
            }
            ForEach(vols.filter { $0.containerID == nil }) { VolumeRow(volume: $0, shared: false) }
        }
    }
}

struct VolumeRow: View {
    let volume: VolumeInfo
    let shared: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let p = Palette.current(scheme)
        let f = volume.freeFraction
        let sev = f.map { Recommendations.spaceSeverity(freeFraction: $0) } ?? .ok
        HStack(spacing: 10) {
            Image(systemName: volume.isLocked ? "lock.fill" : (volume.isSealedSystem ? "lock.shield" : "externaldrive.fill"))
                .foregroundStyle(.secondary).frame(width: 16)
            VStack(alignment: .leading, spacing: 1) {
                Text(volume.name).font(.callout.weight(.medium))
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            .frame(minWidth: 180, alignment: .leading)
            if volume.isLocked {
                Text(L.s("storage.vol.locked", "Locked. Unlock it in Finder to see its contents.")).font(.caption).foregroundStyle(p.warning)
            } else if let used = volume.usedBytes, volume.sizeBytes > 0 {
                BlockBar(fraction: Double(used) / Double(volume.sizeBytes), blocks: 20, color: p.color(for: sev == .ok ? .info : sev))
                    .frame(maxWidth: 220, maxHeight: 8)
                if !shared, let free = volume.freeBytes {
                    Text(L.s("storage.vol.free", "{0} free", Format.bytes(free))).font(.caption).foregroundStyle(sev == .ok ? .secondary : p.color(for: sev))
                } else if shared, let used = volume.usedBytes {
                    Text(L.s("storage.vol.used", "{0} used", Format.bytes(used))).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if sev >= .warning, volume.writable, !volume.isSealedSystem, volume.mountPoint != nil {
                Button(L.s("storage.vol.cleanup", "Clean up")) {
                    StorageStore.shared.tab = .space
                    if let mp = volume.mountPoint { SpaceScanner.shared.scan(root: URL(fileURLWithPath: mp == "/" ? "/System/Volumes/Data" : mp)) }
                }
                .controlSize(.small)
            }
            if let mp = volume.mountPoint {
                Button { StorageUI.reveal(mp) } label: { Image(systemName: "magnifyingglass") }
                    .buttonStyle(.borderless).help(L.s("storage.vol.reveal", "Show in Finder"))
            }
        }
    }

    var detail: String {
        var parts: [String] = [volume.fileSystem, volume.mountPoint].compactMap { $0 }
        if volume.isSealedSystem { parts.append(L.s("storage.vol.sealed", "read-only system (sealed)")) }
        if volume.fileVault { parts.append("FileVault") }
        if !shared { parts.append(Format.bytes(volume.sizeBytes)) }
        return parts.joined(separator: " · ")
    }
}

/// Estimate of safely reclaimable space with a button to the shared clean-up preview.
struct FreeSpaceCard: View {
    @ObservedObject private var cleanup = CleanupStore.shared

    var body: some View {
        SectionCard(L.s("storage.free.title", "Free up space"),
                    subtitle: L.s("storage.free.subtitle", "Caches, logs, the Trash, build data and old downloads")) {
            HStack {
                switch cleanup.items {
                case .loaded(let items):
                    let t = Recommendations.totals(items)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L.s("storage.free.safe", "About {0} safe to remove", Format.bytes(t.safe))).font(.title3.weight(.semibold))
                        if t.checkFirst > 0 {
                            Text(L.s("storage.free.check", "{0} more to check first", Format.bytes(t.checkFirst))).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                case .loading:
                    ProgressView().controlSize(.small)
                    Text(L.s("storage.free.measuring", "Measuring…")).foregroundStyle(.secondary)
                default:
                    Text(L.s("storage.free.not-measured", "Not measured yet.")).foregroundStyle(.secondary)
                }
                Spacer()
                if cleanup.items.value == nil {
                    Button(L.s("storage.free.measure", "Measure")) { Task { await cleanup.load() } }
                }
                Button(L.s("storage.free.review", "Review and clean up…")) {
                    if cleanup.items.value == nil { Task { await cleanup.load() } }
                    cleanup.showSheet = true
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }
}

/// TRIM, First Aid, disk sleep / APM, local snapshots, system log.
struct MaintenanceSection: View {
    @ObservedObject private var store = StorageStore.shared
    @ObservedObject private var aid = FirstAid.shared
    @State private var volumeID: String?
    @State private var diskSleep: Int?
    @State private var snapResult: String?

    var body: some View {
        let disk = store.selectedDisk
        SectionCard(L.s("storage.maint.title", "Maintenance"), subtitle: disk?.title) {
            VStack(alignment: .leading, spacing: 14) {
                if let d = disk, let t = Maintenance.trim(d) {
                    HStack(alignment: .top) { StatusDot(t.severity); VStack(alignment: .leading) {
                        Text("TRIM").font(.callout.weight(.medium)); Text(t.text).font(.caption).foregroundStyle(.secondary)
                    } }
                }
                Divider()
                firstAid(disk)
                Divider()
                if let d = disk, d.isRotational {
                    HStack(alignment: .top) { StatusDot(.info); VStack(alignment: .leading) {
                        Text(L.s("storage.maint.sleep", "Hard disk sleep")).font(.callout.weight(.medium))
                        Text(diskSleep.map { $0 == 0 ? L.s("storage.maint.sleep-never", "Hard disks never sleep (pmset disksleep 0).")
                                                     : L.s("storage.maint.sleep-min", "Hard disks sleep after {0} minutes without activity (pmset disksleep). Change it in System Settings > Energy.", $0) }
                             ?? L.s("storage.maint.sleep-unknown", "The disk sleep setting could not be read."))
                            .font(.caption).foregroundStyle(.secondary)
                        Text(L.s("storage.maint.apm", "APM levels are a Windows/ATA setting; macOS manages hard-disk power itself, so there is nothing to change here."))
                            .font(.caption).foregroundStyle(.secondary)
                    } }
                    .task { diskSleep = await Maintenance.readDiskSleep() }
                    Divider()
                }
                snapshots(disk)
                Divider()
                logRow
            }
        }
    }

    @ViewBuilder func firstAid(_ disk: PhysicalDisk?) -> some View {
        let vols = (disk?.volumes ?? []).filter { $0.mountPoint != nil && $0.isUserFacing && !$0.isLocked }
        VStack(alignment: .leading, spacing: 6) {
            Text(L.s("storage.firstaid.title", "File system check (First Aid)")).font(.callout.weight(.medium))
            Text(L.s("storage.firstaid.x", "Checks the volume's file system without changing anything (diskutil verifyVolume)."))
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Picker("", selection: Binding(get: { volumeID ?? vols.first?.id ?? "" }, set: { volumeID = $0 })) {
                    ForEach(vols) { Text($0.name).tag($0.id) }
                }
                .labelsHidden().frame(maxWidth: 220)
                if aid.isRunning {
                    Button(L.s("storage.stop", "Stop")) { aid.stop() }
                    ProgressView().controlSize(.small)
                } else {
                    Button(L.s("storage.firstaid.verify", "Verify")) { verify(vols) }.disabled(vols.isEmpty)
                    if let v = selected(vols), !isBoot(v), let d = disk, !d.isInternal {
                        Button(L.s("storage.firstaid.repair", "Repair…")) { repair(v) }
                    }
                    Button(L.s("storage.firstaid.open-du", "Open Disk Utility")) { Maintenance.openDiskUtility() }
                }
            }
            if case .finished(let name, let ok, let summary) = aid.state {
                HStack(alignment: .top) {
                    StatusDot(ok == true ? .ok : ok == false ? .critical : .info)
                    Text("\(name): \(summary)").font(.caption)
                }
                if ok == false, let v = selected(vols), isBoot(v) {
                    Text(L.s("storage.firstaid.recovery", "The startup volume can only be repaired from macOS Recovery: shut down, hold the power button until the startup options appear, choose Options, then Disk Utility > First Aid."))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if !aid.lines.isEmpty {
                DisclosureGroup(L.s("storage.details", "Details")) {
                    ScrollView { Text(aid.lines.joined(separator: "\n")).font(.caption.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                        .frame(maxHeight: 160)
                }
            }
        }
    }

    func selected(_ vols: [VolumeInfo]) -> VolumeInfo? { vols.first { $0.id == (volumeID ?? vols.first?.id) } }
    func isBoot(_ v: VolumeInfo) -> Bool { v.mountPoint == "/" || v.mountPoint == "/System/Volumes/Data" }

    func verify(_ vols: [VolumeInfo]) {
        guard let v = selected(vols) else { return }
        if isBoot(v) {
            guard Confirm.ask(title: L.s("storage.firstaid.boot.title", "Check the startup volume?"),
                              message: L.s("storage.firstaid.boot.msg", "While the startup volume is checked, the Mac may stop responding for a few seconds to a few minutes. Nothing is changed."),
                              details: ["diskutil verifyVolume \(v.id)"], confirmTitle: L.s("storage.firstaid.verify", "Verify")) else { return }
        }
        aid.verify(v)
    }

    func repair(_ v: VolumeInfo) {
        guard Confirm.ask(title: L.s("storage.firstaid.repair.title", "Repair {0}?", v.name),
                          message: L.s("storage.firstaid.repair.msg", "Repair changes the file system and cannot be undone. Back up the drive first if you can. The volume is unmounted during the repair."),
                          details: ["diskutil repairVolume \(v.id)"], confirmTitle: L.s("storage.firstaid.repair", "Repair…"), destructive: true) else { return }
        aid.repair(v)
    }

    @ViewBuilder func snapshots(_ disk: PhysicalDisk?) -> some View {
        if disk?.isBootDisk == true {
            HStack(alignment: .top) {
                StatusDot(store.localSnapshots > 0 ? .info : .ok)
                VStack(alignment: .leading, spacing: 4) {
                    Text(L.s("storage.snap.title", "Local Time Machine snapshots: {0}", store.localSnapshots)).font(.callout.weight(.medium))
                    Text(L.s("storage.snap.x", "Snapshots keep recently deleted data on the disk for a while. macOS removes them on its own when space runs low."))
                        .font(.caption).foregroundStyle(.secondary)
                    if let snapResult { Text(snapResult).font(.caption) }
                }
                Spacer()
                if store.localSnapshots > 0 {
                    Button(L.s("storage.snap.delete", "Delete snapshots…")) { deleteSnapshots() }
                }
            }
        }
    }

    func deleteSnapshots() {
        guard Confirm.ask(title: L.s("storage.snap.confirm.title", "Delete local snapshots?"),
                          message: L.s("storage.snap.confirm.msg", "Local Time Machine snapshots on the startup disk are deleted. This cannot be undone; your Time Machine backups on the backup disk are not touched. Your password is needed."),
                          details: ["tmutil thinlocalsnapshots / 999999999999 4"], confirmTitle: L.s("storage.snap.delete", "Delete snapshots…"), destructive: true) else { return }
        Task {
            let r = await Maintenance.thinSnapshots()
            if r.cancelledByUser { return }
            ActivityLog.shared.add(tool: "Delete local snapshots", note: r.ok ? "done" : r.stderr, kind: r.ok ? .ok : .warn)
            snapResult = r.ok ? L.s("storage.snap.done", "Snapshots deleted.") : L.s("storage.snap.failed", "Could not delete snapshots: {0}", r.stderr)
            await store.reload()
        }
    }

    @ViewBuilder var logRow: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                Text(L.s("storage.log.title", "Disk errors in the system log")).font(.callout.weight(.medium))
                switch store.logState {
                case .none: Text(L.s("storage.log.x", "Looks for read and write errors macOS logged in the last 7 days. Takes up to a few minutes.")).font(.caption).foregroundStyle(.secondary)
                case .some(.loading): ProgressView().controlSize(.small)
                case .some(.loaded(let m)):
                    let n = m.values.reduce(0, +)
                    Text(n == 0 ? L.s("storage.log.none", "No disk errors in the last 7 days.") : L.s("storage.log.some", "{0} disk error lines found; see each disk card.", n)).font(.caption)
                case .some(.failed(let t)): Text(t).font(.caption)
                case .some(.noPermission(let hint, _)): Text(hint).font(.caption)
                case .some(.empty(let t)): Text(t).font(.caption)
                }
            }
            Spacer()
            Button(L.s("storage.log.read", "Check the log")) { Task { await store.readLog() } }
        }
    }
}
