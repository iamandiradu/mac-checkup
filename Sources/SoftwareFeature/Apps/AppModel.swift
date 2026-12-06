import Foundation
import CheckupCore

enum AppArch: String, Codable, Equatable, Sendable {
    case appleSilicon, universal, intel, iOS, intel32, unknown

    var title: String {
        switch self {
        case .appleSilicon: return L.s("soft.arch.arm", "Apple silicon")
        case .universal: return L.s("soft.arch.universal", "Universal")
        case .intel: return L.s("soft.arch.intel", "Intel only (needs Rosetta)")
        case .iOS: return L.s("soft.arch.ios", "iPhone/iPad app")
        case .intel32: return L.s("soft.arch.intel32", "32-bit (cannot open)")
        case .unknown: return L.s("soft.arch.unknown", "Unknown")
        }
    }
}

enum AppSource: String, Codable, Equatable, Sendable {
    case appStore, identified, unsigned, apple, unknown

    var title: String {
        switch self {
        case .appStore: return L.s("soft.src.store", "App Store")
        case .identified: return L.s("soft.src.identified", "Identified developer")
        case .unsigned: return L.s("soft.src.unsigned", "Unsigned")
        case .apple: return L.s("soft.src.apple", "Apple")
        case .unknown: return L.s("soft.src.unknown", "Unknown source")
        }
    }
}

struct InstalledApp: Identifiable, Codable, Equatable, Sendable {
    var id: String              // bundle path
    var name: String
    var bundleID: String?
    var version: String?
    var sizeBytes: UInt64?
    var arch: AppArch
    var source: AppSource
    var lastUsed: Date?
    var installed: Date?
    var isSystem: Bool

    var build: String?
    var updated: Date?
    var developer: String?
    var teamID: String?
    var executablePath: String?
    var sparkleFeedURL: String?
    var uninstallerPath: String?
    var useCount: Int?
    var spotlightIndexed: Bool = true
    var sizeIsEstimate: Bool = false

    var path: String { id }
    var url: URL { URL(fileURLWithPath: id) }
}

// MARK: - Mach-O architecture

enum MachOArch {
    static let cpuARM64: UInt32 = 0x0100000C
    static let cpuX86_64: UInt32 = 0x01000007
    static let cpuX86: UInt32 = 7
    static let cpuARM: UInt32 = 12

    /// Pure: CPU types contained in a Mach-O (thin or fat) header.
    static func cpuTypes(_ data: Data) -> [UInt32] {
        guard data.count >= 8 else { return [] }
        let b = [UInt8](data.prefix(4096))
        func be32(_ o: Int) -> UInt32 { o + 4 <= b.count ? UInt32(b[o]) << 24 | UInt32(b[o+1]) << 16 | UInt32(b[o+2]) << 8 | UInt32(b[o+3]) : 0 }
        func le32(_ o: Int) -> UInt32 { o + 4 <= b.count ? UInt32(b[o+3]) << 24 | UInt32(b[o+2]) << 16 | UInt32(b[o+1]) << 8 | UInt32(b[o]) : 0 }
        let magicBE = be32(0)
        if magicBE == 0xCAFEBABE || magicBE == 0xCAFEBABF {
            let n = Int(be32(4))
            guard n > 0 && n < 32 else { return [] }
            let stride = magicBE == 0xCAFEBABF ? 32 : 20
            return (0..<n).map { be32(8 + $0 * stride) }
        }
        let magicLE = le32(0)
        if magicLE == 0xFEEDFACF || magicLE == 0xFEEDFACE { return [le32(4)] }
        if magicBE == 0xFEEDFACF || magicBE == 0xFEEDFACE { return [be32(4)] }
        return []
    }

    /// Pure: architecture verdict from CPU types.
    static func arch(cpuTypes t: [UInt32], isIOS: Bool = false) -> AppArch {
        if isIOS { return .iOS }
        let arm = t.contains(cpuARM64)
        let x64 = t.contains(cpuX86_64)
        if arm && x64 { return .universal }
        if arm { return .appleSilicon }
        if x64 { return .intel }
        if t.contains(cpuX86) || t.contains(cpuARM) { return .intel32 }
        return .unknown
    }

    static func arch(executable: URL, isIOS: Bool = false) -> AppArch {
        guard let h = try? FileHandle(forReadingFrom: executable) else { return .unknown }
        defer { try? h.close() }
        let data = (try? h.read(upToCount: 4096)) ?? Data()
        return arch(cpuTypes: cpuTypes(data), isIOS: isIOS)
    }
}

// MARK: - Insight (pure)

enum AppInsight {
    static let unusedDays = 90
    static let longUnusedDays = 180
    static let largeBytes: UInt64 = 1_000_000_000
    static let veryLargeBytes: UInt64 = 10_000_000_000

