# Implementation schema: network

Target `NetworkFeature` (sources `Sources/NetworkFeature/`), tests `NetworkFeatureTests` (`Tests/NetworkFeatureTests/`).

Read `docs/schemas/README.md` (rules for every module) and `docs/CORE_API.md` (shared core API) first.
You edit only this module's two directories. The core and the app target are frozen: if you need a core
change, add the helper inside this module instead.

## Summary

Network page and tools: connection path, traffic chart, interfaces, public IP, per-app usage and connections, app block/unblock, alerts, step-by-step diagnosis, ping monitor, traceroute with map, DNS lookup/test, port scanner, LAN scanner, LAN and internet speed tests, Wi-Fi live/saved/channel analysis, firewall viewer, quick fixes.

## Scope: inventory features owned by this module

Every feature below must be implemented, mapped as described, or shown with its "not applicable"
explanation. The full text of each feature (Windows behaviour, macOS mapping, APIs, privileges, notes) is in
"Feature details" at the end of this file; the IDs match `docs/PLAN.md`.

| ID | Feature | Feasibility |
|---|---|---|
| NET-01 | Network page shell: header buttons + tool tab bar | full |
| NET-02 | Overview: connection path (This PC -> Adapter -> Router -> DNS -> Internet) | full |
| NET-03 | Overview: traffic chart (download/upload, selectable window, peak) | full |
| NET-04 | Overview: adapters table | full |
| NET-05 | Overview: Public IP card (ipwho.is with ipapi.co fallback) | full |
| NET-06 | Overview: 'Active connections' top-apps card | full |
| NET-07 | Apps tool: per-app network usage, connections, grouping, export | partial |
| NET-08 | Apps tool: per-app Block / Unblock (firewall) | analog |
| NET-09 | App network detail window | partial |
| NET-10 | Network alerts (new app online, MB/minute threshold, Feodo Tracker blocklist) | full |
| NET-11 | Network diagnosis (step-by-step checks + automatic diagnosis on outages) | full |
| NET-12 | Ping monitor (continuous latency chart, loss, uptime, outage log, background tracking) | full |
| NET-13 | Traceroute (roles, owners, delay chart, world map) | full |
| NET-14 | DNS lookup / DNS test | full |
| NET-15 | Port scanner (with plain-language meaning and risk) | full |
| NET-16 | LAN scanner (devices on the local network) | full |
| NET-17 | LAN speed test (gateway latency + TCP throughput between two machines) | full |
| NET-18 | Internet speed test (download, upload, ping, jitter) | full |
| NET-19 | Wi-Fi: Live tab (current connection, signal history, nearby networks, router identity) | full |
| NET-20 | Wi-Fi: Saved networks with passwords + CSV export | partial |
| NET-21 | Wi-Fi: Channel analysis (all access points, interference, recommendations) | full |
| NET-22 | Firewall rules viewer + allow/block toggle | analog |
| NET-23 | Quick fixes (Flush DNS, Release / renew IP, Winsock reset, MTU test) | analog |
| NET-24 | Network settings, notifications and cross-page hooks | full |

## Entry points (already scaffolded, keep the names)

- `NetworkModule.descriptor` (id `network`), page `NetworkPage` (`PageID.network`), window
  `network-app-detail` (value = app identifier).
- Localization key prefix: `net.`

## Files to create (inside `Sources/NetworkFeature/`)

| File | Content |
|---|---|
| `NetworkModule.swift` | Descriptor, health checks, report sections, diagnostics, `onLaunch` (background ping tracking and alerts when enabled, reverters), `onTerminate`. |
| `Page/NetworkPage.swift` | Header buttons + tool tab bar; deep-link targets `overview`, `apps`, `diagnose`, `ping`, `trace`, `dns`, `ports`, `lan`, `speed`, `wifi`, `firewall`, `fixes`. |
| `Overview/ConnectionPath.swift`, `Overview/TrafficChart.swift`, `Overview/InterfacesTable.swift`, `Overview/PublicIPCard.swift`, `Overview/TopAppsCard.swift` | Overview cards. |
| `Sources/InterfaceCollector.swift` | Interfaces: `getifaddrs`, `SCNetworkInterface`, `SCDynamicStore`, `networksetup -listallhardwareports`, media/link speed. |
| `Sources/NettopParser.swift`, `Sources/AppUsageStore.swift` | Per-app bytes and connections from `/usr/bin/nettop -P -L 1 -x -J bytes_in,bytes_out` and `-n -L 1` (CSV), grouped by app. |
| `Sources/ConnectionsParser.swift` | `lsof -nP -i` / `netstat -anv` parsers for the per-app connection list. |
| `Apps/AppsTool.swift`, `Apps/AppDetailWindow.swift`, `Apps/AppBlock.swift` | Usage table, detail window, block/unblock. |
| `Alerts/NetworkAlerts.swift`, `Alerts/Blocklist.swift` | New app online, MB/minute threshold, Feodo Tracker blocklist (downloaded only when the user enables it). |
| `Diagnose/Diagnosis.swift` | Step-by-step checks and automatic diagnosis on outages. |
| `Ping/PingMonitor.swift`, `Ping/PingParser.swift`, `Ping/PingTool.swift` | Continuous latency, loss, uptime, outage log, background tracking. |
| `Trace/Traceroute.swift`, `Trace/TraceParser.swift`, `Trace/WorldMap.swift` | Hops with roles and owners, delay chart, map (bundled simplified outline drawn in `Canvas`; no map tiles). |
| `DNS/DNSLookup.swift`, `DNS/DNSTest.swift` | Lookup of record types and resolver comparison. |
| `Ports/PortScanner.swift`, `Ports/PortKnowledge.swift` | TCP connect scan with plain-language meaning and risk. |
| `LAN/LANScanner.swift`, `LAN/OUI.swift` | Devices on the local network (ARP table, Bonjour, reverse DNS, vendor prefix table subset). |
| `Speed/LANSpeedTest.swift`, `Speed/InternetSpeedTest.swift` | Gateway latency + TCP throughput between two machines; download/upload/ping/jitter. |
| `WiFi/WiFiLive.swift`, `WiFi/WiFiSaved.swift`, `WiFi/ChannelAnalysis.swift` | CoreWLAN live data, saved networks, channel analysis. |
| `Firewall/FirewallView.swift`, `Firewall/SocketFilter.swift` | Application firewall state and app rules. |
| `Fixes/QuickFixes.swift` | Flush DNS, renew DHCP, reset network settings analog, MTU test. |

## Types and signatures

```swift
struct InterfaceInfo: Identifiable, Codable, Equatable { var id: String /* en0 */; var displayName: String; var kind: InterfaceKind; var isUp: Bool; var isPrimary: Bool; var ipv4: [String]; var ipv6: [String]; var mac: String?; var router: String?; var dns: [String]; var linkSpeedMbps: Double?; var mtu: Int? }
enum NettopParser {                                    // pure
    static func parseProcesses(_ csv: String) -> [AppTraffic]              // name.pid, bytes_in, bytes_out
    static func parseConnections(_ csv: String) -> [AppConnection]
    static func rates(previous: [AppTraffic], current: [AppTraffic], dt: TimeInterval) -> [AppRate]
}
enum PingParser {                                      // pure
    static func reply(_ line: String) -> PingReply?                        // time=, timeout, unreachable
    static func summary(_ text: String) -> PingSummary?
}
final class PingMonitor: ObservableObject {
    static let shared: PingMonitor
    @Published private(set) var samples: RingBuffer<PingSample>
    @Published private(set) var outages: [Outage]
    @Published private(set) var running: Bool
    func start(host: String); func stop()
    static func stats(_ samples: [PingSample]) -> PingStats                // pure: avg, min, max, jitter, loss %, uptime %
    static func outages(_ samples: [PingSample], minLost: Int) -> [Outage] // pure
}
enum TraceParser { static func hop(_ line: String) -> TraceHop? }           // `traceroute -n -q 3 -w 2`
enum HopRole { static func classify(index: Int, address: String, gateway: String?) -> HopRoleKind }   // pure: yourRouter, provider, backbone, destination, private
enum PortKnowledge { static func describe(port: Int) -> PortInfo? }         // name, meaning, risk Severity
final class PortScanner { func scan(host: String, ports: [Int], concurrency: Int = 64, timeout: TimeInterval = 1) -> AsyncStream<PortResult> }
enum ARPParser { static func parse(_ text: String) -> [ARPEntry] }          // `arp -an`
enum ChannelAnalysis {                                  // pure
    static func congestion(_ networks: [SeenNetwork], band: WiFiBand) -> [Int: Double]
    static func recommend(_ networks: [SeenNetwork], current: SeenNetwork?) -> [ChannelAdvice]
    static func signalBars(rssi: Int) -> Int                                 // 0...4
    static func quality(rssi: Int, noise: Int?) -> Severity
}
enum SpeedMath { static func mbps(bytes: Int, seconds: Double) -> Double; static func jitter(_ pings: [Double]) -> Double }
struct DiagnosisStep: Identifiable, Equatable { var id: String; var title: String; var state: StepState; var explanation: String?; var fix: JumpAction? }
enum Diagnosis { static func run() -> AsyncStream<DiagnosisStep>; static func conclusion(_ steps: [DiagnosisStep]) -> Problem? }
```

