import Foundation
import SwiftUI
import CheckupCore

enum StepState: String, Equatable, Codable { case pending, running, ok, warning, failed, skipped }

struct DiagnosisStep: Identifiable, Equatable {
    var id: String
    var title: String
    var state: StepState
    var explanation: String?
    var fix: JumpAction?
    var detail: String? = nil
}

/// Layered connection check (port of SMD Win NetworkDiagnosisService): interface up -> IPv4 -> gateway -> router ping
/// -> internet ping by IP (bypassing DNS) -> DNS -> real web request (+ Apple captive-portal probe).
enum Diagnosis {
    static let order = ["interface", "ipv4", "gateway", "router", "internet", "dns", "web"]

    static func title(_ id: String) -> String {
        switch id {
        case "interface": L.s("net.diag.step.interface", "Network interface")
        case "ipv4": L.s("net.diag.step.ipv4", "IP address (DHCP)")
        case "gateway": L.s("net.diag.step.gateway", "Router address")
        case "router": L.s("net.diag.step.router", "Router answers")
        case "internet": L.s("net.diag.step.internet", "Internet (8.8.8.8, no DNS)")
        case "dns": L.s("net.diag.step.dns", "DNS (google.com)")
        default: L.s("net.diag.step.web", "Web (https://www.google.com)")
        }
    }

    static func explanation(_ id: String) -> String {
        switch id {
        case "interface": L.s("net.diag.ex.interface", "Wi-Fi or a cable must be connected and switched on.")
        case "ipv4": L.s("net.diag.ex.ipv4", "The router must give this Mac an address.")
        case "gateway": L.s("net.diag.ex.gateway", "The address of your router, the door to the internet.")
        case "router": L.s("net.diag.ex.router", "When the router does not answer, the problem is in your home network.")
        case "internet": L.s("net.diag.ex.internet", "An address on the internet, reached without looking up a name.")
        case "dns": L.s("net.diag.ex.dns", "Turns names like google.com into addresses.")
        default: L.s("net.diag.ex.web", "A real web page request, like a browser does.")
        }
    }

    /// The probes the diagnosis uses; replaced in tests.
    struct Probes: Sendable {
        var snapshot: @Sendable () -> SystemNetwork.Snapshot = { SystemNetwork.snapshot() }
        var interfaceUp: @Sendable (String?) -> Bool = { name in
            guard let name else { return false }
            return InterfaceCollector.collect(includeMedia: false).first { $0.id == name }?.isUp ?? false
        }
        var ping: @Sendable (String) async -> Double? = { await ICMPPinger.medianAsync($0, timeout: 1.5) }
        var resolve: @Sendable (String) async -> (ms: Double, addresses: [String])? = { await ICMPPinger.resolveTime($0, timeout: 4) }
        var web: @Sendable () async -> (ok: Bool, captive: Bool, detail: String) = { await Diagnosis.webProbe() }
    }

    /// Real HTTP request + Apple's captive-portal probe.
    static func webProbe() async -> (ok: Bool, captive: Bool, detail: String) {
        let session = URLSession(configuration: .ephemeral)
        var ok = false, detail = ""
        if let url = URL(string: "https://www.google.com/generate_204") {
            var req = URLRequest(url: url, timeoutInterval: 6); req.httpMethod = "GET"
            do {
                let (_, resp) = try await session.data(for: req)
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                ok = (200..<400).contains(code); detail = "HTTP \(code)"
            } catch { detail = error.localizedDescription }
        }
        var captive = false
        if let url = URL(string: "http://captive.apple.com/hotspot-detect.html") {
            if let (d, _) = try? await session.data(for: URLRequest(url: url, timeoutInterval: 5)) {
                let body = String(data: d, encoding: .utf8) ?? ""
                captive = !body.contains("Success")
            }
        }
        return (ok && !captive, captive, detail)
    }

    static func run() -> AsyncStream<DiagnosisStep> { run(probes: Probes()) }

