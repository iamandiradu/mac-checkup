import SwiftUI
import AppKit
import CheckupCore

/// State of the package window; kept outside the view so a running build survives the window being recreated.
final class PackageModel: ObservableObject, @unchecked Sendable {
    static let shared = PackageModel()

    enum ItemState: Equatable { case idle, running, done }
    enum Phase: Equatable { case choosing, building, finished(URL), failed(String) }

    @Published var selected: Set<String> = []
    @Published var redact = true
    @Published var destination: URL = AppPaths.reportsEffective
    @Published var itemStates: [String: ItemState] = [:]
    @Published var phase: Phase = .choosing
    @Published var fraction: Double = 0
    private var initialised = false
    private var task: Task<Void, Never>?

    var contributions: [DiagnosticContribution] {
        let list = ModuleRegistry.shared.diagnostics
        return list.isEmpty ? SystemInfoDiagnostics.all : list
    }

    /// Contributions marked needsAdmin start unticked; everything else is selected.
    func prepare(preselect: String?) {
        if let preselect, !preselect.isEmpty {
            selected = Set(preselect.split(separator: ",").map(String.init))
            initialised = true
            return
        }
        guard !initialised else { return }
        selected = Set(contributions.filter { !$0.needsAdmin }.map(\.id))
        destination = AppPaths.reportsEffective
        initialised = true
    }

    var isBuilding: Bool { phase == .building }

    func start() {
        guard !isBuilding else { return }
        let options = PackageBuilder.Options(selected: selected, redact: redact, destination: destination)
        let list = contributions
        itemStates = [:]
        phase = .building
        fraction = 0
        task = Task {
            do {
                let url = try await PackageBuilder.build(options, contributions: list) { f, id in
                    DispatchQueue.main.async {
                        self.fraction = f
                        for (key, state) in self.itemStates where state == .running { self.itemStates[key] = .done }
                        if !id.isEmpty { self.itemStates[id] = .running }
                    }
                }
                await MainActor.run {
                    for key in self.itemStates.keys { self.itemStates[key] = .done }
                    self.phase = .finished(url)
                }
            } catch is CancellationError {
                await MainActor.run { self.reset() }
            } catch {
                await MainActor.run { self.phase = .failed(error.localizedDescription) }
            }
        }
    }

    /// Stops after the item that is running now; the temporary folder is removed and nothing is saved.
    func cancel() { task?.cancel() }

    var adminContributions: [DiagnosticContribution] { contributions.filter(\.needsAdmin) }
    var adminSelected: Bool { adminContributions.contains { selected.contains($0.id) } }

    /// "Include protected data": ticks every item that needs an administrator password.
    func includeProtected() { for c in adminContributions { selected.insert(c.id) } }

    func reset() { phase = .choosing; itemStates = [:]; fraction = 0 }
}

/// Auxiliary window "diagnostic-package" (OV-12).
public struct DiagnosticPackageWindow: View {
    let value: String?
    @ObservedObject private var model = PackageModel.shared
    @ObservedObject private var settings = SettingsStore.shared