## Data sources (summary; details per feature below)

- Rates and totals: `SensorHub` (`netDownBps`, `netUpBps`) for the page chart; per interface from `getifaddrs`
  `if_data`.
- Reachability and path changes: `NWPathMonitor`. Gateway/DNS: `SCDynamicStore`. Public IP: HTTPS GET to
  `https://ipwho.is/` with fallback `https://ipapi.co/json/` — only when the card is visible or the user asks;
  cached 10 minutes; a "Hide" option.
- Tools: `/sbin/ping`, `/usr/sbin/traceroute`, `/usr/bin/dig` or `dnssd`/`CFHost`/`DNSServiceQueryRecord`,
  `Network.framework` `NWConnection` for port scan, speed tests and the LAN speed listener (Bonjour service
  `_maccheckup-speed._tcp`, declared in Info.plist), `/usr/sbin/arp -an`, `NetServiceBrowser`/`NWBrowser`.
- Internet speed test: HTTPS download/upload against a public speed endpoint (Cloudflare
  `https://speed.cloudflare.com/__down?bytes=N` and `__up`); started only by the user; shows the data volume
  used.
- Wi-Fi: CoreWLAN (`CWWiFiClient`, `scanForNetworks`, `rssiValue`, `noiseMeasurement`, `transmitRate`,
  `wlanChannel`, security). SSID/BSSID need Location permission on macOS 14+: request with
  `CLLocationManager.requestWhenInUseAuthorization()` only when the user opens the Wi-Fi tool, and work without
  names when it is denied ("Network names are hidden until Location access is allowed", button to
  `SettingsPane.locationServices`). Saved networks: `networksetup -listpreferredwirelessnetworks <if>`;
  a password is read only on an explicit per-network click through
  `/usr/bin/security find-generic-password -D "AirPort network password" -a <ssid> -w` (macOS shows its own
  keychain prompt); passwords are never stored, logged or exported unless the user ticks "include passwords"
  in the CSV export dialog.
- Firewall: `/usr/libexec/ApplicationFirewall/socketfilterfw --getglobalstate --getblockall --getstealthmode
  --listapps`; changes (`--setglobalstate`, `--add`, `--blockapp`, `--unblockapp`) need admin. This is the
  analog of Windows Firewall rules: macOS's application firewall filters **incoming** connections only; say so.
  Per-app Block in the Apps tool maps to `--blockapp` (incoming) and the page explains that blocking outgoing
  traffic needs a third-party content filter. Journal kind `network.firewall`.
- Quick fixes: flush DNS (`dscacheutil -flushcache` + admin `killall -HUP mDNSResponder`), renew DHCP
  (`ipconfig set <if> DHCP`, admin), Wi-Fi off/on (`networksetup -setairportpower`), MTU test (`ping -D -s`
  binary search), "Winsock reset" analog = remove and re-add the network service is destructive, so instead
  offer "Open Network settings" with instructions; no silent reset.

## UI screens and states

- Overview (path diagram with a status dot per step, traffic chart with window and peak, interfaces table,
  public IP card, top apps) and one tab per tool. Each tool: idle with a one-line explanation, running with
  live results and Stop, finished with a plain conclusion, error.
- States: not connected (path shows where it breaks, tools that need network are disabled with the reason),
  no Wi-Fi hardware (Wi-Fi tool says so), Location denied, Local Network permission denied (LAN tools explain
  and link to `SettingsPane.localNetwork`), `nettop` unavailable (Apps tool falls back to connection list only).

## User actions

| Action | Confirm | Revert |
|---|---|---|
| Run ping/trace/DNS/ports/LAN scan/speed test | Port and LAN scans state "only scan networks you own or administer" | Stop any time |
| Block / unblock app, firewall on/off | Yes (admin) | Journal; Undo |
| Quick fixes | Yes with what happens (brief disconnect) | DNS flush and DHCP renew are transient; logged in `ActivityLog` |
| Show Wi-Fi password | Explicit click; system keychain prompt | n/a |
| Enable alerts / blocklist / background ping | Switches in the page header settings sheet (stored under `network.*` module settings and `settings.pingBackgroundTracking`) | Toggle |

## Module contributions

- Health checks (group `system`/`security`): "Internet connection", "DNS answers", "Wi-Fi signal" (when on
  Wi-Fi), "Firewall" is covered by dashboard-health (do not duplicate), "Open sharing services" (listening
  ports from `lsof -nP -iTCP -sTCP:LISTEN` mapped through `PortKnowledge`).
- Notifications: `internetLost`, `pingLost`, `networkAlert`. Badge on the network page during an outage.
- Report sections: interfaces, connection path result, Wi-Fi link, last speed test. Diagnostics:
  `network-interfaces.json`, `ping-outages.json`, `wifi-scan.json` (no SSIDs when redact is on).

## Unit tests

`NettopParser`, `ConnectionsParser`, `PingParser`, `TraceParser`, `ARPParser`, `dig` output parser,
`socketfilterfw --listapps` parser, `networksetup` parsers, `PingMonitor.stats/outages`, `HopRole`,
`PortKnowledge` coverage of the common-ports list, `ChannelAnalysis` (overlap on 2.4 GHz, recommendation,
bars), `SpeedMath`, gateway/DNS collapse, alert rules (new app, threshold with cooldown), blocklist matching,
MTU binary search with a fake prober, diagnosis conclusion table, CSV export escaping (`ReportExporter.csvLine`).

## Acceptance criteria

- Every tool works unprivileged; admin is asked only for firewall changes and the two fixes that need it.
- No network request leaves the Mac until the user opens the feature that needs it; each external endpoint is
  named in the UI.
- Outages are detected, logged with start/duration, and trigger the automatic diagnosis once.

## Feature details (complete inventory text)

"SMD Win behaviour" describes the Windows original (file names refer to the SMD Win source and are for
orientation only). "macOS mapping" is what to build. Where the mapping and the sections above disagree,
the sections above win (they account for the frozen core and the module split).

### NET-01 Network page shell: header buttons + tool tab bar

Feasibility: **full**

**SMD Win behaviour**

Page title 'Network' / 'Connection · traffic · adapters · tools'. Header buttons: 'Network Settings' (opens Windows network settings), 'Adapters' (adapter control panel), 'Router Admin' (opens the gateway IP in the default browser; dialog 'NoGateway' if none). Below: a segmented tab bar: Overview, Speed test, Ping, Traceroute, DNS, Ports, LAN, Wi-Fi, Firewall, Apps, Quick fixes (+ hidden keys Diagnose and LanSpeed reachable from buttons). Tool pages are created lazily on first open and kept alive, so a running test continues when the tab changes; ShowNetTool(key,target) lets other pages deep-link (e.g. Ping with a target). Sources: /Users/raduiamandi/Projects/smdwin/views/Pages/NetworkPage.xaml, views/MainWindow.NetTools.cs, views/MainWindow.Network.cs (OpenRouterPage_Click), views/Net/NetToolPage.cs, views/Net/NetWindowBase.cs.

**macOS mapping**

SwiftUI NetworkView with a segmented Picker/tab strip with the same 11 tabs + Diagnose and LAN speed sub-routes. Each tool is an @Observable view-model owned by a NetworkStore so tests keep running when switching tabs. Header buttons: 'Network Settings' -> System Settings > Network; 'Wi-Fi Settings' replaces 'Adapters'; 'Router Admin' opens http://<gateway>. Router deep-link API: NetworkStore.open(tool:, target:).

**APIs and commands**

