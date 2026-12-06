import Foundation
import CheckupCore

/// The Dashboard health card score (SMD Win MainWindow.HealthScore): weighted sub-scores
/// CPU temperature 20 % · memory 20 % · storage 25 % · battery 15 % · stability 20 %. Pure and unit-tested.
enum DashboardHealthScore {
    struct Inputs: Equatable {
        /// Highest CPU temperature over the last minutes (nil = no sensor).
        var cpuMaxTemp: Double?
        var memoryBytes: UInt64
        /// `diskutil info` SMARTStatus of the start-up disk: true = Failing, false = Verified, nil = unknown.
        var smartFailing: Bool?
        /// NVMe health log of the internal SSD (wear, spare); nil when it cannot be read.
        var nvme: NVMeHealth? = nil
        var bootFreePercent: Double?
        var hasBattery: Bool
        var batteryHealthPercent: Double?
        var panics30d: Int
        var crashes30d: Int
    }

    struct SubScore: Equatable, Identifiable {
        var id: String
        var title: String
        var score: Int
        var label: String
    }

    struct Result: Equatable {
        var score: Int
        var label: String
        var subtitle: String
        var severity: Severity
        var parts: [SubScore]
    }

    static func compute(_ i: Inputs, limits: ThermalLimits) -> Result {
        // A. CPU temperature: Apple silicon runs hotter by design, so the steps follow the thermal limits.
        var cpu = 90, cpuLabel = L.s("dash.score.noSensor", "no sensor")
        if let t = i.cpuMaxTemp, t > 0 {
            cpuLabel = Format.temperature(t)
            cpu = t >= limits.critical ? 0 : t >= limits.warning ? 40 : t >= limits.warning - 10 ? 75 : 100
        }
        // B. Memory amount: 8 GB = 60, 16 GB = 85, 24 GB or more = 100.
        let gb = Double(i.memoryBytes) / 1_073_741_824
        let ram = gb >= 24 ? 100 : gb >= 16 ? 85 : gb >= 8 ? 60 : gb >= 4 ? 30 : 0
        // C. Storage: internal storage is always an SSD, so no HDD penalty; SMART status, NVMe wear/spare
        // and free space count.
        var disk = 100
        let failing = i.smartFailing == true || i.nvme?.failing == true
        var penalty = i.nvme?.scorePenalty ?? 0
        if i.smartFailing == true, i.nvme?.failing != true { penalty += 60 }
        disk -= penalty
        if let free = i.bootFreePercent {
            if free < 5 { disk -= 20 } else if free < 10 { disk -= 10 } else if free < 20 { disk -= 3 }
        }
        disk = max(0, min(100, disk))
        let diskLabel = failing ? L.s("dash.score.failing", "failing")
            : (i.nvme.flatMap { $0.percentageUsed >= 70 ? $0.percentageUsed : nil }.map { L.s("dash.score.wear", "{0} worn", Format.percent($0)) }
                ?? i.bootFreePercent.map { L.s("dash.score.free", "{0} free", Format.percent($0)) } ?? "SSD")
        // D. Battery wear (desktops: no penalty).
        var bat = 100, batLabel = L.s("dash.score.na", "n/a")
        if i.hasBattery, let h = i.batteryHealthPercent {
            let wear = 100 - h
            batLabel = Format.percent(h)
            bat = wear > 60 ? 20 : wear > 40 ? 50 : wear > 25 ? 70 : wear > 15 ? 85 : 100
        }
        // E. Stability: kernel panics weigh like blue screens, app crashes like critical events.
        var stab = 100
        if i.panics30d >= 5 { stab -= 40 } else if i.panics30d >= 2 { stab -= 20 } else if i.panics30d == 1 { stab -= 10 }
        if i.crashes30d > 20 { stab -= 30 } else if i.crashes30d > 10 { stab -= 20 } else if i.crashes30d > 3 { stab -= 10 } else if i.crashes30d > 0 { stab -= 5 }
        stab = max(0, min(100, stab))
        let stabLabel = i.panics30d > 0 ? L.s("dash.score.panics", "{0} panics", i.panics30d)
            : (i.crashes30d > 0 ? L.s("dash.score.crashes", "{0} crashes", i.crashes30d) : L.s("core.ok", "OK"))

        let total = Int(Double(cpu) * 0.20 + Double(ram) * 0.20 + Double(disk) * 0.25 + Double(bat) * 0.15 + Double(stab) * 0.20)
        let score = max(0, min(100, total))
        let parts = [
            SubScore(id: "cpu", title: L.s("dash.score.cpu", "CPU temperature"), score: cpu, label: cpuLabel),
            SubScore(id: "ram", title: L.s("dash.score.ram", "Memory"), score: ram, label: Format.number(gb, decimals: 0) + " GB"),
            SubScore(id: "disk", title: L.s("dash.score.disk", "Storage"), score: disk, label: diskLabel),
            SubScore(id: "battery", title: L.s("dash.score.battery", "Battery"), score: bat, label: batLabel),
            SubScore(id: "stability", title: L.s("dash.score.stability", "Stability"), score: stab, label: stabLabel),
        ]
        return Result(score: score, label: label(score), subtitle: subtitle(score), severity: severity(score), parts: parts)
    }