    static func run(probes: Probes) -> AsyncStream<DiagnosisStep> {
        AsyncStream { cont in
            let task = Task {
                func emit(_ id: String, _ state: StepState, _ detail: String? = nil, fix: JumpAction? = nil) {
                    cont.yield(DiagnosisStep(id: id, title: title(id), state: state, explanation: explanation(id), fix: fix, detail: detail))
                }
                func skipRest(from id: String, reason: String) {
                    guard let i = order.firstIndex(of: id) else { return }
                    for later in order[(i + 1)...] { emit(later, .skipped, reason) }
                }
                let snap = await Task.detached { probes.snapshot() }.value
                emit("interface", .running)
                let up = await Task.detached { probes.interfaceUp(snap.primaryInterface) }.value
                guard up, let iface = snap.primaryInterface else {
                    emit("interface", .failed, L.s("net.diag.d.noInterface", "No active network interface"), fix: .url(SettingsPane.network))
                    skipRest(from: "interface", reason: L.s("net.diag.skip.noInterface", "Skipped — no active network interface"))
                    cont.finish(); return
                }
                emit("interface", .ok, iface + (snap.isVPN ? " (VPN)" : ""))
                emit("ipv4", .running)
                guard let addr = snap.primaryAddress, !addr.hasPrefix("169.254.") else {
                    emit("ipv4", .failed, snap.primaryAddress.map { L.s("net.diag.d.selfAssigned", "Self-assigned address {0}", $0) } ?? L.s("net.diag.d.noIP", "No IPv4 address"),
                         fix: .page("network", target: "fixes"))
                    skipRest(from: "ipv4", reason: L.s("net.diag.skip.noIP", "Skipped — no IP address"))
                    cont.finish(); return
                }
                emit("ipv4", .ok, addr)
                emit("gateway", .running)
                guard let gw = snap.gateway else {
                    emit("gateway", .failed, L.s("net.diag.d.noGateway", "No router address on any active interface"), fix: .page("network", target: "fixes"))
                    skipRest(from: "gateway", reason: L.s("net.diag.skip.noGateway", "Skipped — no router address"))
                    cont.finish(); return
                }
                emit("gateway", snap.gatewayAmbiguous ? .warning : .ok,
                     snap.gatewayAmbiguous ? L.s("net.diag.d.ambiguous", "{0} — several routes are active (VPN or two connections); the result may be inexact", gw) : gw)
                emit("router", .running)
                let routerMs = await probes.ping(gw)
                guard let rms = routerMs else {
                    emit("router", .failed, L.s("net.diag.d.noResponse", "{0} — no response", gw), fix: .page("network", target: "ping:\(gw)"))
                    skipRest(from: "router", reason: L.s("net.diag.skip.router", "Skipped — router unreachable"))
                    cont.finish(); return
                }
                emit("router", rms > 50 ? .warning : .ok, "\(gw) — \(Int(rms.rounded())) ms")
                emit("internet", .running)
                let netMs = await probes.ping("8.8.8.8")
                guard let nms = netMs else {
                    emit("internet", .failed, L.s("net.diag.d.noResponse", "{0} — no response", "8.8.8.8"), fix: .page("network", target: "ping:8.8.8.8"))
                    skipRest(from: "internet", reason: L.s("net.diag.skip.internet", "Skipped — internet unreachable"))
                    cont.finish(); return
                }
                emit("internet", nms > 120 ? .warning : .ok, "8.8.8.8 — \(Int(nms.rounded())) ms")
                emit("dns", .running)
                if let r = await probes.resolve("google.com") {
                    emit("dns", r.ms > 300 ? .warning : .ok, "google.com → \(r.addresses.first ?? "") · \(Int(r.ms.rounded())) ms")
                } else {
                    emit("dns", .failed, L.s("net.diag.d.dnsFailed", "No addresses returned"), fix: .page("network", target: "fixes"))
                    skipRest(from: "dns", reason: L.s("net.diag.skip.dns", "Skipped — DNS failed first"))
                    cont.finish(); return
                }
                emit("web", .running)
                let w = await probes.web()
                if w.captive {
                    emit("web", .failed, L.s("net.diag.d.captive", "A sign-in page (captive portal) intercepts web requests"))
                } else {
                    emit("web", w.ok ? .ok : .failed, w.detail)
                }
                cont.finish()
            }
            cont.onTermination = { _ in task.cancel() }
        }
    }

