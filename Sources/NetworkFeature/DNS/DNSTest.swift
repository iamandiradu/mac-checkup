import SwiftUI
import CheckupCore

struct ResolverResult: Identifiable, Equatable {
    var id: String { server }
    var server: String
    var label: String
    var isSystem: Bool
    var ms: Double?
    var addresses: [String]
    var failed: Bool
}

/// Compares the system DNS servers with public ones (same question, twice, best kept). Pure conclusion helper.
enum DNSCompare {
    static let publicServers: [(String, String)] = [("1.1.1.1", "Cloudflare"), ("8.8.8.8", "Google"), ("9.9.9.9", "Quad9")]

    /// System answer differs completely from all public answers (or is empty while they answer) -> blocked/redirected.
    static func conclusion(_ results: [ResolverResult]) -> (Severity, String)? {
        let sys = results.filter { $0.isSystem && $0.ms != nil }
        let pub = results.filter { !$0.isSystem && $0.ms != nil }
        guard let s = sys.min(by: { $0.ms! < $1.ms! }) else {
            if !pub.isEmpty, results.contains(where: { $0.isSystem }) {
                return (.warning, L.s("net.dnstest.sysFailed", "Your DNS server did not answer, but public DNS servers did."))
            }
            return nil
        }
        let pubAddrs = Set(pub.flatMap(\.addresses))
        if !pubAddrs.isEmpty {
            let sysAddrs = Set(s.addresses)
            if sysAddrs.isEmpty || (sysAddrs.isDisjoint(with: pubAddrs) && sysAddrs.allSatisfy { NetAddress.isPrivate($0) || $0 == "0.0.0.0" }) {
                return (.warning, L.s("net.dnstest.blocked", "Your DNS server blocks or redirects this name (a filter, parental control or your provider)."))
            }
        }
        if let best = pub.min(by: { $0.ms! < $1.ms! }), let sm = s.ms, let bm = best.ms, bm > 0, sm / bm >= 2, sm - bm >= 20 {
            return (.info, L.s("net.dnstest.faster", "{0} answers {1}× faster than the DNS server used now.", best.label, String(format: "%.1f", sm / bm)))
        }
        return (.ok, L.s("net.dnstest.fine", "Your DNS server answers normally."))
    }
}

@MainActor
final class DNSTestStore: ObservableObject {
    static let shared = DNSTestStore()
    @Published private(set) var results: [ResolverResult] = []
    @Published private(set) var running = false
    private var task: Task<Void, Never>?

    func run(name: String) {
        guard !name.isEmpty, !NetAddress.isIPAddress(name) else { results = []; return }
        task?.cancel()
        running = true
        let system = SystemNetwork.dnsServers()
        var list = system.map { ResolverResult(server: $0, label: $0, isSystem: true, ms: nil, addresses: [], failed: false) }
        list += DNSCompare.publicServers.filter { p in !system.contains(p.0) }
            .map { ResolverResult(server: $0.0, label: $0.1, isSystem: false, ms: nil, addresses: [], failed: false) }
        results = list
        task = Task { [weak self] in
            await withTaskGroup(of: ResolverResult.self) { g in
                for r in list {
                    g.addTask {
                        var best: (Double, [String])?
                        for _ in 0..<2 {
                            if let a = await withTimeout(3, { MiniDNS.ask(name, type: .a, server: r.server, timeout: 2) }) {
                                let addrs = a.0.answers.filter { $0.type == DNSType.a.rawValue }.map(\.value)
                                if best == nil || a.1 < best!.0 { best = (a.1, addrs) }
                            }
                        }
                        var out = r
                        out.ms = best?.0; out.addresses = best?.1 ?? []; out.failed = best == nil
                        return out
                    }
                }
                for await r in g {
                    guard let self else { return }
                    if let i = self.results.firstIndex(where: { $0.server == r.server }) { self.results[i] = r }
                }
            }
            self?.running = false
        }
    }
}

struct DNSCompareCard: View {
    @ObservedObject var store: DNSTestStore
    var body: some View {
        if !store.results.isEmpty {
            SectionCard(L.s("net.dnstest.title", "Your DNS servers — DNS servers compared")) {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(store.results) { r in
                        HStack {
                            Image(systemName: r.isSystem ? "house" : "globe").frame(width: 18)
                            Text(r.isSystem ? L.s("net.dnstest.yours", "{0} (used now)", r.label) : "\(r.label) (\(r.server))")
                            Spacer()
                            if r.ms == nil && !r.failed { ProgressView().controlSize(.small) }
                            else if r.failed { Text(L.s("net.dnstest.noAnswer", "no answer")).foregroundStyle(.orange) }
                            else { Text(NetUtil.ms(r.ms)).monospacedDigit() }
                        }
                    }
                    if !store.running, let c = DNSCompare.conclusion(store.results) { VerdictLine(severity: c.0, text: c.1) }
                    Text(L.s("net.dnstest.note", "If iCloud Private Relay, Limit IP Address Tracking or an encrypted-DNS profile is on, apps may not use the servers listed here. Public servers asked: Cloudflare, Google, Quad9."))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}
