import SwiftUI
import CheckupCore

/// "What Mac Checkup can do": localised overview, one column per area. Each item opens its page.
public struct FeaturesWindow: View {
    let value: String?
    public init(value: String? = nil) { self.value = value }

    struct Group: Identifiable {
        var id: String
        var symbol: String
        var title: String
        var items: [(String, PageID, String?)]
    }

    var groups: [Group] {
        [
            Group(id: "monitor", symbol: "gauge.with.dots.needle.67percent", title: L.s("shell.features.monitor", "Monitoring"), items: [
                (L.s("shell.features.m1", "CPU and GPU load, cluster frequencies"), .dashboard, nil),
                (L.s("shell.features.m2", "Temperatures, power and fans in real time"), .thermal, "sensors"),
                (L.s("shell.features.m3", "Memory pressure, swap and top apps"), .memory, nil),
                (L.s("shell.features.m4", "Thermal slowdown detection"), .thermal, nil),
                (L.s("shell.features.m5", "System health check with plain advice"), .dashboard, nil),
                (L.s("shell.features.m6", "Menu-bar readings and a floating widget"), .settings, "widget"),
            ]),
            Group(id: "diag", symbol: "stethoscope", title: L.s("shell.features.diag", "Diagnostics"), items: [
                (L.s("shell.features.d1", "Unified log with explanations"), .log, nil),
                (L.s("shell.features.d2", "Kernel panics and app crashes"), .crashes, nil),
                (L.s("shell.features.d3", "SSD health (SMART) and First Aid"), .storage, "smart"),
                (L.s("shell.features.d4", "System and kernel extensions"), .extensions, nil),
                (L.s("shell.features.d5", "Full system report (PDF and HTML)"), .systemInfo, nil),
                (L.s("shell.features.d6", "Energy use per app"), .power, "energy"),
            ]),
            Group(id: "system", symbol: "gearshape.2", title: L.s("shell.features.system", "System tools"), items: [
                (L.s("shell.features.s1", "Background items (launchd agents and daemons)"), .backgroundItems, nil),
                (L.s("shell.features.s2", "Login items"), .loginItems, nil),
                (L.s("shell.features.s3", "Live process monitor"), .processes, nil),
                (L.s("shell.features.s4", "Installed applications"), .applications, nil),
                (L.s("shell.features.s5", "Safe clean-ups with Revert"), .tools, "clean"),
                (L.s("shell.features.s6", "Shutdown and sleep timer"), .tools, "shutdown"),
            ]),
            Group(id: "net", symbol: "network", title: L.s("shell.features.net", "Network tools"), items: [
                (L.s("shell.features.n1", "Ping monitor with latency chart"), .network, "ping"),
                (L.s("shell.features.n2", "Visual traceroute"), .network, "trace"),
                (L.s("shell.features.n3", "Port scanner and LAN discovery"), .network, "lan"),
                (L.s("shell.features.n4", "Wi-Fi analyser"), .network, "wifi"),
                (L.s("shell.features.n5", "Internet speed test"), .network, "speed"),
                (L.s("shell.features.n6", "DNS lookup and network fixes"), .network, "dns"),
            ]),
            Group(id: "bench", symbol: "flame", title: L.s("shell.features.bench", "Benchmark & tests"), items: [
                (L.s("shell.features.b1", "CPU, GPU and whole-system stress tests"), .thermal, "stress"),
                (L.s("shell.features.b2", "Disk speed benchmark"), .storage, "benchmark"),
                (L.s("shell.features.b3", "Memory test and bandwidth"), .memory, "test"),
                (L.s("shell.features.b4", "CPU and GPU benchmark"), .benchmark, nil),
                (L.s("shell.features.b5", "Large file finder"), .storage, "space"),
                (L.s("shell.features.b6", "Real-world battery test"), .power, "battery"),
            ]),
        ]
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 12) {
                    AppLogo(size: 48, animated: false)
                    VStack(alignment: .leading) {
                        Text(L.s("shell.window.features", "What Mac Checkup can do")).font(.title2.weight(.semibold))
                        Text(L.s("shell.features.subtitle", "Click a line to open it.")).foregroundStyle(.secondary)
                    }
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), alignment: .top)], alignment: .leading, spacing: 14) {
                    ForEach(groups) { g in
                        SectionCard(g.title) {
                            VStack(alignment: .leading, spacing: 6) {
                                ForEach(Array(g.items.enumerated()), id: \.offset) { _, item in
                                    Button {
                                        CloseBehavior.showMainWindow(page: item.1, target: item.2)
                                    } label: {
                                        Label(item.0, systemImage: "checkmark").font(.callout).multilineTextAlignment(.leading)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }
                Text(L.s("shell.features.footer", "Based on SMD Win by Paul Chirila · GPL-3.0")).font(.caption).foregroundStyle(.secondary)
            }
            .padding(22)
        }
        .frame(minWidth: 560, minHeight: 460)
    }
}

/// Auxiliary window "licenses": the app licence, its origin and the components it uses.
public struct LicensesWindow: View {
    let value: String?
    public init(value: String? = nil) { self.value = value }

    struct Component: Identifiable {
        var id: String { name }
        var name: String
        var license: String
        var note: String
        var url: String
    }

    var components: [Component] {
        [
            Component(name: "SMD Win", license: "GPL-3.0", note: L.s("shell.licenses.smdwin", "The Windows tool by Paul Chirila that Mac Checkup is based on: features, texts, thresholds and explanations."), url: "https://www.gnu.org/licenses/gpl-3.0.html"),
            Component(name: "Apple system frameworks", license: L.s("shell.licenses.apple", "Part of macOS"), note: L.s("shell.licenses.appleNote", "SwiftUI, AppKit, IOKit, Metal and other frameworks that ship with macOS. Nothing else is bundled."), url: "https://developer.apple.com/documentation"),
        ]
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                SectionCard(L.s("shell.licenses.appTitle", "Mac Checkup license")) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(L.s("shell.licenses.appBody", "Mac Checkup is free and open-source software, released under the GNU General Public License v3.0. You can use it at home or at work, read its code, change it and share it; changed versions are shared under the same license. It comes without any warranty."))
                            .fixedSize(horizontal: false, vertical: true)
                        Link(L.s("shell.licenses.full", "Read the full license (gnu.org)"), destination: URL(string: "https://www.gnu.org/licenses/gpl-3.0.html")!)
                    }
                }
                SectionCard(L.s("shell.licenses.thirdTitle", "Components and origin"), subtitle: L.s("shell.licenses.thirdSub", "Each keeps its own license.")) {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(components) { c in
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text(c.name).font(.callout.weight(.semibold))
                                    Text(c.license).font(.caption).foregroundStyle(.secondary)
                                    Spacer()
                                    if let u = URL(string: c.url) { Link(L.s("shell.licenses.link", "Details"), destination: u).font(.caption) }
                                }
                                Text(c.note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
            }
            .padding(22)
        }
        .frame(minWidth: 520, minHeight: 400)
    }
}
