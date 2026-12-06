import SwiftUI
import AppKit
import CheckupCore

/// "Selected" card of the Applications page: insight first, facts, actions, notes.
struct AppCard: View {
    let app: InstalledApp
    let detail: AppDetail?
    let update: AppUpdate?
    let onUninstall: () -> Void
    @ObservedObject private var notes = AppNotesStore.shared
    @State private var noteText = ""
    @State private var editingFor: String?

    var body: some View {
        let now = Date()
        let problems = AppInsight.evaluate(app, now: now)
        let pill = AppInsight.pill(app)
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 10) {
                Image(nsImage: IconCache.icon(app.path)).resizable().frame(width: 48, height: 48)
                VStack(alignment: .leading, spacing: 4) {
                    Text(app.name).font(.title3.weight(.semibold))
                    HStack { StatusPill(pill.0, severity: pill.1); if let d = app.developer { Text(d).font(.callout).foregroundStyle(.secondary) } }
                }
            }
            if !problems.isEmpty {
                ProblemList(problems.map { var p = $0; p.action = nil; p.actionTitle = nil; return p }, allGoodText: "")
            }
            if let u = update { updateBox(u) }
            SectionCard(L.s("soft.app.details", "Details")) {
                FactRow(L.s("soft.app.version", "Version"), versionText)
                FactRow(L.s("soft.app.installed", "Installed"), app.installed.map { Format.date($0) })
                FactRow(L.s("soft.app.updated", "Updated"), app.updated.map { Format.date($0) })
                FactRow(L.s("soft.app.installedFor", "Installed for"), app.installed.map { Format.duration(now.timeIntervalSince($0)) })
                FactRow(L.s("soft.app.onDisk", "On disk"), app.sizeBytes.map { (app.sizeIsEstimate ? L.s("soft.app.atLeast", "at least {0}", Format.bytes($0)) : Format.bytes($0)) })
                FactRow(L.s("soft.app.data", "Data"), dataText)
                lastOpenedRow
                runningRow
                loginRow
                FactRow(L.s("soft.app.signature", "Signature"), signatureText, severity: signatureSeverity)
                FactRow(L.s("soft.app.arch", "Architecture"), app.arch.title, severity: app.arch == .intel ? .info : (app.arch == .intel32 ? .warning : nil))
                FactRow(L.s("soft.app.location", "Location"), SoftText.scrubHome(app.path))
                FactRow(L.s("soft.app.bundleID", "Bundle identifier"), app.bundleID)
                if let r = detail?.receipts, !r.isEmpty {
                    FactRow(L.s("soft.app.receipts", "Installer receipts"), r.joined(separator: ", "))
                }
                if let un = app.uninstallerPath {
                    FactRow(L.s("soft.app.uninstaller", "Own uninstaller"), (un as NSString).lastPathComponent)
                }
            }
            actions
            SectionCard(L.s("soft.app.note", "Note")) {
                TextEditor(text: $noteText)
                    .font(.callout)
                    .frame(minHeight: 60)
                    .scrollContentBackground(.hidden)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.08)))
                    .onChange(of: noteText) { _, new in if editingFor == app.id { notes.set(new, for: app) } }
                Text(L.s("soft.app.noteHint", "Your own note about this app. Saved automatically, kept when the app updates.")).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.leading, 4)
        .onAppear { syncNote() }
        .onChange(of: app.id) { _, _ in syncNote() }
    }

    private func syncNote() {
        editingFor = nil
        noteText = notes.note(for: app)
        DispatchQueue.main.async { editingFor = app.id }
    }

    private var versionText: String? {
        guard let v = app.version else { return app.build }
        if let b = app.build, b != v { return "\(v) (\(b))" }
        return v
    }

    private var dataText: String? {
        guard let d = detail else { return nil }
        if d.dataUnreadable && (d.dataBytes ?? 0) == 0 { return L.s("soft.app.dataNoAccess", "needs Full Disk Access to measure") }
        return d.dataBytes.map { Format.bytes($0) }
    }

    @ViewBuilder
    private var lastOpenedRow: some View {
        if let used = app.lastUsed {
            FactRow(L.s("soft.app.lastOpened", "Last opened"), "\(Format.date(used)) · \(SoftText.ago(used))")
        } else if !app.isSystem {
            FactRow(L.s("soft.app.lastOpened", "Last opened"), app.spotlightIndexed
                    ? L.s("soft.app.neverOpened", "no record (never opened from Finder or Dock)")
                    : L.s("soft.app.noSpotlight", "unknown (Spotlight does not index this disk)"))
        }
    }

    @ViewBuilder
    private var runningRow: some View {
        if let pids = detail?.runningPIDs, !pids.isEmpty {
            HStack {
                FactRow(L.s("soft.app.running", "Running now"), L.s("soft.app.processes", "{0} processes", pids.count))
                Button(L.s("soft.prob.show", "Show")) { AppRouter.shared.navigate(to: .processes, target: "\(pids[0])") }
                    .buttonStyle(.accentLink)
            }
        }
    }

    @ViewBuilder
    private var loginRow: some View {
        if let items = detail?.loginItems, !items.isEmpty {
            HStack {
                FactRow(L.s("soft.app.opensAtLogin", "Starts by itself"), L.s("soft.app.bgItems", "{0} background items", items.count))
                Button(L.s("soft.prob.show", "Show")) { AppRouter.shared.navigate(to: .loginItems, target: items[0]) }.buttonStyle(.accentLink)
            }
        }
    }

    private var signatureText: String? {
        guard let d = detail else { return app.source.title }
        let base: String
        switch d.signature ?? .unknown {
        case .apple: base = L.s("soft.sig.apple", "Apple")
        case .appStore: base = L.s("soft.sig.store", "App Store")
        case .developerID: base = L.s("soft.sig.devid", "Valid Developer ID")
        case .adHoc: base = L.s("soft.sig.adhoc", "Ad-hoc (no developer identity)")
        case .unsigned: base = L.s("soft.sig.unsigned", "Not signed")
        case .invalid: base = L.s("soft.sig.invalid", "Damaged or modified signature")
        case .unknown: base = app.source.title
        }
        if let g = d.gatekeeper, g.lowercased().contains("notarized") { return base + " · " + L.s("soft.sig.notarized", "notarized") }
        return base
    }

    private var signatureSeverity: Severity? {
        switch detail?.signature {
        case .invalid?: return .warning
        case .unsigned?, .adHoc?: return .info
        default: return nil
        }
    }

    private func updateBox(_ u: AppUpdate) -> some View {
        SectionCard(L.s("soft.app.updateAvail", "Update available"), alert: .info) {
            Text(L.s("soft.app.updateText", "Version {0} is available (installed: {1}).", u.available, u.installed ?? "?")).font(.callout)
            HStack {
                if u.source == .homebrew {
                    Button(L.s("soft.apps.upd.brew", "Update with Homebrew")) { Task { _ = await AppsStore.shared.upgrade(u) } }
                        .disabled(AppsStore.shared.upgrading.contains(u.appPath))
                    if AppsStore.shared.upgrading.contains(u.appPath) { ProgressView().controlSize(.small) }
                } else {
                    Button(L.s("soft.app.openToUpdate", "Open the app to update")) { NSWorkspace.shared.open(app.url) }
                    if let l = u.link, let url = URL(string: l), url.scheme == "https" {
                        Button(L.s("soft.app.downloadPage", "Download page")) { NSWorkspace.shared.open(url) }
                    }
                }
            }
        }
    }

    private var actions: some View {
        let block = Uninstaller.blockReason(app)
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Button(L.s("soft.apps.open", "Open")) { NSWorkspace.shared.open(app.url) }
                Button(L.s("soft.apps.reveal", "Reveal in Finder")) { SoftOpen.reveal(app.path) }
                Button(L.s("soft.app.uninstall", "Uninstall…")) { onUninstall() }.disabled(block != nil)
                Menu(L.s("soft.app.more", "More")) {
                    Button(L.s("soft.app.searchOnline", "Search online")) { AppRouter.shared.searchOnline("\(app.name) mac app") }
                    Button(L.s("soft.app.copy", "Copy details")) { copyDetails() }
                    Button(L.s("soft.app.dataFolders", "Show app data folders")) { showDataFolders() }
                    Button(L.s("soft.app.checkNewer", "Check for a newer version")) { checkNewer() }
                    if app.source == .appStore {
                        Button(L.s("soft.app.openStore", "Open in App Store")) { openInStore() }
                    }
                }
                .fixedSize()
            }
            if let block { Text(Uninstaller.blockText(block)).font(.caption).foregroundStyle(.secondary) }
            if app.uninstallerPath != nil && block == nil {
                Text(L.s("soft.app.useOwnUninstaller", "This app has its own uninstaller. Use it first: it also removes drivers and helpers that only the vendor knows about."))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func copyDetails() {
        var lines = [app.name]
        if let v = versionText { lines.append(L.s("soft.app.version", "Version") + ": " + v) }
        if let d = app.developer { lines.append(L.s("soft.app.developer", "Developer") + ": " + d) }
        if let id = app.bundleID { lines.append(L.s("soft.app.bundleID", "Bundle identifier") + ": " + id) }
        lines.append(L.s("soft.app.arch", "Architecture") + ": " + app.arch.title)
        if let s = app.sizeBytes { lines.append(L.s("soft.app.onDisk", "On disk") + ": " + Format.bytes(s)) }
        lines.append(L.s("soft.app.location", "Location") + ": " + SoftText.scrubHome(app.path))
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
    }

    private func showDataFolders() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let urls = Leftovers.candidates(bundleID: app.bundleID ?? "", name: app.name, home: home)
            .filter { FileManager.default.fileExists(atPath: $0.path) }
        if urls.isEmpty {
            Confirm.inform(title: L.s("soft.app.dataFolders", "Show app data folders"), message: L.s("soft.app.noDataFolders", "No data folders of this app were found in your Library."))
        } else {
            NSWorkspace.shared.activateFileViewerSelecting(urls)
        }
    }

    private func checkNewer() {
        if app.source == .appStore { openInStore(); return }
        if app.sparkleFeedURL != nil || BrewParser.brewPath != nil {
            AppsStore.shared.filter = .updates
            AppsStore.shared.checkUpdates()
            return
        }
        AppRouter.shared.searchOnline("\(app.name) for Mac latest version")
    }

    private func openInStore() {
        let q = app.name.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? app.name
        if let url = URL(string: "macappstore://search.itunes.apple.com/WebObjects/MZSearch.woa/wa/search?q=\(q)") {
            NSWorkspace.shared.open(url)
        }
    }
}

