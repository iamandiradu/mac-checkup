import SwiftUI
import AppKit
import CheckupCore

/// Entry view of the "extensions" page: third-party system/kernel extensions and device problems, problems first.
public struct ExtensionsPage: View {
    @ObservedObject private var store = ExtensionStore.shared
    @ObservedObject private var router = AppRouter.shared
    @State private var filter: ExtFilter = .all
    @State private var selected: String?
    @State private var showAllProblems = false
    @State private var saving = false
    public init() {}

    enum ExtFilter: String, CaseIterable, Identifiable {
        case all, problems, notLoaded, unsigned
        var id: String { rawValue }
        var label: String {
            switch self {
            case .all: return L.s("diag.ext.filter.all", "All")
            case .problems: return L.s("diag.ext.filter.problems", "Problems")
            case .notLoaded: return L.s("diag.ext.filter.notLoaded", "Not loaded")
            case .unsigned: return L.s("diag.ext.filter.unsigned", "Unsigned")
            }
        }
        func keep(_ e: ExtensionItem) -> Bool {
            switch self {
            case .all: return true
            case .problems: return e.isProblem
            case .notLoaded: return e.status == .notLoaded || e.status == .intelOnly
            case .unsigned: return e.status == .unsigned
            }
        }
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                PageHeader(L.s("core.page.extensions", "Extensions & Devices"), subtitle: L.s("diag.ext.subtitle", "Third-party extensions and connected devices. On Apple silicon all hardware drivers are part of macOS.")) {
                    Button(L.s("diag.ext.scan", "Scan")) { store.reload() }
                    Button(L.s("diag.ext.sysinfo", "System Information")) {
                        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/System Information.app"))
                    }
                    Button(L.s("diag.ext.loginItems", "Login Items & Extensions")) { SettingsPane.open(SettingsPane.loginItems) }
                }
                store.state.view(loadingText: L.s("diag.ext.loading", "Reading extensions and devices…")) { inv in
                    content(inv)
                }
            }
            .padding(20)
        }
        .onAppear {
            store.loadIfNeeded()
            if let t = router.consumeTarget(for: .extensions) { selected = t; if t == "problems" { filter = .problems } }
        }
        .onChange(of: router.targetToken) { _, _ in if let t = router.consumeTarget(for: .extensions) { selected = t } }
        .onChange(of: router.refreshToken) { _, _ in store.reload() }
    }

    @ViewBuilder
    private func content(_ inv: ExtensionInventory) -> some View {
        let problems = problemList(inv)
        SectionCard(L.s("diag.ext.attention", "Needs attention"), alert: problems.isEmpty ? nil : Severity.worst(problems.map(\.severity))) {
            if !problems.isEmpty {
                Button(L.s("diag.ext.searchAll", "Search all online")) {
                    for p in problems.prefix(5) { AppRouter.shared.searchOnline(p.query) }
                }.controlSize(.small)
            }
        } content: {
            VStack(alignment: .leading, spacing: 6) {
                ProblemList(problems.map { Problem(id: $0.id, severity: $0.severity, title: $0.title, explanation: $0.detail) },
                            allGoodText: L.s("diag.ext.allGood", "No problems with extensions or devices."), limit: showAllProblems ? nil : 6)
                if problems.count > 6 {
                    Button(showAllProblems ? L.s("diag.showLess", "Show less") : L.s("diag.showAll", "Show all")) { showAllProblems.toggle() }.controlSize(.small)
                }
            }
        }
        if inv.sipEnabled == false {
            Label(L.s("diag.ext.sipOff", "System Integrity Protection is turned off. Turn it back on unless a tool you trust needs it off."), systemImage: "exclamationmark.shield")
                .font(.callout)
        }
        HStack(alignment: .top, spacing: 14) {
            VStack(alignment: .leading, spacing: 14) {
                extensionsCard(inv)
                devicesCard(inv)
                driverUpdatesCard
                inventoryCard(inv)
            }
            .frame(maxWidth: .infinity)
            if let id = selected {
                if let e = inv.extensions.first(where: { $0.id == id }) {
                    ExtensionCard(item: e).frame(width: 340)
                } else if let d = inv.devices.first(where: { $0.id == id }) {
                    DeviceCard(device: d).frame(width: 340)
                }
            }
        }
    }

    struct PageProblem: Identifiable { var id: String; var severity: Severity; var title: String; var detail: String; var query: String }

    private func problemList(_ inv: ExtensionInventory) -> [PageProblem] {
        inv.problems.map { PageProblem(id: $0.id, severity: $0.severity, title: $0.name, detail: $0.statusText, query: "macOS \($0.bundleID) \($0.name)") }
        + inv.deviceProblems.map { d in
            PageProblem(id: d.id, severity: .warning, title: d.name, detail: DeviceCard.problemText(d), query: "macOS USB \(d.vendorID ?? ""):\(d.productID ?? "") \(d.name)")
        }
    }

    private func extensionsCard(_ inv: ExtensionInventory) -> some View {
        let shown = inv.extensions.filter(filter.keep).sorted { $0.severity != $1.severity ? $0.severity > $1.severity : $0.name < $1.name }
        return SectionCard(L.s("diag.ext.title", "Third-party extensions"), subtitle: L.s("diag.ext.count", "{0} installed", inv.extensions.count)) {
            Picker("", selection: $filter) { ForEach(ExtFilter.allCases) { Text($0.label).tag($0) } }.labelsHidden().fixedSize()
        } content: {
            if inv.extensions.isEmpty {
                Text(L.s("diag.ext.none", "No third-party system or kernel extensions are installed. This is normal on Apple silicon.")).foregroundStyle(.secondary)
            } else if shown.isEmpty {
                Text(L.s("diag.ext.noneFilter", "Nothing matches this filter.")).foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(shown) { e in
                        Button { selected = e.id } label: {
                            HStack {
                                StatusDot(e.severity)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(e.name).fontWeight(.medium).lineLimit(1)
                                    Text("\(e.kindLabel) · \(e.bundleID)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer()
                                Text(e.version).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            }
                            .padding(4)
                            .background(RoundedRectangle(cornerRadius: 5).fill(selected == e.id ? Color.accentColor.opacity(0.12) : .clear))
                            .contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func devicesCard(_ inv: ExtensionInventory) -> some View {
        let groups: [(DeviceInfo.Bus, String)] = [(.usb, L.s("diag.dev.usb", "USB")), (.thunderbolt, L.s("diag.dev.tb", "Thunderbolt / USB4")), (.bluetooth, L.s("diag.dev.bt", "Bluetooth"))]
        return SectionCard(L.s("diag.dev.title", "Connected devices"), subtitle: L.s("diag.dev.subtitle", "Devices macOS sees, with the driver that serves them")) {
            VStack(alignment: .leading, spacing: 8) {
                if inv.devices.isEmpty { Text(L.s("diag.dev.none", "No external devices found.")).foregroundStyle(.secondary) }
                ForEach(groups, id: \.0) { bus, title in
                    let list = inv.devices.filter { $0.bus == bus }
                    if !list.isEmpty {
                        Text(title).font(.subheadline.weight(.semibold))
                        ForEach(list) { d in
                            Button { selected = d.id } label: {
                                HStack {
                                    StatusDot(d.problem == nil ? .ok : .warning)
                                    Text(d.name).lineLimit(1)
                                    if let v = d.vendor { Text(v).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                                    Spacer()
                                    Text(d.driver ?? (d.builtIn ? L.s("diag.dev.builtIn", "Built in") : "")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                                .padding(.vertical, 2)
                                .background(RoundedRectangle(cornerRadius: 5).fill(selected == d.id ? Color.accentColor.opacity(0.12) : .clear))
                                .contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }

    /// SYS-14: driver update blocking has no macOS equivalent.
    private var driverUpdatesCard: some View {
        SectionCard(L.s("diag.ext.updates", "Driver updates")) {
            HStack(alignment: .top) {
                StatusPill(L.s("diag.na", "Not applicable"), severity: .notTested)
                Text(L.s("diag.ext.updatesX", "macOS delivers its drivers only with system updates, so single drivers cannot be held back. To delay a macOS update, turn off automatic updates in Software Update settings."))
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Button(L.s("diag.ext.openSU", "Open Software Update")) { SettingsPane.open(SettingsPane.softwareUpdate) }.controlSize(.small)
        }
    }

    /// SYS-15: save the extension & device inventory.
    private func inventoryCard(_ inv: ExtensionInventory) -> some View {
        SectionCard(L.s("diag.ext.save", "Save extension & app inventory")) {
            Text(L.s("diag.ext.saveX", "macOS reinstalls its own drivers. Third-party extensions live inside their apps and must be approved again after an erase, so the saved list tells you which apps to reinstall. Legacy kernel extensions from /Library/Extensions are copied into the folder as well."))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Button(L.s("diag.re.inventory.go", "Save…")) {
                guard let folder = Inventory.pickFolder() else { return }
                saving = true
                Task { @MainActor in
                    let (url, _) = await Inventory.export(to: folder, extensions: inv.extensions, macOS: inv.macOSVersion, includeWiFi: false)
                    saving = false
                    ActivityLog.shared.add(tool: L.s("diag.ext.save", "Save extension & app inventory"), note: url.lastPathComponent, kind: .ok)
                    ReportExporter.reveal(url)
                }
            }
            .disabled(saving)
        }
    }
}