    /// Problems worth showing for one app: Intel-only, 32-bit, unsigned, unused for a long time, very large.
    static func evaluate(_ app: InstalledApp, now: Date) -> [Problem] {
        var out: [Problem] = []
        let jump = JumpAction.page(PageID.applications.rawValue, target: app.bundleID ?? app.name)
        switch app.arch {
        case .intel:
            out.append(Problem(id: "soft.app.intel.\(app.id)", severity: .info,
                               title: L.s("soft.ins.intel", "{0} is made for Intel Macs", app.name),
                               explanation: L.s("soft.ins.intel.e", "It runs through Rosetta translation, which is slower and uses more energy. Apple will stop supporting Rosetta for most apps, so look for an Apple silicon version."),
                               actionTitle: L.s("soft.prob.show", "Show"), action: jump))
        case .intel32:
            out.append(Problem(id: "soft.app.32.\(app.id)", severity: .warning,
                               title: L.s("soft.ins.32", "{0} cannot open on this Mac", app.name),
                               explanation: L.s("soft.ins.32.e", "It is a 32-bit app. macOS has not been able to run those since 2019. It only takes up space and can be removed."),
                               actionTitle: L.s("soft.prob.show", "Show"), action: jump))
        default: break
        }
        if app.source == .unsigned && !app.isSystem {
            out.append(Problem(id: "soft.app.unsigned.\(app.id)", severity: .info,
                               title: L.s("soft.ins.unsigned", "{0} is not signed by a known developer", app.name),
                               explanation: L.s("soft.ins.unsigned.e", "macOS cannot confirm who made it. That is fine for apps you built or trust; otherwise download it again from the developer."),
                               actionTitle: L.s("soft.prob.show", "Show"), action: jump))
        }
        if let used = app.lastUsed, !app.isSystem {
            let days = Int(now.timeIntervalSince(used) / 86400)
            if days >= longUnusedDays {
                out.append(Problem(id: "soft.app.unused.\(app.id)", severity: .info,
                                   title: L.s("soft.ins.unused", "{0} has not been opened for {1} days", app.name, days),
                                   explanation: L.s("soft.ins.unused.e", "If you no longer need it, uninstalling it frees space and removes its background helpers."),
                                   actionTitle: L.s("soft.prob.show", "Show"), action: jump))
            }
        }
        if let size = app.sizeBytes, size >= veryLargeBytes, !app.isSystem {
            out.append(Problem(id: "soft.app.large.\(app.id)", severity: .info,
                               title: L.s("soft.ins.large", "{0} takes {1}", app.name, Format.bytes(size)),
                               explanation: L.s("soft.ins.large.e", "It is one of the largest apps. Uninstall it if you do not use it."),
                               actionTitle: L.s("soft.prob.show", "Show"), action: jump))
        }
        return out
    }

    /// Not opened for 90+ days. Unknown last-use date never counts as unused.
    static func isUnused(_ app: InstalledApp, now: Date, days: Int = unusedDays) -> Bool {
        guard let used = app.lastUsed, !app.isSystem else { return false }
        return now.timeIntervalSince(used) >= Double(days) * 86400
    }

    static func isRecent(_ app: InstalledApp, now: Date, days: Int = 30) -> Bool {
        guard let d = app.installed, !app.isSystem else { return false }
        return now.timeIntervalSince(d) <= Double(days) * 86400
    }

    /// Names often found on Macs that people did not mean to install: "cleaner"/"optimizer" scareware,
    /// adware, trial antivirus, leftover browser toolbars. A hint for the technician, not a rule.
    static let unwantedHints = ["mackeeper", "advanced mac cleaner", "mac auto fixer", "mac cleanup pro", "mac tonic",
                                "smart mac care", "mac mechanic", "mac booster", "macbooster", "cleanup my mac", "mac speedup pro",
                                "pc keeper", "similar photo cleaner", "disk cleanup pro", "mac adware cleaner", "searchbaron",
                                "search baron", "genieo", "installmac", "vsearch", "conduit", "spigot",
                                "mplayerx", "zipcloud", "advanced mac tuneup", "mac optimizer pro", "systweak",
                                "reimage", "web shield", "safe finder", "trovi", "weknow", "chill tab", "toolbar", "antivirus trial"]

    static func looksUnwanted(_ app: InstalledApp) -> Bool {
        guard !app.isSystem else { return false }
        let n = app.name.lowercased()
        return unwantedHints.contains { n.contains($0) }
    }

    /// Pill for the card and the table.
    static func pill(_ app: InstalledApp) -> (String, Severity) {
        if app.arch == .intel32 { return (AppArch.intel32.title, .warning) }
        if app.isSystem { return (L.s("soft.app.partOfMacOS", "Part of macOS"), .ok) }
        if app.arch == .intel { return (L.s("soft.app.pill.intel", "Intel only"), .info) }
        switch app.source {
        case .appStore: return (AppSource.appStore.title, .ok)
        case .identified, .apple: return (AppSource.identified.title, .ok)
        case .unsigned: return (AppSource.unsigned.title, .warning)
        case .unknown: return (AppSource.unknown.title, .info)
        }
    }
}