/// Uninstall: confirm → quit → Trash → leftovers preview → Trash.
struct UninstallSheet: View {
    let app: InstalledApp
    let onClose: () -> Void

    enum Phase: Equatable { case confirm, working(String), leftovers, done(String), failed(String), needsPermission }
    @State private var phase: Phase = .confirm
    @State private var items: [LeftoverItem] = []
    @State private var receipts: [String] = []
    @State private var forgetReceipts = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(nsImage: IconCache.icon(app.path)).resizable().frame(width: 32, height: 32)
                Text(L.s("soft.un.title", "Uninstall {0}", app.name)).font(.title3.weight(.semibold))
            }
            switch phase {
            case .confirm:
                Text(L.s("soft.un.confirm", "{0} will be quit and moved to the Trash. You can put it back from the Trash until you empty it. After that, Mac Checkup shows the data it left behind so you can choose what to remove.", app.name))
                if app.uninstallerPath != nil {
                    Label(L.s("soft.app.useOwnUninstaller", "This app has its own uninstaller. Use it first: it also removes drivers and helpers that only the vendor knows about."), systemImage: "info.circle")
                        .font(.callout).foregroundStyle(.secondary)
                }
                if app.source == .appStore {
                    Text(L.s("soft.un.storeNote", "App Store apps belong to the system; macOS may ask for your password.")).font(.callout).foregroundStyle(.secondary)
                }
                HStack {
                    Spacer()
                    Button(L.s("core.cancel", "Cancel"), action: onClose).keyboardShortcut(.cancelAction)
                    if let u = app.uninstallerPath {
                        Button(L.s("soft.un.openOwn", "Open its uninstaller")) { NSWorkspace.shared.open(URL(fileURLWithPath: u)); onClose() }
                    }
                    Button(L.s("soft.un.moveToTrash", "Move to Trash"), role: .destructive) { Task { await run() } }
                }
            case .working(let text):
                HStack { ProgressView().controlSize(.small); Text(text) }
            case .needsPermission:
                StateView(.noPermission(hint: L.s("soft.un.appMgmt", "macOS did not allow Mac Checkup to change another developer's app. Allow it under Privacy & Security > App Management, or drag the app to the Trash yourself."),
                                        action: .url(SettingsPane.appManagement)))
                HStack { Spacer(); Button(L.s("core.ok", "OK"), action: onClose) }
            case .leftovers:
                leftoversView
            case .done(let text):
                Label(text, systemImage: "checkmark.circle").foregroundStyle(.green)
                HStack { Spacer(); Button(L.s("core.ok", "OK"), action: onClose).keyboardShortcut(.defaultAction) }
            case .failed(let text):
                Label(text, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).textSelection(.enabled)
                HStack { Spacer(); Button(L.s("core.ok", "OK"), action: onClose) }
            }
        }
        .padding(20)
        .frame(width: 560)
    }

    private var leftoversView: some View {
        VStack(alignment: .leading, spacing: 8) {
            if items.isEmpty && receipts.isEmpty {
                Text(L.s("soft.un.noLeftovers", "{0} is in the Trash. No leftovers were found.", app.name))
                HStack { Spacer(); Button(L.s("core.ok", "OK"), action: onClose).keyboardShortcut(.defaultAction) }
            } else {
                Text(L.s("soft.un.leftovers", "{0} is in the Trash. It left these files behind. Ticked items go to the Trash too; system-wide items are moved to a backup folder and need your password.", app.name))
                    .font(.callout)
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach($items) { $it in
                            Toggle(isOn: $it.selected) {
                                HStack {
                                    Text(SoftText.scrubHome(it.url.path)).font(.callout).lineLimit(1).truncationMode(.middle)
                                    if it.systemWide { StatusPill(L.s("soft.un.systemWide", "System-wide"), severity: .info) }
                                    Spacer()
                                    Text(it.sizeBytes.map { Format.bytes($0) } ?? "").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                }
                            }
                        }
                        if !receipts.isEmpty {
                            Toggle(isOn: $forgetReceipts) {
                                Text(L.s("soft.un.receipts", "Forget installer receipts: {0}", receipts.joined(separator: ", "))).font(.callout)
                            }
                        }
                    }
                }
                .frame(maxHeight: 260)
                let total = items.filter(\.selected).compactMap(\.sizeBytes).reduce(0, +)
                HStack {
                    Text(L.s("soft.un.selectedSize", "Selected: {0}", Format.bytes(total))).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button(L.s("soft.un.keep", "Keep them"), action: onClose)
                    Button(L.s("soft.un.removeSelected", "Move selected to Trash"), role: .destructive) { Task { await removeSelected() } }
                        .disabled(!items.contains(where: \.selected) && !forgetReceipts)
                }
            }
        }
    }

    @MainActor
    private func run() async {
        phase = .working(L.s("soft.un.quitting", "Quitting {0}…", app.name))
        guard await Uninstaller.quitIfRunning(app) else {
            phase = .failed(L.s("soft.un.stillRunning", "{0} did not quit. Save your work in it, quit it and try again.", app.name))
            return
        }
        phase = .working(L.s("soft.un.trashing", "Moving to the Trash…"))
        receipts = await Uninstaller.receipts(for: app)
        switch await Uninstaller.trashBundle(app) {
        case .trashed:
            ActivityLog.shared.add(tool: L.s("soft.un.tool", "Uninstall"), note: L.s("soft.un.trashedNote", "{0} moved to the Trash", app.name))
            AppsStore.shared.removeFromList(app)
            phase = .working(L.s("soft.un.searching", "Looking for leftovers…"))
            let teams = Set(AppsStore.shared.apps.compactMap(\.teamID))
            let a = app
            items = await Task.detached { Leftovers.find(app: a, otherTeams: teams) }.value
            phase = .leftovers
        case .needsAppManagement:
            phase = .needsPermission
        case .cancelled:
            onClose()
        case .failed(let t):
            phase = .failed(L.s("soft.un.failed", "The app could not be moved to the Trash: {0}", t))
        }
    }

    @MainActor
    private func removeSelected() async {
        let chosen = items.filter(\.selected)
        let details = chosen.map { SoftText.scrubHome($0.url.path) } + (forgetReceipts ? receipts.map { "pkgutil --forget \($0)" } : [])
        guard Confirm.ask(title: L.s("soft.un.confirmLeftovers", "Remove {0} leftovers?", chosen.count),
                          message: L.s("soft.un.confirmLeftovers.m", "Files in your Library go to the Trash. System-wide files are moved to Mac Checkup's backup folder."),
                          details: details, confirmTitle: L.s("soft.un.removeSelected", "Move selected to Trash"), destructive: true) else { return }
        phase = .working(L.s("soft.un.removing", "Removing leftovers…"))
        let teams = Set(AppsStore.shared.apps.compactMap(\.teamID))
        let r = await Uninstaller.removeLeftovers(items, app: app, otherTeams: teams, receipts: forgetReceipts ? receipts : [])
        if r.failed.isEmpty {
            phase = .done(L.s("soft.un.done", "Done. {0} items were moved.", r.moved))
        } else {
            phase = .failed(L.s("soft.un.partly", "{0} items were moved; these could not be: {1}", r.moved, r.failed.map(SoftText.scrubHome).joined(separator: ", ")))
        }
    }
}
