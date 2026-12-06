import SwiftUI
import AppKit
import CheckupCore

/// Data-folder figures loaded off the main thread.
final class DataFolderModel: ObservableObject {
    static let shared = DataFolderModel()
    @Published var sizes: LoadState<[DataFolder.Entry]> = .loading
    @Published var oldFiles: [DataFolder.OldFile] = []
    @Published var legacy: URL?

    func load() {
        sizes = .loading
        Task.detached(priority: .utility) {
            let root = AppPaths.dataRoot
            let entries = DataFolder.sizeSummary(root: root)
            let old = DataFolder.oldFiles(root: root)
            let legacy = DataFolder.legacyFolder
            await MainActor.run {
                self.sizes = entries.isEmpty ? .empty(L.s("shell.data.empty", "The data folder is still empty.")) : .loaded(entries)
                self.oldFiles = old
                self.legacy = legacy
            }
        }
    }
}

struct DataReportsSection: View {
    @ObservedObject private var store = SettingsStore.shared
    @ObservedObject private var data = DataFolderModel.shared
    @State private var folderState: ReportFolderState?
    @State private var folderIsNetwork = false
    @State private var testing = false
    @State private var showSizes = false

    var body: some View {
        let s = store.settings
        SettingsSectionCard(.data) {
            reportFolderRow(s)
            workshopRow(s)

            SettingRow("backup", symbol: "externaldrive.badge.timemachine",
                       subtitle: L.s("shell.backup.hint", "Save all settings to a file, load them on another Mac, or go back to the defaults.")) {
                HStack(spacing: 6) {
                    Button(L.s("shell.backup.export", "Export…")) { SettingsBackup.runExport() }
                    Button(L.s("shell.backup.import", "Import…")) { SettingsBackup.runImport() }
                    Button(L.s("shell.backup.reset", "Reset"), role: .destructive) { SettingsBackup.runReset() }
                }
            }

            SettingRow("log", symbol: "doc.plaintext",
                       subtitle: L.s("shell.log.appHint", "Daily log of what Mac Checkup did (7 days kept). Attach it to a bug report.")) {
                HStack(spacing: 6) {
                    Button(L.s("shell.log.open", "Open log")) { NSWorkspace.shared.open(AppLog.currentLogURL) }
                    Button(L.s("shell.common.openFolder", "Open folder")) { NSWorkspace.shared.open(AppPaths.logs) }
                }
            }

            dataFolderRow

            SettingRow("appInfo", symbol: "info.circle",
                       subtitle: L.s("shell.app.versionLine", "Version {0} · Build {1}", AppVersion.version, AppVersion.build)
                       + (AppPaths.isPortable ? " · " + L.s("shell.data.portableTag", "Portable") : "")) {
                HStack(spacing: 6) {
                    Button(L.s("shell.app.about", "About")) { AppRouter.shared.openWindow(id: "about") }
                    Button(L.s("shell.app.features", "Features")) { AppRouter.shared.openWindow(id: "features") }
                    Button(L.s("shell.app.licenses", "Licenses")) { AppRouter.shared.openWindow(id: "licenses") }
                }
            }
        }
        .onAppear {
            if let p = s.reportFolder { validate(p) }
            data.load()
        }
    }

    // MARK: Reports folder

    private func reportFolderRow(_ s: AppSettings) -> some View {
        let custom = s.reportFolder
        let subtitle: String = custom == nil
            ? L.s("shell.reports.default", "Default: the Reports folder inside the Mac Checkup data folder.")
            : (folderState?.text ?? "")
        return SettingRow("reportFolder", symbol: "folder.badge.gearshape", subtitle: subtitle,
                          changed: custom != nil, onReset: { store.update { $0.reportFolder = nil }; folderState = nil; folderIsNetwork = false }) {
            HStack(spacing: 6) {
                Button(L.s("shell.reports.choose", "Choose…")) {
                    if let path = ReportFolder.choose() {
                        store.update { $0.reportFolder = path }
                        validate(path)
                    }
                }
                if let custom {
                    Button(L.s("shell.reports.test", "Test")) { validate(custom) }
                    .disabled(testing)
                    .help(L.s("shell.reports.testHelp", "Writes and deletes a small test file"))
                }
                Button(L.s("shell.common.openFolder", "Open folder")) { NSWorkspace.shared.open(AppPaths.reportsEffective) }
            }
        } below: {
            HStack(spacing: 6) {
                if testing { ProgressView().controlSize(.mini) } else if let st = folderState { StatusDot(st.severity) }
                Text(AppPaths.reportsEffective.path).font(.caption.monospaced()).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                if custom != nil, folderIsNetwork {
                    Text(L.s("shell.reports.network", "network drive")).font(.caption2).foregroundStyle(.secondary)
                }
            }
            .padding(.leading, 38)
        }
    }

    /// Probing a folder on a network share can take seconds when the server is slow: never on the main thread.
    private func validate(_ path: String) {
        testing = true
        Task.detached(priority: .userInitiated) {
            let state = ReportFolder.validate(path)
            let network = state == .ok && ReportFolder.isNetworkPath(path)
            await MainActor.run { folderState = state; folderIsNetwork = network; testing = false }
        }
    }

    // MARK: Workshop branding