    public init(value: String? = nil) { self.value = value }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L.s("sysinfo.window.diagnostic-package", "Generate Diagnostic Package")).font(.title3.weight(.semibold))
            Text(L.s("sysinfo.pkg.intro", "Collects logs and system details into one ZIP file. A technician or an AI assistant can use it to find the cause of a problem. Nothing is sent anywhere."))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)

            HStack {
                Button(L.s("sysinfo.pkg.selectAll", "Select all")) { model.selected = Set(model.contributions.map(\.id)) }
                Button(L.s("sysinfo.pkg.selectNone", "Deselect all")) { model.selected = [] }
                Spacer()
                Text(L.s("sysinfo.pkg.count", "{0} of {1} selected", model.selected.count, model.contributions.count)).font(.caption).foregroundStyle(.secondary)
            }
            .disabled(model.isBuilding)

            List {
                ForEach(model.contributions) { c in
                    HStack(alignment: .top, spacing: 10) {
                        Toggle("", isOn: Binding(
                            get: { model.selected.contains(c.id) },
                            set: { on in if on { model.selected.insert(c.id) } else { model.selected.remove(c.id) } }))
                            .labelsHidden().toggleStyle(.checkbox)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(c.title()).font(.body.weight(.medium))
                                if c.needsAdmin {
                                    Text(L.s("sysinfo.pkg.needsAdmin", "needs administrator")).font(.caption2.weight(.semibold))
                                        .padding(.horizontal, 5).padding(.vertical, 1).background(.orange.opacity(0.18), in: Capsule())
                                }
                            }
                            Text(c.detail()).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer()
                        stateMark(model.itemStates[c.id])
                    }
                    .padding(.vertical, 2)
                }
            }
            .frame(minHeight: 220)
            .disabled(model.isBuilding)

            Toggle(isOn: $model.redact) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L.s("sysinfo.pkg.redact", "Remove personal details"))
                    Text(L.s("sysinfo.pkg.redactDetail", "Replaces the user name, computer name, serial numbers, MAC and IP addresses and the Wi-Fi name with placeholders."))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .disabled(model.isBuilding)
            protectedBox
            if !model.redact {
                Label(L.s("sysinfo.pkg.privacyWarning", "The files will contain serial numbers, MAC addresses, the Wi-Fi name and IP addresses."), systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
            }

            HStack {
                Text(L.s("sysinfo.pkg.saveTo", "Save to:")).foregroundStyle(.secondary)
                Text(model.destination.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button(L.s("sysinfo.pkg.choose", "Choose…")) { chooseFolder() }.disabled(model.isBuilding)
            }
            .font(.callout)

            footer
        }
        .padding(20)
        .frame(minWidth: 560, minHeight: 560)
        .onAppear { model.prepare(preselect: value) }
    }

    @ViewBuilder private var footer: some View {
        switch model.phase {
        case .choosing:
            HStack {
                Text(L.s("sysinfo.pkg.note", "The ZIP is saved to the folder above, named {0}.", PackageBuilder.fileName())).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(L.s("sysinfo.pkg.create", "Create")) { model.start() }
                    .keyboardShortcut(.defaultAction).disabled(model.selected.isEmpty)
            }
        case .building:
            VStack(alignment: .leading, spacing: 4) {
                ProgressView(value: model.fraction)
                HStack {
                    Text(L.s("sysinfo.pkg.building", "Collecting files… This can take a minute.")).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button(L.s("sysinfo.pkg.cancel", "Cancel")) { model.cancel() }.controlSize(.small)
                }
            }
        case .finished(let url):
            HStack {
                Label(L.s("sysinfo.pkg.done", "Created {0}", url.lastPathComponent), systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                Spacer()
                Button(L.s("sysinfo.pkg.showInFinder", "Show in Finder")) { ReportExporter.reveal(url) }
                Button(L.s("sysinfo.pkg.again", "New package")) { model.reset() }
            }
        case .failed(let message):
            VStack(alignment: .leading, spacing: 6) {
                Label(L.s("sysinfo.pkg.failed", "The package could not be created."), systemImage: "xmark.octagon").foregroundStyle(.red)
                DisclosureGroup(L.s("sysinfo.details", "Details")) { Text(message).font(.caption).textSelection(.enabled) }
                HStack { Spacer(); Button(L.s("sysinfo.retry", "Retry")) { model.reset(); model.start() } }
            }
        }
    }

    /// Items that need an administrator: off by default, one password prompt when included, exact commands shown.
    @ViewBuilder private var protectedBox: some View {
        if !model.adminContributions.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Image(systemName: "lock").foregroundStyle(.secondary)
                    Text(model.adminSelected
                         ? L.s("sysinfo.pkg.adminOn", "You will be asked for an administrator password once while the package is built. The commands only read data.")
                         : L.s("sysinfo.pkg.adminOff", "Some data can only be read by an administrator. Without it, those items are skipped."))
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    if !model.adminSelected {
                        Button(L.s("sysinfo.pkg.includeProtected", "Include protected data")) { model.includeProtected() }
                            .controlSize(.small).disabled(model.isBuilding)
                    }
                }
                if model.selected.contains(SystemInfoDiagnostics.protectedID) {
                    DisclosureGroup(L.s("sysinfo.pkg.showCommands", "Commands that will run")) {
                        Text(SystemInfoDiagnostics.protectedCommandList.joined(separator: "\n"))
                            .font(.caption.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .font(.caption)
                }
            }
            .padding(8)
            .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
        }
    }

    @ViewBuilder private func stateMark(_ s: PackageModel.ItemState?) -> some View {
        switch s {
        case .running: ProgressView().controlSize(.small)
        case .done: Image(systemName: "checkmark").foregroundStyle(.green)
        default: EmptyView()
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = model.destination
        if panel.runModal() == .OK, let url = panel.url { model.destination = url }
    }
}
