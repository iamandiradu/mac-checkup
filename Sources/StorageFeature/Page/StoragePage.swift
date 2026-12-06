import SwiftUI
import AppKit
import CheckupCore

/// Entry view of the "storage" page: five tabs and a shared drive picker.
public struct StoragePage: View {
    public init() {}
    @ObservedObject private var store = StorageStore.shared
    @ObservedObject private var router = AppRouter.shared

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            PageHeader(L.s("core.page.storage", "Storage"), subtitle: subtitle) {
                Button {
                    Task { await store.reload() }
                } label: { Label(L.s("storage.refresh", "Refresh"), systemImage: "arrow.clockwise") }
                .disabled(store.isLoading || store.isFrozen)
                .help(L.s("storage.refresh.help", "Read the disk list again (after plugging in or removing a drive)."))
            }
            Picker("", selection: $store.tab) {
                ForEach(StorageTab.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            if store.tab != .space {
                DrivePicker()
            }
            content
        }
        .padding(20)
        .onAppear {
            ActivityMonitor.shared.retain()
            if store.disks.value == nil { Task { await store.reload() } }
            applyTarget(router.consumeTarget(for: .storage))
        }
        .onDisappear { ActivityMonitor.shared.release() }
        .onChange(of: router.targetToken) { _, _ in applyTarget(router.consumeTarget(for: .storage)) }
        .onChange(of: router.refreshToken) { _, _ in Task { await store.reload() } }
        .onChange(of: router.cancelToken) { _, _ in
            SurfaceScan.shared.stop(); DiskBenchmark.shared.stop(); MoreTests.shared.stop(); SpaceScanner.shared.cancel(); FirstAid.shared.stop()
        }
    }

    private var subtitle: String? {
        guard let disks = store.disks.value else { return nil }
        return L.s("storage.subtitle", "{0} drives", disks.count)
    }

    private func applyTarget(_ t: String?) {
        guard let t else { return }
        switch t {
        case "overview": store.tab = .overview
        case "smart": store.tab = .smart
        case "tests", "surface": store.tab = .tests
        case "benchmark": store.tab = .benchmark
        case "space", "clean": store.tab = .space
        default:
            if DiskutilParser.isWholeDiskName(t) { store.selectedDiskID = t }
        }
    }

    @ViewBuilder private var content: some View {
        switch store.tab {
        case .space:
            SpaceTab()
        default:
            store.disks.view(loadingText: L.s("storage.loading", "Reading drives…")) { _ in
                switch store.tab {
                case .overview: OverviewTab()
                case .smart: SmartTab()
                case .tests: TestsTab()
                case .benchmark: BenchmarkTab()
                case .space: EmptyView()
                }
            }
        }
    }
}

/// Row of drive buttons shared by the tabs (choosing a drive on one tab selects it on the others).
struct DrivePicker: View {
    @ObservedObject private var store = StorageStore.shared

    var body: some View {
        let disks = store.loadedDisks
        if disks.count > 1 {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(disks) { d in
                        let v = store.verdict(for: d)
                        Button { store.selectedDiskID = d.id } label: {
                            HStack(spacing: 6) {
                                Image(systemName: d.kind.symbol)
                                if disks.count <= 4 {
                                    VStack(alignment: .leading, spacing: 0) {
                                        Text(d.model).lineLimit(1).font(.callout.weight(.medium))
                                        Text(volumeLine(d)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                }
                                StatusDot(v.severity)
                            }
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .background(RoundedRectangle(cornerRadius: 8).fill(store.selectedDisk?.id == d.id ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.08)))
                        }
                        .buttonStyle(.plain)
                        .disabled(store.isFrozen && store.selectedDisk?.id != d.id)
                        .help("\(d.title)\n\(v.headline)")
                    }
                }
            }
        }
    }

    func volumeLine(_ d: PhysicalDisk) -> String {
        let names = d.userVolumes.filter { $0.mountPoint != nil }.map(\.name)
        return ([Format.bytes(d.sizeBytes)] + names.prefix(2)).joined(separator: " · ")
    }
}

/// Small helpers shared by the storage views.
enum StorageUI {
    static func reveal(_ path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    static func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }

    static func color(_ s: BlockSpeed, _ p: Palette) -> Color {
        switch s {
        case .fast: return p.ok
        case .ok: return p.ok.opacity(0.6)
        case .moderate: return p.info
        case .slow: return p.warning
        case .verySlow: return p.critical.opacity(0.75)
        case .failed: return p.critical
        }
    }

    static func color(_ c: SpaceCategory, dark: Bool) -> Color {
        let hex: String
        switch c {
        case .documents: hex = dark ? "#5B9CFF" : "#2F7BF6"
        case .downloads: hex = dark ? "#7CC0FF" : "#5AA9F8"
        case .apps: hex = dark ? "#B48CFF" : "#8B5CF6"
        case .games: hex = dark ? "#FF7AB6" : "#E0457B"
        case .macOS: hex = dark ? "#9AA1AC" : "#8A8F98"
        case .developer: hex = dark ? "#4FD1C5" : "#14B8A6"
        case .safeToRemove: hex = dark ? "#34C76F" : "#1E9E52"
        case .archives: hex = dark ? "#F5A524" : "#D98200"
        case .diskImages: hex = dark ? "#FF8A65" : "#E0603A"
        case .other: hex = dark ? "#6B7280" : "#A3A8B0"
        case .smaller: hex = dark ? "#4B5563" : "#C7CBD1"
        }
        return Color(hex: hex)
    }
}

/// Two series sharing one Y range (read / write).
struct DualSparkline: View {
    var a: [Double?]
    var b: [Double?]
    var colorA: Color
    var colorB: Color
    var format: (Double) -> String

    var body: some View {
        let hi = ChartScale.niceMax(max(a.compactMap { $0 }.max() ?? 0, b.compactMap { $0 }.max() ?? 0), floor: 1)
        ZStack {
            Sparkline(values: a, range: 0...hi, color: colorA, fill: true, hoverFormat: format)
            Sparkline(values: b, range: 0...hi, color: colorB, fill: false)
        }
    }
}

struct Legend: View {
    var items: [(String, Color)]
    var body: some View {
        HStack(spacing: 12) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, it in
                HStack(spacing: 4) { Circle().fill(it.1).frame(width: 8, height: 8); Text(it.0).font(.caption).foregroundStyle(.secondary) }
            }
        }
    }
}
