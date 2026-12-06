import SwiftUI
import CheckupCore

final class FirewallStore: ObservableObject {
    static let shared = FirewallStore()
    @Published private(set) var status: FirewallStatus?
    @Published private(set) var apps: LoadState<[FirewallAppRule]> = .loading
    @Published private(set) var busy = false
    @Published private(set) var pfText: String?
    @Published var filter = ""

    @MainActor func load() {
        Task { @MainActor in
            async let s = SocketFilter.readStatus()
            async let a = SocketFilter.readApps()
            status = await s
            if let list = await a {
                apps = list.isEmpty ? .empty(L.s("net.fw.noRules", "No app rules yet. macOS adds one when an app first asks to accept incoming connections.")) : .loaded(list)
            } else {
                apps = .failed(L.s("net.fw.unreadable", "The firewall tool could not be started."))
            }
        }
    }

    @MainActor func toggle(_ rule: FirewallAppRule) {
        busy = true
        Task { @MainActor in
            _ = await SocketFilter.setApp(path: rule.path, block: rule.allowed)
            busy = false
            load()
        }
    }

    @MainActor func setEnabled(_ on: Bool) {
        busy = true
        Task { @MainActor in _ = await SocketFilter.setEnabled(on); busy = false; load() }
    }

    @MainActor func setOption(_ option: SocketFilter.Option, on: Bool) {
        busy = true
        Task { @MainActor in _ = await SocketFilter.setOption(option, on: on); busy = false; load() }
    }

    @MainActor func readPF() {
        Task { @MainActor in
            let r = await SocketFilter.readPF()
            if r.cancelledByUser { return }
            pfText = r.stdout.isEmpty ? r.stderr : r.stdout
        }
    }
}