    /// Final state per step id from a stream of updates. Pure.
    static func latest(_ updates: [DiagnosisStep]) -> [DiagnosisStep] {
        var byId: [String: DiagnosisStep] = [:]
        for u in updates { byId[u.id] = u }
        return order.compactMap { byId[$0] }
    }

    /// The verdict: the first failing step decides. nil = no problem. Pure (unit-tested table).
    static func conclusion(_ steps: [DiagnosisStep]) -> Problem? {
        let final = latest(steps)
        guard let failed = final.first(where: { $0.state == .failed }) else {
            if let warn = final.first(where: { $0.state == .warning }) {
                if warn.id == "gateway" {
                    return Problem(id: "net.diag.ambiguous", severity: .info, title: L.s("net.diag.c.ambiguousTitle", "Several connections are active"),
                                   explanation: L.s("net.diag.c.ambiguous", "A VPN or a second connection is active at the same time; the checks used the main route."))
                }
                return Problem(id: "net.diag.slow", severity: .warning, title: L.s("net.diag.c.slowTitle", "Works, but slowly"),
                               explanation: L.s("net.diag.c.slow", "Everything answers, but {0} is slow ({1}).", warn.title, warn.detail ?? ""))
            }
            return nil
        }
        let id = "net.diag.\(failed.id)"
        switch failed.id {
        case "interface":
            return Problem(id: id, severity: .critical, title: L.s("net.diag.c.interfaceTitle", "Network interface down"),
                           explanation: L.s("net.diag.c.interface", "No active network interface — the cable is unplugged or Wi-Fi is off."),
                           actionTitle: L.s("net.action.networkSettings", "Network Settings"), action: .url(SettingsPane.network))
        case "ipv4":
            return Problem(id: id, severity: .critical, title: L.s("net.diag.c.ipv4Title", "No IP address"),
                           explanation: L.s("net.diag.c.ipv4", "The network interface is connected but has no IP address — likely a DHCP problem, try reconnecting or renewing the lease."),
                           actionTitle: L.s("net.tab.fixes", "Quick fixes"), action: .page("network", target: "fixes"))
        case "gateway":
            return Problem(id: id, severity: .critical, title: L.s("net.diag.c.gatewayTitle", "No router address"),
                           explanation: L.s("net.diag.c.gateway", "Could not detect a router (default gateway). Check your network connection, or renew the DHCP lease."),
                           actionTitle: L.s("net.tab.fixes", "Quick fixes"), action: .page("network", target: "fixes"))
        case "router":
            return Problem(id: id, severity: .critical, title: L.s("net.diag.c.routerTitle", "Router unreachable — local problem"),
                           explanation: L.s("net.diag.c.router", "Your router isn't responding — restart the router, or check the cable / Wi-Fi signal."))
        case "internet":
            return Problem(id: id, severity: .critical, title: L.s("net.diag.c.internetTitle", "Internet provider problem"),
                           explanation: L.s("net.diag.c.internet", "The router responds, but nothing beyond it — likely a problem at the provider or with the router's internet connection."))
        case "dns":
            return Problem(id: id, severity: .critical, title: L.s("net.diag.c.dnsTitle", "DNS not resolving (internet OK)"),
                           explanation: L.s("net.diag.c.dns", "The internet works, but names are not resolved — try Flush DNS, or another DNS server such as 1.1.1.1."),
                           actionTitle: L.s("net.tab.fixes", "Quick fixes"), action: .page("network", target: "fixes"))
        default:
            let captive = failed.detail?.contains("captive") == true || failed.detail == L.s("net.diag.d.captive", "A sign-in page (captive portal) intercepts web requests")
            return Problem(id: id, severity: .warning, title: captive ? L.s("net.diag.c.captiveTitle", "Sign-in page required") : L.s("net.diag.c.webTitle", "Web blocked although ping works"),
                           explanation: captive ? L.s("net.diag.c.captive", "This network shows a sign-in page (hotel, airport, café). Open a browser and sign in.")
                                                : L.s("net.diag.c.web", "Ping works everywhere, but a real web request failed — possibly a firewall, proxy or sign-in page."))
        }
    }

    /// Short summary used in the outage log and notifications.
    static func shortSummary(_ steps: [DiagnosisStep]) -> String {
        conclusion(steps)?.title ?? L.s("net.diag.c.noProblem", "No problem detected")
    }
}