NSWorkspace.shared.open(URL(string:"x-apple.systempreferences:com.apple.Network-Settings.extension")), "x-apple.systempreferences:com.apple.wifi-settings-extension"; default gateway from SCDynamicStoreCopyValue("State:/Network/Global/IPv4")["Router"] (SystemConfiguration) or sysctl NET_RT_FLAGS route dump; NSWorkspace.open(http://gw).

**Privileges**

none

**Notes**

Deep-link URL schemes for System Settings panes are undocumented and have changed between releases; fall back to opening System Settings.app.

### NET-02 Overview: connection path (This PC -> Adapter -> Router -> DNS -> Internet)

Feasibility: **full**

**SMD Win behaviour**

5-node chain with coloured rings and links, re-checked about every 10 s ('Each step is checked every 10 seconds'). Node 0 this PC, 1 active adapter (name/SSID), 2 router (ping gateway), 3 DNS (resolve time), 4 internet (ping 8.8.8.8); steps 2-4 run in parallel. Under each node the measured address and ms. Ping value = 4 pings, first ignored (Wi-Fi wake), median of the rest; early exit when nothing answers. Verdict = first failing step, in one plain sentence: 'Not connected', 'Router not answering' (with no-gateway variant suggesting Release/renew IP), 'No internet', 'Names don't resolve' (suggest Flush DNS / 1.1.1.1), 'Ping blocked' (warn), slow-router / weak Wi-Fi signal / slow-internet warnings, or 'Everything works — Router x ms · DNS y ms · internet z ms'. Clicking a node: adapter -> Wi-Fi tab, router/DNS/internet -> Ping tool pre-targeted. Source: views/MainWindow.NetChain.cs, views/MainWindow.NetTools.cs (LinkChainNodes).

**macOS mapping**

Same 5-node chain ('This Mac -> Interface -> Router -> DNS -> Internet') with identical verdict logic and texts, timer every 10 s while the page is visible. Weak Wi-Fi from CoreWLAN RSSI (< -70 dBm). Node taps deep-link to Wi-Fi / Ping.

**APIs and commands**

Primary interface + router: SCDynamicStore keys State:/Network/Global/IPv4 (PrimaryInterface, Router) and State:/Network/Global/DNS (ServerAddresses); NWPathMonitor for up/down + interface type. ICMP echo without root: socket(AF_INET, SOCK_DGRAM, IPPROTO_ICMP) + sendto/recvfrom (supported on macOS), own monotonic clock for RTT. DNS timing: getaddrinfo / CFHost / DNSServiceGetAddrInfo timed with ContinuousClock. RSSI: CWWiFiClient.shared().interface()?.rssiValue().

**Privileges**

none

**Notes**

On macOS 15+ pinging the LAN gateway from a bundled app triggers the Local Network privacy prompt (NSLocalNetworkUsageDescription needed in Info.plist); if denied, show the router step as 'permission needed' rather than failed.

### NET-03 Overview: traffic chart (download/upload, selectable window, peak)

Feasibility: **full**

**SMD Win behaviour**

Card 'Traffic — All adapters · last 5 minutes' with download (accent) and upload (grey) lines, big Download / Upload current values with auto units, and 'Peak (window)'. History is kept in the background (NetworkTrafficSampler: max 1 sample/s, 60-minute history, exponential smoothing ~3 s) so the chart is filled when the page opens. Right-click on the chart picks 5/10/30/60 min (saved in settings); long windows bucket points keeping peaks. Y-axis uses a 'nice' max with a 500 KB/s floor. IPv4+IPv6 counters; virtual/tunnel adapters (Hyper-V, VMware, VPN) excluded from the total; counter rollback treated as zero delta; adapter list refreshed on address change and after resume from sleep. Chart height adapts to free page space (110-420 px). Refresh rate from Settings (1-10 s). Sources: Services/NetworkTrafficSampler.cs, Services/NetworkTrafficService.cs, views/MainWindow.NetChain.cs (traffic section), views/MainWindow.Network.cs, Services/ChartScale.cs.

**macOS mapping**

Same card with a Swift Charts line/area chart, context menu for 5/10/30/60 min, peak label, same smoothing and 60-min ring buffer in a background TrafficSampler actor shared with Dashboard/menu bar. Exclude lo0, utun*, awdl0, llw0, anpi*, ap*, bridge*, vmnet*, gif/stf from the physical total.

**APIs and commands**

sysctl({CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0}) -> if_msghdr2.ifm_data.ifi_ibytes/ifi_obytes (64-bit counters; getifaddrs if_data is 32-bit and wraps). Interface change: NWPathMonitor / SCDynamicStore notification on State:/Network/Interface. Wake: NSWorkspace.didWakeNotification. Swift Charts.

**Privileges**

none

### NET-04 Overview: adapters table

Feasibility: **full**

**SMD Win behaviour**

Card 'Adapters — N found · M in use' with columns Adapter (name + subline: type, MAC, SSID/band/signal for Wi-Fi), State ('In use' when it has a gateway, 'Up', 'Cable unplugged' for Ethernet, 'Disconnected'), IP (IPv4), Speed (link speed; for Wi-Fi real Rx/Tx rate from WLAN API). Tooltip with IPv6, gateway, DNS, DHCP, totals received/sent since boot, live per-adapter up/down. Includes offline adapters, Bluetooth and mobile-broadband (SIM) adapters. Heavy reads (IPv6, totals, Wi-Fi) are done in background to avoid UI stalls. Sources: views/MainWindow.Network.cs (AdapterCardVm, LoadNetworkAsync), Services/NetworkService.cs (GetAdaptersAsync), Services/NetworkReader.cs, Models/DiagModels.cs.

**macOS mapping**

'Interfaces' card listing network services/hardware ports: Wi-Fi (en0), Ethernet / USB / Thunderbolt Ethernet adapters, Thunderbolt Bridge, iPhone USB tethering, VPN (utun) marked as virtual. Same columns and state words ('In use', 'Up', 'Cable unplugged', 'Disconnected'); details popover with IPv6, router, DNS, DHCP/manual, MAC, MTU, totals since boot, live rates.

**APIs and commands**

SCNetworkInterfaceCopyAll / SCNetworkServiceCopyAll + SCNetworkInterfaceGetLocalizedDisplayName, GetBSDName, GetHardwareAddressString, GetInterfaceType; getifaddrs for IPv4/IPv6 + flags (IFF_UP/IFF_RUNNING); SCDynamicStore State:/Network/Service/<id>/IPv4, /DHCP, /DNS; link speed/media: ioctl(SIOCGIFMEDIA) or `ifconfig <if>` media line / IORegistry IOEthernetInterface -> IONetworkController 'IOLinkSpeed'; Wi-Fi rate: CWInterface.transmitRate(); counters from NET_RT_IFLIST2.

**Privileges**

none

**Notes**

No Bluetooth PAN adapter state via service check as on Windows; simply list what SystemConfiguration reports.

### NET-05 Overview: Public IP card (ipwho.is with ipapi.co fallback)

Feasibility: **full**

**SMD Win behaviour**

Loaded once automatically when the Network page is first shown. Shows Public IP with Copy and Retry buttons, Provider (ISP), Location (city, region, country), plus ASN, timezone, IPv6 (when available), status 'Last updated: HH:mm:ss' with '(fallback source)' when ipapi.co was used. Primary https://ipwho.is/?fields=..., fallback https://ipapi.co/json/. Tolerant JSON reading (JsonStr never throws; timezone may be an object). On double failure: 'PublicIpUnavailable' text and logging. A VPN/Proxy badge exists but is always hidden because the free tiers don't offer detection (explicitly 'more honest than a false negative'). Source: views/MainWindow.PublicIp.cs.

**macOS mapping**

Identical card and providers, same fallback chain, copy to NSPasteboard, Retry, last-updated status. Only fetched when the Network page opens (no background calls). As a truthful local addition, show 'VPN active' when the primary interface is a utun/ipsec interface (local fact, not provider-based).

**APIs and commands**

URLSession (ephemeral configuration, short timeout) + JSONSerialization with tolerant accessors; NSPasteboard.general; local VPN hint: SCDynamicStore State:/Network/Global/IPv4 PrimaryInterface hasPrefix utun/ipsec/ppp, or `scutil --nc list`.

**Privileges**

none

**Notes**

Document in README privacy table exactly as SMD Win does (ipwho.is then ipapi.co, on opening the Network page).

### NET-06 Overview: 'Active connections' top-apps card

Feasibility: **full**

**SMD Win behaviour**

Card 'Active connections — {N} apps · {M} connections', refreshed at most every 6 s. Top 7 processes by number of ESTABLISHED connections, each row: letter tile, process name (warning colour + dot 'Unsigned program or unusual location' when risk-flagged), busiest destination, connection count. Column captions 'Application · busiest destination' / 'Connections'. Empty text 'No application is connected to the network right now.' 'All apps ->' link and row click open the Apps tool. Source: views/MainWindow.NetTools.cs (RefreshTopApps, BuildTopAppsCard), views/MainWindow.Network.cs (GetNetConnections).

**macOS mapping**

Same card using app icons (NSWorkspace icon for the bundle) instead of letter tiles; risk dot when the binary is unsigned / ad-hoc signed from an unusual location (Downloads, /tmp, AppTranslocation).

**APIs and commands**

Connections per process: private NetworkStatistics.framework (NStatManagerCreate / NStatManagerQueryAllSources, same source as nettop) or parse `/usr/bin/nettop -P -L 1 -x -n` / `netstat -anv -p tcp` (pid column); own-user detail via libproc proc_pidinfo(PROC_PIDLISTFDS) + proc_pidfdinfo(PROC_PIDFDSOCKETINFO). Path: proc_pidpath. Signature: SecStaticCodeCreateWithPath + SecStaticCodeCheckValidityWithErrors / SecCodeCopySigningInformation. Icon: NSRunningApplication(processIdentifier:).icon / NSWorkspace.shared.icon(forFile:).

**Privileges**

none (nettop/NetworkStatistics and netstat work unprivileged for all processes; libproc socket details only for same-user processes)

### NET-07 Apps tool: per-app network usage, connections, grouping, export

Feasibility: **partial**

**SMD Win behaviour**

'Network Apps' table refreshed every 2 s only while visible: category art, Process, Location (country, offline GeoIP), 'Now down/up' rate, Total, Conns, Remote (busiest remote, tooltip with all endpoints), 'Site / service' (hostname from DNS answers seen by ETW + service name from port via NetPortServices, e.g. 'Web (HTTPS)', 'Calls (STUN/TURN)'), State, risk column (shown only if some program is flagged: unsigned and/or running from Temp/Downloads; explicitly 'not malware detection'), Firewall column with Block/Unblock button. Header: search box, 'Listening only' toggle, 'Group by program' toggle (sums all processes with same exe; '+N' for extra remotes), Refresh, Export (CSV 'Network-Apps_yyyy-MM-dd_HHmm.csv' with Program,PID,Path,Protocol,rates,totals,connections,state,remote,site,country), Alerts menu. Data source: ETW real-time session Microsoft-Windows-Kernel-Network + DNS-Client (TCP+UDP, IPv4+IPv6, per-PID bytes, 5-min per-process history, remotes capped at 400), started on demand and stopped after 3 idle minutes; fallback to TCP EStats counters with an honest status line ('Traffic from the TCP connection counters only (UDP and IPv6 not counted)'). Short-lived processes shown as 'ended'. Loopback-only traffic skipped. Double-click opens the detail window. Sources: views/Net/NetAppsPage.cs, Services/EtwNetMonitor.cs, Services/TcpEStatsService.cs, Services/NetPortServices.cs, Services/GeoIpService.cs, views/MainWindow.Network.cs (GetNetConnections), Services/AppCategoryArt.cs.

**macOS mapping**

Same table and toolbar. Per-process byte counters (TCP+UDP, v4+v6) and per-flow remotes from the NetworkStatistics source that powers nettop; sampler runs once per second only while the Apps tab, the top-apps card or an alert needs it (stop after 3 idle minutes). Group by app bundle (helpers folded into their parent .app). Site names: reverse DNS (shown in brackets) plus forward-name cache from the app's own lookups; port->service table ported with macOS additions (AirPlay 7000/5000, mDNS 5353, Apple push 5223, ARD 3283). Country via the bundled DB-IP table. CSV export via NSSavePanel. Status line states the data source honestly.

**APIs and commands**

Preferred: private /System/Library/PrivateFrameworks/NetworkStatistics.framework (NStatManagerCreate, NStatManagerAddAllTCP/UDP, NStatSourceSetDescriptionBlock/CountsBlock) loaded with dlopen; fallback: Process `/usr/bin/nettop -P -x -L 0 -s 1 -J bytes_in,bytes_out` (per process) and `nettop -x -n -L 1` (per flow) parsed as CSV. Listening sockets: `netstat -anv -p tcp` / `lsof -nP -iTCP -sTCP:LISTEN`. proc_pidpath, proc_name; reverse DNS getnameinfo; SecStaticCode for signature; NSSavePanel.

**Privileges**

none for reading (nettop/NetworkStatistics unprivileged).

**Notes**

No unprivileged equivalent of the ETW DNS-Client provider, so 'site name actually asked for' is not available system-wide; reverse DNS is weaker (CDN names). Private framework API may change between macOS versions, hence the nettop fallback.

### NET-08 Apps tool: per-app Block / Unblock (firewall)

Feasibility: **analog**

**SMD Win behaviour**

Each row has a Block/Unblock button that creates/removes an OUTBOUND block rule in Windows Firewall for the executable path (rule name includes a hash of the full path so equal exe names don't collide; legacy names cleaned up); IsBlocked state read with one in-process enumeration. Source: Services/FirewallService.cs (BlockAppAsync, UnblockAppAsync, IsAppBlocked), views/Net/NetAppsPage.cs (QuickBlock_Click).

**macOS mapping**

macOS's built-in Application Firewall only filters INCOMING connections per app; there is no built-in per-app outbound block. Mac Checkup offers 'Block incoming' / 'Allow incoming' per app through the Application Firewall (confirmed, logged, revertible to the saved original state), and a clear explanation: 'macOS cannot block an app's outgoing connections without a network-filter extension' with pointers (Little Snitch/LuLu-class tools). If the firewall is off, explain that the rule only takes effect when it is on and link to System Settings > Network > Firewall.

**APIs and commands**

/usr/libexec/ApplicationFirewall/socketfilterfw --getglobalstate, --listapps, --add <path>, --blockapp <path>, --unblockapp <path>, --remove <path>; run changes via osascript 'do shell script ... with administrator privileges'. A true outbound block would need a NetworkExtension NEFilterDataProvider system extension (requires Developer ID + network-extension entitlement + provisioning profile; not possible with ad-hoc signing).

**Privileges**

admin-once per change (socketfilterfw writes need root)

**Notes**

Outbound per-app blocking is not-applicable under the ad-hoc-signed constraint; documented as a future SMAppService/system-extension item. pf cannot match by process.

### NET-09 App network detail window

Feasibility: **partial**

**SMD Win behaviour**

Double-click an app: window with live download/upload chart for the last 5 minutes (1 point/s; 'Collecting…' placeholder; tooltip 'Blue: download · grey: upload'), totals 'Since HH:mm:ss: down X · up Y · N addresses', table of every address the program talked to (Site from DNS answers, names in brackets = reverse lookups done a few at a time, Address, Protocol, Service by port, Country, Sent/Received bytes, Last activity), 'Export CSV' ('Network-<app>_date.csv'). If the ETW session could not start: 'Live traffic per address is not available' + reason, and a plain connection-details dialog instead (PID, path or 'not readable (protected process)', connections, state, local/remote, location, traffic or 'not measured'). Source: views/NetAppDetailWindow.cs, views/Net/NetAppsPage.cs (Grid_DoubleClick).

**macOS mapping**

SwiftUI sheet/window with the same chart, totals, per-remote table (reverse-DNS names in brackets, service, country, bytes each way, last activity) and CSV export. When the per-flow source is unavailable fall back to the connection-details summary.

**APIs and commands**

Per-flow counters from NetworkStatistics / `nettop -x -n -p <pid> -L 0 -s 1`; getnameinfo for reverse lookups (throttled, cached); bundled DB-IP country table; Swift Charts; NSSavePanel.

**Privileges**

none

**Notes**

Site names are reverse-DNS only (see Apps tool note).

### NET-10 Network alerts (new app online, MB/minute threshold, Feodo Tracker blocklist)

Feasibility: **full**

**SMD Win behaviour**

All off by default, switched on from the 'Alerts' menu in Network > Apps (button shows 'Alerts · N on'); alerts go to the in-app notification centre (the bell). (1) 'A program uses the internet for the first time' — compared with Data\net-known-apps.txt; first 2 minutes after enabling only learn. (2) 'More than N MB / minute' per program (Off or several presets). (3) 'Contact with known malware control servers' — abuse.ch Feodo Tracker IP list (CC0), downloaded only when switched on and then once a day (cached copy kept if download fails); only the download leaves the PC; alert text advises an antivirus scan. 'Forget the known programs' resets learning. Footer note: while an alert is on, the traffic monitor keeps running in the background (cost stated). Evaluated every 5 s. Separately, tray notifications have network cooldown (5 min) and an 'unusual activity' spike detector (15x a 60 s baseline). Sources: Services/NetAlerts.cs, views/Net/NetAppsPage.cs (ShowAlertsMenu), views/MainWindow.Alerts.cs, Services/NotificationCenter.cs, README.md line 102.

**macOS mapping**

Same three opt-in alerts and menu, same learning window, same daily Feodo list download (https://feodotracker.abuse.ch/downloads/ipblocklist.txt) stored in ~/Library/Application Support/Mac Checkup/. Known-apps list keyed by bundle id / executable path. Alerts go to the in-app notification centre and optionally to macOS notifications. Keeps the per-process sampler alive while any alert is on, with the same disclosure.

**APIs and commands**

NetworkStatistics/nettop sampler (per-process bytes + remotes); URLSession for the blocklist; FileManager Application Support; UNUserNotificationCenter (needs a bundled .app with bundle id) for system banners.

**Privileges**

none

**Notes**

Advice text should say 'check this program' (e.g. with XProtect/your security tool) instead of 'antivirus scan'.

### NET-11 Network diagnosis (step-by-step checks + automatic diagnosis on outages)

Feasibility: **full**

**SMD Win behaviour**

'Network Diagnostics — Find out where a connection problem is — router, ISP, DNS, or the site itself'. Table 'Checks — From this PC to the internet, step by step' with rows: Loopback 127.0.0.1 (adapter/driver), Router (gateway), DNS (google.com), Web (https://google.com), each with a plain explanation, result and OK/fail; later rows are marked 'Skipped — router unreachable / DNS failed first / no active network adapter'. 'Monitor ->' link jumps to Ping monitor for a target. NetworkDiagnosisService runs the layered check (adapter up -> has IPv4 (DHCP) -> gateway detected -> router ping -> internet ping by IP bypassing DNS -> DNS resolve -> real HTTP request) and returns a full Summary and a ShortSummary (e.g. 'Router unreachable — local problem', 'ISP/upstream problem', 'DNS not resolving (internet OK)', 'HTTP blocked despite ping OK' -> firewall/proxy/captive portal, 'No problem detected'). GatewayAmbiguous flag when several gateways are active (VPN, multi-homed) so the UI warns instead of silently picking. Used automatically by the ping monitor to annotate outages. Sources: views/Net/NetDiagnosticsPage.cs, Services/NetworkDiagnosisService.cs.

**macOS mapping**

Same page and layered service with the same texts ('this Mac' instead of 'this PC'; 'interface' instead of 'adapter/driver'). Add captive-portal detection via Apple's probe as part of the HTTP level. Same Skipped logic, ambiguity warning when a utun default route coexists with a physical gateway.

**APIs and commands**

getifaddrs + SCDynamicStore (State:/Network/Global/IPv4, per-service IPv4/DHCP) ; DGRAM ICMP ping; getaddrinfo timing; URLSession HEAD/GET to https://google.com (and optionally http://captive.apple.com/hotspot-detect.html expecting 'Success'); NWPathMonitor path.status / isConstrained.

**Privileges**

none

### NET-12 Ping monitor (continuous latency chart, loss, uptime, outage log, background tracking)

Feasibility: **full**

**SMD Win behaviour**

'Ping Monitor — Real-time latency chart with packet loss tracking'. Host box (default 8.8.8.8, tooltip suggests the router's IP) with a 'back to default' button; Start/Stop (Start while running restarts with the current host; same host keeps history). Time window pills 1m/5m/10m/1h/3h. Options: 'Track in background (even when this window is closed)' (off by default; tied to startup tracking setting) and 'Uptime % counts only sustained outages' (3+ losses in a row). Stat tiles: PING (ms) coloured by state (<30 ok, <100 warn, else crit), AVG, MIN, MAX, JITTER (mean abs diff of consecutive samples), LOSS, Uptime (>=99.5 ok, >=95 warn). Chart 'Latency — Round-trip time of every ping': smoothly sliding line coloured by latency bands (0/30/60/150/250 ms), fixed 300 ms ceiling, gaps + red marks for lost packets, bucketed points (max one per 2 px, stable groups so peaks don't 'breathe'), hover tooltip (time, value or 'avg x · max y', 'n lost', 'No reply'), time labels. Intro start-card before first run ('runs until stopped', 'almost no data used'). Episode log (newest first, max 20): dot (red = in progress), interval, duration and the automatic diagnosis ShortSummary; 'No timeouts recorded this session.' / isolated-loss text. Background loop pings every ~1 s, ignores losses right after wake from sleep, EMA smoothing (alpha 0.3), runs NetworkDiagnosisService on an outage and raises a notification ('PingLostTitle' with diagnosis or 'blip'). Dashboard background ping is stopped while the monitor runs (shared buffer). Sources: views/Net/NetPingMonitorPage.cs, views/MainWindow.Ping.cs, Services/SpeedTestService.cs (ping helper), Services/CircularBuffer.cs.

**macOS mapping**

Same tool: PingMonitor actor with ring buffer (3 h at 1 Hz), same tiles, thresholds, sustained-outage option, episode log with automatic diagnosis, background tracking toggle (continues while the app/menu-bar item runs), wake-from-sleep grace period, notifications. Chart drawn with SwiftUI Canvas (TimelineView for the sliding animation) to keep per-segment colouring and loss marks.

**APIs and commands**

socket(AF_INET/AF_INET6, SOCK_DGRAM, IPPROTO_ICMP/IPPROTO_ICMPV6) echo with identifier/sequence matching and SO_RCVTIMEO (no root needed); DispatchSourceTimer; NSWorkspace.willSleepNotification/didWakeNotification; UNUserNotificationCenter; ProcessInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep) to avoid App Nap throttling while tracking in background.

**Privileges**

none

**Notes**

App Nap can delay 1 s timers when the window is hidden; must opt out while background tracking is on.

### NET-13 Traceroute (roles, owners, delay chart, world map)

Feasibility: **full**

**SMD Win behaviour**

'Traceroute — Trace the network path to a host, hop by hop'. Host/IP box, Trace / Stop. Table 'Route — Every router on the way, in order': hop #, IP, host name (filled in asynchronously by reverse DNS; '*' rows say 'no answer to this test — normal when the next hops answer'), 'What it is' (Your router / Your provider's network (ISP) / Provider's exit to the internet / Internet / Private network on the way / Destination — with well-known names like Google Public DNS, Cloudflare DNS, OpenDNS / No answer), 'Owner · place', Loss, Time (avg, colour-coded). Each hop measured several times with own clock. Status: 'Tracing {host}…', 'Complete — N hops · x ms', 'Stopped after N hops — the host did not answer', 'Stopped.'. Verdict sentence: 'The route is fine/slow. Most of the delay is added at hop N (role, +x ms)' or destination-did-not-answer explanation. 'Delay' chart: time to each hop, biggest climb highlighted in warning colour with '+45 ms', dotted over silent hops. 'Map — Where the route goes (approximate)': Natural Earth outline, auto-zoom, arcs between located hops, hollow dots for approximate (country-centre) places, merged labels '8, 9 · Bucharest'. Offline place sources: private ranges (incl. CGNAT 100.64/10), airport codes in router names (fra -> Frankfurt), bundled DB-IP country table. Button 'Owners and cities (online)': after consent queries ipinfo.io per public hop (max 4 at a time, cached), fills owner (AS number stripped) and city; anycast sanity check (city too far for the RTT -> 'a server near you (the company answers from many cities)'); private hops after the router inherit '{provider} · internal network'. Sources: views/Net/NetTraceroutePage.cs, views/Net/NetRouteVisuals.cs, Services/NetRouteInfo.cs, Services/WorldLand.cs, Services/GeoIpService.cs.

**macOS mapping**

Same tool with identical role classification, verdicts, delay chart, world map (reuse the Natural Earth outline data and the DB-IP binary table converted to app resources) and the opt-in ipinfo.io lookup with the same consent and anycast check.

**APIs and commands**

Unprivileged traceroute: DGRAM ICMP socket with setsockopt(IPPROTO_IP, IP_TTL) per probe, recvfrom returns ICMP Time Exceeded / Echo Reply (match by embedded id/seq); 3 probes per hop, max 30 hops; fallback Process `/usr/sbin/traceroute -I -n -q 3 -w 1 <host>` (setuid binary, works for normal users) parsed line by line. Reverse DNS: getnameinfo. Map: SwiftUI Canvas/Path with equirectangular projection. URLSession for https://ipinfo.io/<ip>/json.

**Privileges**

none

**Notes**

IPv6 traceroute via IPPROTO_ICMPV6 + IPV6_UNICAST_HOPS or /usr/sbin/traceroute6. Add ipinfo.io to the privacy table (only on button press).

### NET-14 DNS lookup / DNS test

Feasibility: **full**

**SMD Win behaviour**

'DNS Lookup — DNS record lookup + ping for any domain or IP'. Host box + Lookup. Three tiles: name, 'RESOLVED IN' (ms), average ping (tooltip 'n of 4 lost'). 'Addresses — Where this name points' card: each A/AAAA address with owner/country ('address in your own network' for private), button 'Owners and cities (online)' (ipinfo.io opt-in). Extra records via a built-in mini DNS client (UDP, EDNS0 4096, TCP retry on truncation): 'Reverse name (PTR)' for IP input, 'Alias of (CNAME)', IPv6 (or 'no IPv6 address — the site works over IPv4 only'), 'Mail servers (MX)' sorted by priority, 'Name servers (NS)', 'E-mail protection' (SPF yes/missing, DMARC yes/missing with plain explanations), 'Text records (TXT)'. 'Map — Where the servers are (approximate)'. 'Ping test — 4 replies, one after another' with proportional bars. 'Your DNS servers — DNS servers compared': the same question asked (twice, best kept) to the system resolvers and three public ones with answer time; conclusions: 'Your DNS server blocks or redirects this name…' (filter/parental control/provider) or '{X} answers N× faster than the DNS server used now.' Status lines 'Resolving…', 'The name could not be resolved.' Read-only: no DNS settings are changed. Sources: views/Net/NetDnsPage.cs, Services/MiniDns.cs, Services/NetRouteInfo.cs.

**macOS mapping**

Same page; port MiniDns to Swift (RFC 1035 query builder/parser with EDNS0 and TCP fallback). System resolvers read from SystemConfiguration, including per-interface/VPN scoped resolvers; note when 'Limit IP Address Tracking'/iCloud Private Relay or an encrypted-DNS profile is active because system lookups may then not use the listed servers.

**APIs and commands**

System resolution timing: getaddrinfo or DNSServiceGetAddrInfo (dnssd). Raw queries to a chosen server: BSD UDP/TCP socket to port 53 (or NWConnection .udp) with hand-built packets; record types A, AAAA, CNAME, MX, NS, TXT, PTR. Resolver list: SCDynamicStoreCopyValue("State:/Network/Global/DNS") + SCDynamicStoreCopyDNSConfiguration-equivalent via `scutil --dns` / dns_configuration_copy() (libsystem private header dnsinfo.h). Ping via DGRAM ICMP. Map as in traceroute.

**Privileges**

none

### NET-15 Port scanner (with plain-language meaning and risk)

Feasibility: **full**

**SMD Win behaviour**

'Port Scanner': host box, from/to ports, Scan/Stop; quick presets 'This PC · common ports', 'Router · common ports', 'Printer / camera', 'Ports 1–1024'. TCP connect scan with a generation counter so a stopped scan can't overwrite a new one; cap 'Max 5 000 ports per scan.' Status 'Scanned x/y — n open', final summary 'Complete — {n} open out of {t}: a risky, b to check, c normal.' or 'no open ports… Nothing answers from outside on these ports.' Table columns: Port, 'Attention' chip (Normal / Check / Risky), 'What it is' (PortKnowledge: e.g. 23 Telnet risky, 445 SMB 'normal at home, dangerous if open to the internet', 3389 Remote Desktop, 554 cameras, printers 515/631/9100, databases; unknown -> 'Not a well-known port…'; >=49152 dynamic), 'Program' (on this PC: which process listens, from the connection table; PID 4 = 'System (Windows)'). Row button 'Turn off…' for ports 7/9/13/17/19 that stops and disables the 'Simple TCP/IP Services' Windows service after a confirmation, then rescans. Intro card with time estimates. Also reachable from LAN scan ('Port Scan' on a device). Sources: views/Net/NetPortScanPage.cs, Services/PortKnowledge.cs, Services/NetPortServices.cs.

**macOS mapping**

Same tool and presets ('This Mac · common ports'). Port knowledge table extended for macOS: 22 Remote Login (SSH), 88 Kerberos, 445 File Sharing (SMB), 548 AFP, 631 CUPS printing, 3283 Remote Management (ARD), 5000/7000 AirPlay Receiver, 5900 Screen Sharing (VNC), 3031 Remote Apple Events, 49152+ dynamic. 'Program' column on this Mac from listening-socket owner. The 'Turn off…' action maps to macOS sharing services: for 22/445/5900/3283/5000/7000 offer 'Open Sharing settings' (General > Sharing / AirDrop & Handoff for AirPlay Receiver) with the explanation, rather than toggling silently; optional confirmed admin action for SSH only (`systemsetup -setremotelogin off`, needs Full Disk Access) is not recommended.

**APIs and commands**

Concurrent TCP connect with non-blocking BSD sockets + poll/kqueue (or NWConnection with timeouts), ~200 parallel, 5000-port cap. Listener owner: `lsof -nP -iTCP -sTCP:LISTEN` (own-user processes) or `netstat -anv -p tcp` (pid for all processes) + proc_name/proc_pidpath. Deep link: x-apple.systempreferences:com.apple.Sharing-Settings.extension.

**Privileges**

none (scan + lookup); admin only if a sharing service is switched off from the app, which defaults to opening System Settings instead

**Notes**

'Simple TCP/IP Services' itself is not applicable on macOS; the analog is sharing services. Scanning LAN hosts triggers the Local Network permission on macOS 15+.

### NET-16 LAN scanner (devices on the local network)

Feasibility: **full**

**SMD Win behaviour**

'LAN Scanner': Scan/Stop; first scan starts automatically when the page is first shown. Picks the adapter with the real default route (excludes VirtualBox/Hyper-V/VPN), computes the range from the real mask, capped at /22 (1022 hosts); 50 concurrent ICMP pings; devices appear as they answer (sorted by address); reverse DNS with 1 s timeout, NetBIOS name; MAC from the ARP table; ARP-only devices that don't answer ping are added as 'online, no ping reply'; broadcast/multicast ARP entries removed; this PC added with its own MAC; 40 s overall cap. Columns: router marker ('This is your router (default gateway)'), IP, Name, MAC, Vendor (OUI database; locally-administered/random MACs -> no vendor), Type (probable kind: Router, This PC, Computer, Phone, Printer, Camera, TV / media, Game console, Network device, Smart device, Apple device, Cash register / POS, Unknown — guessed from vendor + name + gateway, refined by a TCP probe of 554 = camera, 9100/631/515 = printer for unclear ones), 'new' tag for devices not seen in the previous scan of this network (network identified by router MAC; history in a local JSON, max 30 networks), Ping (ms). Summary '7 devices · Computer 2 · Phone 3 · Router 1 · 1 new since the last scan'. Context menu: Copy IP address, Copy MAC address, Ping this device, Open in browser. Detail flyout per device: Vendor / OUI, common ports check ('Checking…' -> list or 'None of the common ports respond'), clickable IP to open in browser, 'Port Scan' button. Intro card ('about 40 seconds', 'devices appear as they answer'); 'No devices answered — Check that this PC is connected to a network (not only to a VPN)'. Also router identity (vendor by MAC + UPnP/SSDP model fetched only from the gateway, cached 10 min). Sources: views/Net/NetLanScanPage.cs, Services/NetworkService.cs (ScanLocalNetworkAsync), Services/LanDeviceInfo.cs, Services/OuiLookupService.cs, Services/RouterIdentity.cs, Services/RouterIdentityReader.cs, Data/ (OUI file).

**macOS mapping**

Same scanner. Primary interface/mask from SystemConfiguration; ICMP sweep with DGRAM sockets (50 concurrent), ARP table merge, names from reverse DNS + Bonjour/mDNS (much richer on Apple networks: model hints like 'MacBookPro18,3', AirPlay/HomeKit device types) + NetBIOS; vendor from the bundled OUI file; same kind heuristics extended with Bonjour service types (_airplay, _ipp, _printer, _raop, _homekit, _googlecast, _smb, _companion-link); 'This Mac' row; new-device history JSON in Application Support. Same context menu, detail panel and Port Scan hand-off.

**APIs and commands**

Interface/mask: getifaddrs + SCDynamicStore PrimaryInterface. ARP: sysctl({CTL_NET, PF_ROUTE, 0, AF_INET, NET_RT_FLAGS, RTF_LLINFO}) parsing rt_msghdr/sockaddr_inarp/sockaddr_dl (or `arp -an`). Names: getnameinfo; NWBrowser(for: .bonjour(type: "_services._dns-sd._udp", domain: nil)) / DNSServiceBrowse + DNSServiceResolve; NetBIOS: `smbutil status <ip>`. SSDP: UDP socket to 239.255.255.250:1900 M-SEARCH, then URLSession GET of LOCATION only when host == gateway. TCP probes with non-blocking sockets.

**Privileges**

none

**Notes**

macOS 15+ requires the Local Network permission for a bundled app (NSLocalNetworkUsageDescription and NSBonjourServices in Info.plist); when denied, the scan returns nothing — detect and show a note with a button to System Settings > Privacy & Security > Local Network. The app must be packaged as a .app bundle (SPM build + bundle script) for this prompt to be attributed correctly.

### NET-17 LAN speed test (gateway latency + TCP throughput between two machines)

Feasibility: **full**

**SMD Win behaviour**

'LAN Speed Test — Gateway latency · LAN TCP throughput'. Fields: Target IP ('Local IP of another PC running SMDWin… Leave empty for Self-test'), Duration seconds (default 5). Buttons 'Self-test' (loopback TCP via 127.0.0.1 = local stack speed, then starts the TCP server so this PC can be a target), 'Run Test', 'Stop'. Info card: gateway ping test works on any PC; LAN TCP throughput needs SMD Win on BOTH PCs ('click Self-test on PC-B, enter PC-B IP on PC-A'); 'Temporary TCP server opens on port 15099 — allow in firewall if needed.' Tiles: Download (LAN) Mbps, Upload (LAN) Mbps, Ping to gateway. Steps logged in a read-only log: [1/3] gateway ping, [2/3] TCP download from target:15099, [3/3] TCP upload. Status 'Done. down X Mbps up Y Mbps Ping: z ms'; hints when no target. Self-test note 'This shows your PC's TCP stack speed, NOT actual LAN speed.' Source: views/Net/NetLanSpeedPage.cs.

**macOS mapping**

Same page; implement the same wire protocol on TCP port 15099 so a Mac can test against another Mac running Mac Checkup and, ideally, against a PC running SMD Win (verify the request bytes in NetLanSpeedPage.cs during implementation). Self-test over loopback, temporary listener only while the page asks for it, stopped when leaving. Text: 'macOS may ask to allow incoming connections' (Application Firewall prompt) and Local Network permission.

**APIs and commands**

Network.framework NWListener(using: .tcp, on: 15099) + NWConnection, or BSD sockets with large send/recv buffers on a background queue; throughput = bytes / ContinuousClock elapsed; gateway ping via DGRAM ICMP.

**Privileges**

none

**Notes**

With an ad-hoc signature the macOS firewall re-prompts for incoming connections after each rebuild; document it.

### NET-18 Internet speed test (download, upload, ping, jitter)

Feasibility: **full**

**SMD Win behaviour**

'Internet Speed Test — Download · Upload · Ping · Jitter'. Start/Stop (cancel shows 'Cancelled.'). Start card before first run ('Measures download and upload speed, ping and jitter against a nearby server', 'about 1 minute', 'data use grows with the speed'). Two segmented gauges (pseudo-log scale 0-50-100-300-500-750-1000 Mbps, extends above 1 Gbps) animated at 30 fps, ping + jitter values, phase label ('Measuring latency (ping)…', download, upload, 'Complete', 'Test failed — check connection'), progress bar. Live chart 'Speed over time — Live while the test runs' (fixed 0-20 s axis per phase so both lines overlap, resampled at 0.25 s with ~2 s moving average, Y max only grows, min 100 Mbps), figures: down PEAK / AVERAGE, up PEAK / AVERAGE (sustained peak = mean of 3 consecutive samples), DATA USED. 'Earlier tests — This session' history list. Engine: ping/jitter (RFC 3550 style: mean abs difference of consecutive pings); download with several parallel HTTP streams for a fixed time from a fallback chain (speed.cloudflare.com/__down?bytes=100000000, link.testfile.org/150MB, proof.ovh.net/files/10Mb.dat; first that answers is kept; 'Could not reach any test server.'); upload of random 4 MB bodies sent in 64 KB blocks to upload endpoints (Cloudflare __up, httpbin.org/post fallback), speed reported every ~400 ms. Sources: views/Net/NetSpeedTestPage.cs, Services/SpeedTestService.cs, views/SegmentedGauge.cs, README.md line 100.

**macOS mapping**

Same page, gauges, chart, figures and session history, same endpoints and fallback chain (same privacy table entries). As a Mac-only extra row, optionally show Apple's 'Responsiveness (RPM)' from the built-in networkQuality tool, clearly labelled as Apple's measurement.

**APIs and commands**

URLSession with URLSessionDataDelegate (didReceive data byte counting) for N parallel download streams and URLSessionUploadTask / streamed httpBodyStream with didSendBodyData for upload; Task cancellation for Stop; DGRAM ICMP for ping/jitter; optional `/usr/bin/networkQuality -c` (JSON: dl_throughput, ul_throughput, responsiveness). SwiftUI Canvas gauges with TimelineView(.animation).

**Privileges**

none

### NET-19 Wi-Fi: Live tab (current connection, signal history, nearby networks, router identity)

Feasibility: **full**

**SMD Win behaviour**

Wi-Fi page has three tabs: Saved networks, Live, Channel analysis. Live: stat cards Network (SSID), Signal (% and dBm), Band, Link Speed, Latency (8.8.8.8), Security; a drawn router with signal bars and the router brand/model (vendor from gateway MAC; manufacturer/model via UPnP; 'Model: the router does not announce it', 'No router found', 'Router unknown'). Button 'Start live monitoring' / 'Stop live monitoring' — reads every 2 s, 10-minute history (300 points); line 'Best signal seen this session: {dBm} at {time} — you were closest to the router around then' (walk-around aid). Chart 'Wi-Fi networks nearby — signal over the last 10 minutes' (connected network thick/accent, strongest 7 others, nearby list re-read at most every 6 s, vanished networks dropped, paused title when stopped). Monitoring stops when the page is hidden or the tab changes (one reader at a time). Windows 11 24H2 location gating: by default only non-gated calls are used (name from network profile, RSSI); the full read happens only on this user-opened tab; if location access is off, a note explains why band/security/nearby networks are missing with an 'Open location settings' button; reads run off the UI thread. 'Not connected' state. Sources: views/Net/NetWifiPage.cs, Services/WifiReader.cs, Services/WifiNearbyReader.cs, Services/RouterIdentityReader.cs.

**macOS mapping**

Same three tabs and Live layout using CoreWLAN: SSID, RSSI dBm (+ quality % derived), noise and SNR (extra, available on Mac), band/channel/width, Tx rate, PHY mode (Wi-Fi 4/5/6/6E/7), security, latency. Same 2 s live monitor, best-signal line, nearby-networks chart. Location Services gating mirrors Windows: without authorization macOS returns nil SSID/BSSID and scan results lack names — show the same explanatory note with 'Open Location Services settings' and request authorization only when the user opens this tab; RSSI/rate/channel still work without it.

**APIs and commands**

CoreWLAN: CWWiFiClient.shared().interface() -> ssid(), bssid(), rssiValue(), noiseMeasurement(), transmitRate(), wlanChannel() (channelNumber, channelBand, channelWidth), activePHYMode(), security(), countryCode(), powerOn(); CWEventDelegate (linkDidChange, ssidDidChange, linkQualityDidChange) via startMonitoringEvent; scanForNetworks(withName: nil) / cachedScanResults(). CoreLocation: CLLocationManager.requestWhenInUseAuthorization() + NSLocationUsageDescription/NSLocationWhenInUseUsageDescription in Info.plist. Settings link: x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices. Router identity via ARP + OUI + SSDP as in LAN scanner.

**Privileges**

none (Location Services consent from the user for SSID/BSSID/scan names)

**Notes**

Requires a real .app bundle with Info.plist for the location prompt; the `airport` CLI was removed in macOS 14.4 and `wdutil info` needs sudo, so CoreWLAN is the only unprivileged path.

### NET-20 Wi-Fi: Saved networks with passwords + CSV export

Feasibility: **partial**

**SMD Win behaviour**

Tab 'Saved networks — Saved Wi-Fi networks on this PC, with passwords'. Scan button ('Reading…'), list with columns Network (SSID), Password (masked; 'Double-click to show / hide password'; copy -> 'Password copied!'), Security. Read through the WLAN API (WlanGetProfileList / WlanGetProfile, language independent; plaintext key only because the app runs as administrator; encrypted blobs are never shown), netsh fallback. Empty text 'No saved Wi-Fi networks found, or Admin rights required.' 'Export CSV' ('Scan Wi-Fi networks first.' if empty; 'Export error: …'). Security names incl. 'Enhanced Open' (OWE). Sources: views/Net/NetWifiPage.cs (saved tab), Services/WlanProfiles.cs, SMDWin.Tests/WlanProfilesTests.cs.

**macOS mapping**

List known networks (SSID, security, last-joined order) without passwords by default. A per-row 'Show password' action reads that one password from the keychain, which makes macOS show its own authentication dialog (admin name/password or Touch ID) — nothing is read in bulk or stored. Copy and CSV export (export includes passwords only for rows the user has revealed, with a warning). If the keychain item is not available (newer macOS keeps Wi-Fi passwords in the Passwords app / iCloud Keychain), show 'Open Passwords > Wi-Fi' instead.

**APIs and commands**

CWWiFiClient.shared().interface()?.configuration()?.networkProfiles (CWNetworkProfile.ssid, .security) or `networksetup -listpreferredwirelessnetworks en0`; password: `/usr/bin/security find-generic-password -D "AirPort network password" -a <SSID> -w /Library/Keychains/System.keychain` (system prompts for authorization) or SecItemCopyMatching on the System keychain; Passwords app deep link: x-apple.systempreferences:com.apple.Passwords-Settings.extension / open -b com.apple.Passwords.

**Privileges**

none to list; per-password system authorization prompt (admin) issued by macOS itself

**Notes**

Behaviour varies by macOS version (macOS 15+ exposes Wi-Fi passwords in Passwords.app; the System keychain entry may be absent or access-controlled). Must degrade to the deep link. Never pass a password on a command line.

### NET-21 Wi-Fi: Channel analysis (all access points, interference, recommendations)

Feasibility: **full**

**SMD Win behaviour**

Third Wi-Fi tab, scans every 10 s only while visible ('{n} access points · scanned at HH:mm:ss · every 10 s'), 'Scan now' button, band selector 2.4 / 5 / 6 GHz with an explanation per band (only 1/6/11 don't overlap; DFS area in red on 5 GHz; PSC channels on 6 GHz). Card 'Channels and signal': each AP drawn as a hill over its channel block (width 20/40/80/160/320). Card 'Your connection': access point BSSID + vendor, band · channel · width (+DFS), frequency and block, standard · NxN MIMO, max announced speed, security + PMF (with tooltip explaining 802.11w), load (clients · channel busy % from BSS Load), country, sibling APs (same name / MAC prefix: other band, mesh units). Card 'Interference': crowding bars per channel (sum of received power of overlapping networks, partial overlap weighted ×1.6), list of co-channel ('same channel') and adjacent ('partial overlap · N MHz') APs. Card 'Recommendations': best channel and width per band (2.4: 1/6/11 at 20 MHz; 5: non-DFS preferred, 80 MHz only if block quiet; 6: PSC, 160), 'Your network is already on a good channel' or 'change it in the router's Wi-Fi settings', ranked candidates, findings with severity: weak security (WEP/TKIP/open), WPA3 hint, weak signal (< -70 dBm), channel busy >= 50 %, 'You are on 2.4 GHz although your network on 5 GHz has X dBm here', DFS channels empty hint. Table 'Access points in range' (sortable, sort kept across refreshes, 'all bands' checkbox): Network, BSSID, Manufacturer, Band, Channel, Width, Signal, Standard (Wi-Fi 4-7), Streams, Max speed, Security (weak highlighted), Clients, Busy, Seen for. Data from WlanGetNetworkBssList with beacon information-element parsing (HT/VHT/HE/EHT operation & capabilities, RSN/WPA/WPS, BSS Load, Country). Location-denied note with 'Open location settings'. Disclaimer that values are what the adapter hears from here. Sources: views/Net/WifiChannelsView.cs, views/Net/WifiChannelChart.cs, Services/WifiScanner.cs, Services/WifiAnalysis.cs, SMDWin.Tests/WifiAnalysisTests.cs.

**macOS mapping**

Same tab. CoreWLAN scan returns one CWNetwork per BSSID with RSSI, noise, channel (number/band/width), security support, beacon interval, country code and the raw information elements — port the IE parser and WifiAnalysis 1:1 (pure logic, unit-testable with the existing test vectors). Same cards, findings, recommendations, table and 10 s scan cadence while visible. Extra on Mac: per-AP noise/SNR.

**APIs and commands**

CWInterface.scanForNetworks(withName: nil, includeHidden: true) on a background queue (takes 2-5 s; throttled by the OS, fall back to cachedScanResults()); CWNetwork: ssid, bssid, rssiValue, noiseMeasurement, wlanChannel, beaconInterval, countryCode, ibss, supportsSecurity(_:), informationElementData (parse IEs 11, 45, 48, 61, 191, 192, 221, 255/ext 35,36,106,108). CoreLocation authorization as for the Live tab. OUI lookup from bundled file. SwiftUI Canvas for the hills chart.

**Privileges**

none (Location Services consent)

**Notes**

Without Location authorization scan results come back with nil SSID/BSSID (macOS 14+), so the analysis cannot identify 'your' network — show the note. Frequent scans briefly disturb the connection; keep the 10 s minimum and pause when hidden.

### NET-22 Firewall rules viewer + allow/block toggle

Feasibility: **analog**

**SMD Win behaviour**

'Firewall Rules — Windows Defender Firewall — inbound & outbound'. Loads all rules via PowerShell Get-NetFirewallRule + filters (3 bulk queries joined in memory; language independent). Filter box (name, direction, action, app), 'Refresh'. Table: direction icon (in/out), Rule Name, App (program path/name), profile, protocol/ports, enabled, and an action chip (rounded, tinted: green Allow / red Block; tooltip 'Allowed — click to block this rule' / 'Blocked — click to allow this rule') that flips the rule action via netsh; context menu 'Allow this rule', 'Block this rule', 'Reload rules'. Failure text 'Could not change rule — run as Administrator.' Status 'Loading firewall rules…', placeholder 'No firewall rules found'. Theme-aware chip colours. Sources: views/Net/NetFirewallPage.cs, Services/FirewallService.cs.

**macOS mapping**

'Firewall — macOS Application Firewall (incoming connections)'. Top status cards: Firewall on/off, 'Block all incoming connections', 'Automatically allow built-in / downloaded signed software', Stealth mode — each with a plain explanation and a problems-first warning when the firewall is off. Table of per-app rules (app icon, name, path, 'Allow incoming' / 'Block incoming' chip) with filter, Refresh and the same click-to-toggle chip (confirmation + admin prompt; original state saved for Revert). Explains that macOS has no outbound rules in the built-in firewall. Optional read-only section 'Packet filter (pf)' showing whether pf is enabled and listing loaded anchors/rules when the user authorizes it. Button 'Open Firewall settings'.

**APIs and commands**

/usr/libexec/ApplicationFirewall/socketfilterfw --getglobalstate, --getblockall, --getallowsigned, --getstealthmode, --listapps (read, unprivileged); --blockapp/--unblockapp/--add/--remove, --setglobalstate on|off (root, via osascript with administrator privileges). pf: `pfctl -s info`, `pfctl -sr`, `pfctl -s Anchors` (root). Settings link: x-apple.systempreferences:com.apple.Network-Settings.extension?Firewall. Icon via NSWorkspace.icon(forFile:).

**Privileges**

none to view app-firewall state; admin-once per change and for viewing pf rules

**Notes**

On macOS 15+ the firewall store moved out of /Library/Preferences/com.apple.alf.plist; always go through socketfilterfw rather than reading the plist. MDM-managed firewalls reject changes — show that state. Much smaller rule set than Windows (per app, incoming only).

### NET-23 Quick fixes (Flush DNS, Release / renew IP, Winsock reset, MTU test)

Feasibility: **analog**

**SMD Win behaviour**

Tab 'Quick fixes — Common repairs for a connection that misbehaves', four cards each with a name, plain explanation and a button; results shown in a shared status line. 'Flush DNS' ('Clears the saved names. Helps when a site opens on one device but not on this one.'; confirmation dialog; ipconfig /flushdns; status 'DNS flushed'). 'Release / renew IP' ('Asks the router for a new address. The connection drops for a few seconds.'; confirmation; logged in the tool activity log). 'Winsock reset' ('Repairs the network stack. Needs a restart afterwards.'; confirmation 'This will reset the Winsock catalog. A system restart is required afterward. Continue?'). 'MTU test' ('Finds the largest packet size the connection carries without splitting it.'; binary search with don't-fragment pings, +28 header bytes; result 'Optimal MTU: N bytes — Excellent (standard) / Slightly reduced (VPN/tunnel?) / Low — may affect performance'). Sources: views/MainWindow.NetTools.cs (NetQuickFixPage), views/MainWindow.Network.cs (FlushDns_Click, ReleaseRenewIp_Click, ResetWinsock_Click, TestMtu_Click), Services/ToolActivityLog.cs.

**macOS mapping**

Same four cards. Flush DNS: flush the directory-service and mDNSResponder caches. Renew DHCP lease: on the primary service. Winsock reset analog = 'Reset network connection': level 1 (no admin) turn Wi-Fi off and on / re-apply the service; level 2 (advanced, admin, confirmed, with backup for Revert) move the SystemConfiguration network preference files aside so macOS rebuilds them on restart ('needs a restart afterwards'). MTU test identical (DF pings, +28), also shows the interface's configured MTU. All actions confirmed, logged in the activity log, and reversible where a state exists.

**APIs and commands**

Flush: `/usr/bin/dscacheutil -flushcache` + `/usr/bin/killall -HUP mDNSResponder` (root) via osascript with administrator privileges. Renew: `/usr/sbin/ipconfig set <if> DHCP` (root) or `networksetup -renewdhcp`-equivalent `networksetup -setdhcp "<service>"` (admin); read lease with `ipconfig getpacket <if>`. Wi-Fi power cycle: CWInterface.setPower(false/true) (or `networksetup -setairportpower <if> off|on`). Advanced reset: back up then move /Library/Preferences/SystemConfiguration/{preferences.plist, NetworkInterfaces.plist, com.apple.wifi.message-tracer.plist, com.apple.airport.preferences.plist} (root). MTU: DGRAM ICMP socket with setsockopt(IPPROTO_IP, IP_DONTFRAG, 1) or `/sbin/ping -D -c 1 -t 1 -s <size> <host>`; configured MTU via ioctl(SIOCGIFMTU) / `networksetup -getMTU`.

**Privileges**

admin-once for Flush DNS (killall -HUP of a root daemon), DHCP renew and the advanced reset; none for Wi-Fi power cycle and MTU test

**Notes**

Winsock has no macOS counterpart; the advanced reset removes saved network locations/services, so it must list exactly what will be reset and keep the backup folder for Revert.

### NET-24 Network settings, notifications and cross-page hooks

Feasibility: **full**

**SMD Win behaviour**

Settings that affect this area: Network refresh rate (via the single 'UpdateSpeed' level Saver/Normal/Fast; page timer 1-10 s), traffic chart window (NetTrafficWindow, saved), ping background tracking on startup (PingBackgroundTrackingEnabled) and shared ping window minutes, alert settings (NetAlertNewApp, NetAlertMbPerMin, NetAlertBlocklist), cached ipinfo owner/city results, network report path (UNC share for reports with 'Test Connection'). Notifications: ping-loss with automatic diagnosis (cooldown 5 min for network notifications, 'hide repeated notifications' = once an hour per kind), unusual network activity spike (15× baseline after 30 samples). The page timer runs only while the Network page is visible and resets chart sliding on return; loading overlay 'LoadingAdapters'; all strings in 4 languages via LanguageService sections Network, NetTools, NetDiag, NetApps, Notif, Msg plus LiteralTexts/PageText keyed by the English text. Logs/reports include SSID, MACs and public IP (README warns to review before sharing). Sources: Services/SettingsService.cs, views/MainWindow.Network.cs, views/MainWindow.Alerts.cs, views/MainWindow.Ping.cs, Services/NotificationCenter.cs, Languages/en.json|ro.json|de.json|fr.json, README.md lines 95-107.

**macOS mapping**

Same settings in a Codable AppSettings stored in Application Support (not UserDefaults-only, so it can be exported with diagnostics): update speed, traffic window, background ping tracking, alert toggles, online-lookup cache, optional network folder for reports (SMB mount path with a writability test). Same notification cooldown rules via UNUserNotificationCenter + in-app notification centre. Timers bound to view visibility (onAppear/onDisappear + scenePhase). Strings in String Catalog (.xcstrings) or per-language JSON reusing the SMD Win keys for en/ro/de/fr. README privacy table lists the same hosts (ipwho.is/ipapi.co, Cloudflare/OVH/testfile.org/httpbin.org, google.com/8.8.8.8/1.1.1.1, feodotracker.abuse.ch, ipinfo.io on request).

**APIs and commands**

Codable + FileManager.urls(for: .applicationSupportDirectory); UNUserNotificationCenter; SwiftUI scenePhase; Bundle.module localized resources (SPM) / String(localized:); FileManager.isWritableFile(atPath:) for the report folder test.

**Privileges**

none

**Notes**

SPM-only build must still produce a .app bundle (Info.plist with NSLocationWhenInUseUsageDescription, NSLocalNetworkUsageDescription, NSBonjourServices, CFBundleIdentifier) because Location, Local Network and notification permissions are tied to the bundle identity; ad-hoc re-signing can reset those TCC grants between builds.