struct FirewallTool: View {
    @ObservedObject var store = FirewallStore.shared
    @ObservedObject var journal = ChangeJournal.shared
    @ObservedObject var router = AppRouter.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ToolIntro(title: L.s("net.fw.title", "Firewall"),
                      text: L.s("net.fw.subtitle", "macOS Application Firewall — incoming connections")) {
                Button(L.s("net.fw.openSettings", "Open Firewall settings")) { SettingsPane.open(SettingsPane.firewall) }
                Button(L.s("net.refresh", "Refresh")) { store.load() }
            }
            if let s = store.status {
                if s.enabled == false {
                    ProblemList([Problem(id: "fw.off", severity: .warning, title: L.s("net.fw.offProblem", "The firewall is off"),
                                         explanation: L.s("net.fw.offExplain", "Any app can accept connections from other devices on the network. On public Wi-Fi this is a risk; at home behind a router it matters less."),
                                         actionTitle: L.s("net.fw.openSettings", "Open Firewall settings"), action: .url(SettingsPane.firewall))], allGoodText: "")
                }
                if s.managed { VerdictLine(severity: .info, text: L.s("net.fw.managed", "This firewall is managed by your organisation; changes may be refused.")) }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 10)], spacing: 10) {
                    card(L.s("net.fw.state", "Firewall"), s.enabled, L.s("net.fw.stateEx", "Blocks incoming connections to apps you have not allowed."))
                    card(L.s("net.fw.blockAll", "Block all incoming connections"), s.blockAll, L.s("net.fw.blockAllEx", "Only basic services (DHCP, Bonjour, IPsec) get through; sharing services stop working."), invert: true,
                         toggle: s.enabled == true && !s.managed ? .blockAll : nil)
                    card(L.s("net.fw.builtIn", "Allow built-in signed software"), s.allowBuiltIn, L.s("net.fw.builtInEx", "Apple's own apps may accept connections without asking."), invert: true)
                    card(L.s("net.fw.downloaded", "Allow downloaded signed software"), s.allowDownloaded, L.s("net.fw.downloadedEx", "Apps signed by a known developer may accept connections without asking."), invert: true)
                    card(L.s("net.fw.stealth", "Stealth mode"), s.stealth, L.s("net.fw.stealthEx", "This Mac does not answer pings and port probes from the network."),
                         toggle: s.enabled == true && !s.managed ? .stealth : nil)
                }
                HStack {
                    if s.enabled == true {
                        Button(L.s("net.fw.turnOff", "Turn off")) { store.setEnabled(false) }.disabled(store.busy)
                    } else if s.enabled == false {
                        Button(L.s("net.fw.turnOn", "Turn on")) { store.setEnabled(true) }.buttonStyle(.borderedProminent).disabled(store.busy)
                    }
                    undoLink
                }
            } else {
                StateView(.loading(L.s("net.fw.loading", "Loading firewall rules…")))
            }
            Text(L.s("net.fw.noOutbound", "macOS's built-in firewall has no outgoing rules: it cannot stop an app from connecting out. That needs a network-filter app (Little Snitch, LuLu and similar)."))
                .font(.callout).foregroundStyle(.secondary)
            SectionCard(L.s("net.fw.apps", "App rules"), subtitle: L.s("net.fw.appsSub", "Click the chip to allow or block incoming connections")) {
                VStack(alignment: .leading, spacing: 8) {
                    TextField(L.s("net.fw.filter", "Filter by name or path"), text: $store.filter).textFieldStyle(.roundedBorder)
                    store.apps.view(loadingText: L.s("net.fw.loading", "Loading firewall rules…")) { list in
                        let shown = list.filter { store.filter.isEmpty || $0.path.localizedCaseInsensitiveContains(store.filter) }
                        if shown.isEmpty { StateView(.empty(L.s("net.fw.noMatch", "No rule matches the filter."))) }
                        VStack(spacing: 0) {
                            ForEach(shown) { r in
                                HStack(spacing: 8) {
                                    AppIcon(path: r.bundlePath ?? r.path, size: 20)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(r.name)
                                        Text(r.path).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                                    }
                                    Spacer()
                                    Button { store.toggle(r) } label: {
                                        Chip(text: r.allowed ? L.s("net.fw.allowChip", "Allow incoming") : L.s("net.fw.blockChip", "Block incoming"), severity: r.allowed ? .ok : .critical)
                                    }
                                    .buttonStyle(.plain).disabled(store.busy)
                                    .help(r.allowed ? L.s("net.fw.allowTip", "Allowed — click to block incoming connections") : L.s("net.fw.blockTip", "Blocked — click to allow incoming connections"))
                                    .contextMenu {
                                        Button(L.s("net.fw.allow", "Allow incoming")) { if !r.allowed { store.toggle(r) } }
                                        Button(L.s("net.fw.block", "Block incoming")) { if r.allowed { store.toggle(r) } }
                                        Button(L.s("net.fw.reload", "Reload rules")) { store.load() }
                                    }
                                }
                                .padding(.vertical, 4)
                                Divider()
                            }
                        }
                    }
                }
            }
            SectionCard(L.s("net.fw.pf", "Packet filter (pf)"), subtitle: L.s("net.fw.pfSub", "Low-level rules some VPN and security apps load. Reading them needs an administrator password.")) {
                if let t = store.pfText {
                    ScrollView { Text(t).font(.system(.caption, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }.frame(maxHeight: 220)
                } else {
                    Button(L.s("net.fw.pfRead", "Show pf status and rules…")) { store.readPF() }
                }
            }
        }
        .onAppear { store.load() }
        .onChange(of: router.refreshToken) { store.load() }
    }

    @ViewBuilder private var undoLink: some View {
        let recs = journal.records(module: NetworkModule.id).filter { $0.kind == SocketFilter.journalKind }
        if !recs.isEmpty {
            Menu(L.s("net.undo", "Undo")) {
                ForEach(recs) { r in
                    Button(r.title) { Task { _ = await ChangeJournal.shared.revert(r.id); store.load() } }
                }
            }
            .fixedSize()
        }
    }

    private func card(_ title: String, _ value: Bool?, _ explanation: String, invert: Bool = false, toggle: SocketFilter.Option? = nil) -> some View {
        let sev: Severity = value == nil ? .notTested : (value! != invert ? .ok : .info)
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).fontWeight(.semibold)
                Spacer()
                if let v = value { StatusPill(v ? L.s("net.on", "On") : L.s("net.off", "Off"), severity: title == L.s("net.fw.state", "Firewall") && !v ? .warning : sev) }
            }
            Text(explanation).font(.caption).foregroundStyle(.secondary)
            if let option = toggle, let v = value {
                Button(v ? L.s("net.fw.turnOff", "Turn off") : L.s("net.fw.turnOn", "Turn on")) { store.setOption(option, on: !v) }
                    .controlSize(.small).disabled(store.busy)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.04)))
    }
}