/// Store of the Diagnose tab (survives navigation).
final class DiagnosisStore: ObservableObject {
    static let shared = DiagnosisStore()
    @Published private(set) var steps: [DiagnosisStep] = []
    @Published private(set) var running = false
    @Published private(set) var finishedAt: Date?
    private var task: Task<Void, Never>?

    var conclusion: Problem? { Diagnosis.conclusion(steps) }

    @MainActor func start() {
        task?.cancel()
        steps = Diagnosis.order.map { DiagnosisStep(id: $0, title: Diagnosis.title($0), state: .pending, explanation: Diagnosis.explanation($0)) }
        running = true
        task = Task { @MainActor in
            for await s in Diagnosis.run() {
                if let i = steps.firstIndex(where: { $0.id == s.id }) { steps[i] = s }
            }
            running = false
            finishedAt = Date()
        }
    }

    @MainActor func stop() { task?.cancel(); running = false }

    /// Runs the whole diagnosis once and returns the final steps (used by the ping monitor on outages).
    static func runOnce() async -> [DiagnosisStep] {
        var all: [DiagnosisStep] = []
        for await s in Diagnosis.run() { all.append(s) }
        return Diagnosis.latest(all)
    }
}

/// Diagnose tab.
struct DiagnoseTool: View {
    @ObservedObject var store = DiagnosisStore.shared
    @ObservedObject var router = AppRouter.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ToolIntro(title: L.s("net.diag.title", "Network diagnostics"),
                      text: L.s("net.diag.subtitle", "Find out where a connection problem is — router, provider, DNS, or the site itself")) {
                if store.running {
                    Button(L.s("core.stop", "Stop")) { store.stop() }
                } else {
                    Button(store.steps.isEmpty ? L.s("net.diag.run", "Run diagnosis") : L.s("net.diag.again", "Run again")) { store.start() }
                        .buttonStyle(.borderedProminent)
                }
            }
            if store.steps.isEmpty {
                StateView(.empty(L.s("net.diag.idle", "Checks this Mac's way to the internet step by step: interface, address, router, internet, DNS and the web.")))
            } else {
                if !store.running {
                    if let p = store.conclusion { ProblemList([p], allGoodText: "") }
                    else { VerdictLine(severity: .ok, text: L.s("net.diag.c.allOk", "No problem detected right now — router, internet, DNS and web access all respond normally.")) }
                }
                SectionCard(L.s("net.diag.checks", "Checks"), subtitle: L.s("net.diag.checksSub", "From this Mac to the internet, step by step")) {
                    VStack(spacing: 0) {
                        ForEach(store.steps) { s in
                            HStack(alignment: .top, spacing: 10) {
                                StepIcon(state: s.state).frame(width: 18)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(s.title).fontWeight(.medium)
                                    if let e = s.explanation { Text(e).font(.caption).foregroundStyle(.secondary) }
                                }
                                Spacer()
                                VStack(alignment: .trailing, spacing: 2) {
                                    if let d = s.detail { Text(d).font(.caption).foregroundStyle(s.state == .skipped ? .secondary : .primary).multilineTextAlignment(.trailing) }
                                    if (s.id == "router" || s.id == "internet"), let d = s.detail, let host = d.split(separator: " ").first, s.state != .skipped {
                                        Button(L.s("net.diag.monitor", "Monitor →")) { NetworkStore.shared.open(.ping, target: String(host)) }
                                            .buttonStyle(.accentLink).font(.caption)
                                    }
                                }
                            }
                            .padding(.vertical, 7)
                            Divider()
                        }
                    }
                }
            }
        }
        .onChange(of: router.cancelToken) { store.stop() }
    }
}

struct StepIcon: View {
    let state: StepState
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let p = Palette.current(scheme)
        switch state {
        case .pending: Image(systemName: "circle").foregroundStyle(.secondary)
        case .running: ProgressView().controlSize(.small)
        case .ok: Image(systemName: "checkmark.circle.fill").foregroundStyle(p.ok)
        case .warning: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(p.warning)
        case .failed: Image(systemName: "xmark.circle.fill").foregroundStyle(p.critical)
        case .skipped: Image(systemName: "minus.circle").foregroundStyle(.secondary)
        }
    }
}