    private func workshopRow(_ s: AppSettings) -> some View {
        SettingRow("workshop", symbol: "building.2",
                   subtitle: s.workshopMode
                   ? (s.workshopName.trimmingCharacters(in: .whitespaces).isEmpty
                      ? L.s("shell.workshop.needsName", "Add a name to show these details on reports.")
                      : L.s("shell.workshop.named", "Reports show \"{0}\".", s.workshopName))
                   : L.s("shell.workshop.hint", "For repair shops: your name, phone and address at the top of every report."),
                   changed: s.workshopMode, onReset: { store.update { $0.workshopMode = false } }) {
            Toggle("", isOn: store.binding(\.workshopMode)).toggleStyle(.switch).labelsHidden()
        } below: {
            if s.workshopMode {
                VStack(alignment: .leading, spacing: 6) {
                    TextField(L.s("shell.workshop.name", "Name"), text: store.binding(\.workshopName))
                    TextField(L.s("shell.workshop.phone", "Phone"), text: store.binding(\.workshopPhone))
                    TextField(L.s("shell.workshop.address", "Address"), text: store.binding(\.workshopAddress))
                }
                .textFieldStyle(.roundedBorder).frame(maxWidth: 360).padding(.leading, 38)
            }
        }
    }

    // MARK: Data folder

    private var dataFolderRow: some View {
        SettingRow("dataFolder", symbol: "internaldrive",
                   subtitle: AppPaths.isPortable
                   ? L.s("shell.data.portable", "Portable mode: everything is kept in the \"Mac Checkup Data\" folder next to the app, so it travels with it (for example on an external drive).")
                   : L.s("shell.data.normal", "Everything Mac Checkup saves is in one folder. To use it portably, create a folder named \"Mac Checkup Data\" next to the app.")) {
            Button(L.s("shell.common.showInFinder", "Show in Finder")) { DataFolder.open(AppPaths.dataRoot) }
        } below: {
            VStack(alignment: .leading, spacing: 6) {
                Text(AppPaths.dataRoot.path).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                DisclosureGroup(isExpanded: $showSizes) {
                    LoadStateBody(state: data.sizes) { entries in
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(entries) { e in
                                HStack {
                                    Text(e.name).font(.caption)
                                    Spacer()
                                    Text(Format.bytes(e.bytes)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                } label: {
                    Text(sizeLabel).font(.caption)
                }
                if !data.oldFiles.isEmpty {
                    HStack {
                        Text(L.s("shell.data.oldFiles", "{0} old logs, reports and screenshots ({1})", data.oldFiles.count, Format.bytes(data.oldFiles.reduce(UInt64(0)) { $0 + $1.bytes })))
                            .font(.caption)
                        Spacer()
                        Button(L.s("shell.data.clean", "Move to Trash…")) { cleanOld() }.controlSize(.small)
                    }
                }
                if let legacy = data.legacy {
                    HStack {
                        Text(L.s("shell.data.legacy", "Data from an older version was found in {0}.", legacy.path)).font(.caption)
                        Spacer()
                        Button(L.s("shell.data.migrate", "Move it here…")) { migrate(legacy) }.controlSize(.small)
                    }
                }
            }
            .padding(.leading, 38)
        }
    }

    private var sizeLabel: String {
        if case .loaded(let e) = data.sizes {
            return L.s("shell.data.total", "Uses {0}", Format.bytes(e.reduce(UInt64(0)) { $0 + $1.bytes }))
        }
        return L.s("shell.data.sizes", "Size per folder")
    }

    private func cleanOld() {
        let files = data.oldFiles
        let details = files.prefix(12).map { "\($0.url.lastPathComponent) (\(Format.bytes($0.bytes)))" }
            + (files.count > 12 ? [L.s("shell.data.andMore", "and {0} more", files.count - 12)] : [])
        guard Confirm.ask(title: L.s("shell.data.cleanTitle", "Move old files to the Trash?"),
                          message: L.s("shell.data.cleanMessage", "App logs older than 7 days and reports or screenshots older than 90 days. You can put them back from the Trash."),
                          details: details, confirmTitle: L.s("shell.data.clean", "Move to Trash…").replacingOccurrences(of: "…", with: "")) else { return }
        let n = DataFolder.trash(files)
        ActivityLog.shared.add(tool: L.s("shell.data.cleanTool", "Clean data folder"), note: L.s("shell.data.cleaned", "{0} files moved to the Trash", n))
        data.load()
    }

    private func migrate(_ legacy: URL) {
        guard Confirm.ask(title: L.s("shell.data.migrateTitle", "Move older data into the current folder?"),
                          message: L.s("shell.data.migrateMessage", "Files from {0} are moved to {1}. Nothing that already exists is overwritten.", legacy.path, AppPaths.dataRoot.path),
                          confirmTitle: L.s("shell.data.migrateConfirm", "Move")) else { return }
        let r = DataFolder.migrate(from: legacy, to: AppPaths.dataRoot)
        ActivityLog.shared.add(tool: L.s("shell.data.migrateTool", "Data folder migration"), note: L.s("shell.data.migrated", "{0} moved, {1} kept in place", r.moved, r.skipped))
        data.load()
    }
}

/// Renders a LoadState with the shared StateView for non-loaded states.
struct LoadStateBody<Value, Content: View>: View {
    let state: LoadState<Value>
    @ViewBuilder let content: (Value) -> Content
    var body: some View {
        switch state {
        case .loaded(let v): content(v)
        case .loading: StateView(.loading(nil))
        case .empty(let t): StateView(.empty(t))
        case .failed(let t): StateView(.failed(t))
        case .noPermission(let h, let a): StateView(.noPermission(hint: h, action: a))
        }
    }
}