    static func label(_ s: Int) -> String {
        s >= 90 ? L.s("dash.score.excellent", "Excellent") : s >= 75 ? L.s("dash.score.good", "Good")
            : s >= 55 ? L.s("dash.score.fair", "Fair") : s >= 35 ? L.s("dash.score.poor", "Poor") : L.s("dash.score.critical", "Critical")
    }

    static func subtitle(_ s: Int) -> String {
        s >= 90 ? L.s("dash.score.sub.excellent", "All systems healthy")
            : s >= 75 ? L.s("dash.score.sub.good", "Minor issues detected")
            : s >= 55 ? L.s("dash.score.sub.fair", "Some components need attention")
            : s >= 35 ? L.s("dash.score.sub.poor", "Several issues found: action needed")
            : L.s("dash.score.sub.critical", "Critical problems detected")
    }

    static func severity(_ s: Int) -> Severity { s >= 75 ? .ok : s >= 55 ? .warning : .critical }

    // MARK: Inputs (I/O)

    static func readInputs(cpuHistory: [Double?], battery: BatteryState?, bootVolume: VolumeUsage?) async -> Inputs {
        let m = MachineInfo.current
        let smart = await CommandRunner.run("/usr/sbin/diskutil", ["info", "-plist", "/"], timeout: 10)
        let failing = parseSMART(smart.stdout)
        let nvme = NVMeHealthReader.readInternal()
        let counts = stabilityCounts(scanReports())
        return Inputs(cpuMaxTemp: cpuHistory.compactMap { $0 }.max(), memoryBytes: m.physicalMemoryBytes, smartFailing: failing, nvme: nvme,
                      bootFreePercent: bootVolume.map { 100 - $0.usedPercent }, hasBattery: m.hasBattery,
                      batteryHealthPercent: battery?.healthPercent, panics30d: counts.panics, crashes30d: counts.crashes)
    }

    /// `diskutil info -plist /` → SMARTStatus: "Verified" = false, "Failing" = true, other = nil.
    static func parseSMART(_ plist: String) -> Bool? {
        guard let data = plist.data(using: .utf8),
              let d = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
              let status = d["SMARTStatus"] as? String else { return nil }
        if status.caseInsensitiveCompare("Verified") == .orderedSame { return false }
        if status.lowercased().contains("fail") { return true }
        return nil
    }

    /// Classifies DiagnosticReports file names of the last 30 days into kernel panics and app crashes.
    static func stabilityCounts(_ files: [(name: String, date: Date)], now: Date = Date()) -> (panics: Int, crashes: Int) {
        let since = now.addingTimeInterval(-30 * 86400)
        var panics = 0, crashes = 0
        for f in files where f.date >= since {
            let l = f.name.lowercased()
            if l.hasSuffix(".panic") || l.hasPrefix("kernel-") || l.hasPrefix("panic-") || l.contains("panic-full") {
                panics += 1
            } else if l.hasSuffix(".crash") || (l.hasSuffix(".ips") && !l.hasPrefix("jetsamevent") && !l.hasPrefix("excuserfault")
                                                && !l.hasPrefix("excresource") && !l.contains(".diag") && !l.contains("spin") && !l.contains("cpu_resource")) {
                crashes += 1
            }
        }
        return (panics, crashes)
    }

    static func scanReports() -> [(name: String, date: Date)] {
        let fm = FileManager.default
        let roots = [URL(fileURLWithPath: "/Library/Logs/DiagnosticReports"),
                     fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/DiagnosticReports")]
        var out: [(String, Date)] = []
        for root in roots {
            for dir in [root, root.appendingPathComponent("Retired")] {
                let list = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles])) ?? []
                for u in list {
                    let d = (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                    out.append((u.lastPathComponent, d))
                }
            }
        }
        return out
    }
}
