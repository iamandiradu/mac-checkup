import Foundation

/// Pure parsers for the small command-line tools used for the Protection row.
public enum ProtectionParser {
    /// `csrutil status`: "System Integrity Protection status: enabled."
    public static func sip(_ output: String) -> Bool? {
        let s = output.lowercased()
        guard s.contains("integrity protection status") else { return nil }
        if s.contains("status: enabled") { return true }
        if s.contains("status: disabled") || s.contains("custom configuration") { return false }
        return nil
    }

    /// `fdesetup status`: "FileVault is On." / "FileVault is Off."
    public static func fileVault(_ output: String) -> Bool? {
        let s = output.lowercased()
        if s.contains("filevault is on") || s.contains("encryption in progress") { return true }
        if s.contains("filevault is off") || s.contains("decryption in progress") { return false }
        return nil
    }

    /// `socketfilterfw --getglobalstate`: "Firewall is enabled. (State = 1)"
    public static func firewall(_ output: String) -> Bool? {
        let s = output.lowercased()
        if s.contains("firewall is enabled") || s.contains("state = 1") || s.contains("state = 2") { return true }
        if s.contains("firewall is disabled") || s.contains("state = 0") { return false }
        return nil
    }

    /// `spctl --status`: "assessments enabled" / "assessments disabled"
    public static func gatekeeper(_ output: String) -> Bool? {
        let s = output.lowercased()
        if s.contains("assessments enabled") { return true }
        if s.contains("assessments disabled") { return false }
        return nil
    }
}

/// /Library/Receipts/InstallHistory.plist: the newest macOS update.
public enum InstallHistory {
    public static let path = "/Library/Receipts/InstallHistory.plist"

    /// Newest entry whose name is a macOS update or upgrade (security responses included).
    public static func lastMacOSUpdate(_ entries: [[String: Any]]) -> (date: Date, name: String)? {
        entries.compactMap { e -> (Date, String)? in
            guard let name = e["displayName"] as? String, let date = e["date"] as? Date else { return nil }
            let lower = name.lowercased()
            let process = (e["processName"] as? String ?? "").lowercased()
            let isOS = lower.hasPrefix("macos") || lower.contains("security response") || lower.contains("background security")
            guard isOS, process.isEmpty || process.contains("softwareupdate") || process.contains("installer") || process.contains("install") else { return nil }
            return (date, name)
        }.max { $0.0 < $1.0 }.map { (date: $0.0, name: $0.1) }
    }

    public static func read(path: String = InstallHistory.path) -> (date: Date, name: String)? {
        guard let data = FileManager.default.contents(atPath: path),
              let list = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [[String: Any]] else { return nil }
        return lastMacOSUpdate(list)
    }
}

/// macOS versions this build of the app knows about (no network). Apple ships security updates for the
/// current major release and the two before it.
public enum MacOSSupport {
    /// Newest major version this table knows.
    public static let latestKnownMajor = 27
    /// Majors that still receive security updates (as of this build).
    public static let supportedMajors: Set<Int> = [27, 26, 15]
    public static let names: [Int: String] = [11: "Big Sur", 12: "Monterey", 13: "Ventura", 14: "Sonoma", 15: "Sequoia", 26: "Tahoe", 27: ""]

    public enum Status: Equatable { case current, supported, unsupported, newer }

    public static func status(major: Int) -> Status {
        if major > latestKnownMajor { return .newer }
        if major == latestKnownMajor { return .current }
        return supportedMajors.contains(major) ? .supported : .unsupported
    }

    public static func marketingName(major: Int) -> String? {
        guard let n = names[major], !n.isEmpty else { return nil }
        return n
    }
}

/// Bundled table of Apple silicon model identifiers. Fallback when IODeviceTree has no product-name.
public enum ModelTable {
    public static let names: [String: String] = [
        "MacBookAir10,1": "MacBook Air (M1, 2020)",
        "MacBookPro17,1": "MacBook Pro (13-inch, M1, 2020)",
        "Macmini9,1": "Mac mini (M1, 2020)",
        "iMac21,1": "iMac (24-inch, M1, 2021)",
        "iMac21,2": "iMac (24-inch, M1, 2021)",
        "MacBookPro18,1": "MacBook Pro (16-inch, 2021)",
        "MacBookPro18,2": "MacBook Pro (16-inch, 2021)",
        "MacBookPro18,3": "MacBook Pro (14-inch, 2021)",
        "MacBookPro18,4": "MacBook Pro (14-inch, 2021)",
        "Mac13,1": "Mac Studio (2022)",
        "Mac13,2": "Mac Studio (2022)",
        "Mac14,2": "MacBook Air (M2, 2022)",
        "Mac14,7": "MacBook Pro (13-inch, M2, 2022)",
        "Mac14,3": "Mac mini (2023)",
        "Mac14,12": "Mac mini (2023)",
        "Mac14,5": "MacBook Pro (14-inch, 2023)",
        "Mac14,9": "MacBook Pro (14-inch, 2023)",
        "Mac14,6": "MacBook Pro (16-inch, 2023)",
        "Mac14,10": "MacBook Pro (16-inch, 2023)",
        "Mac14,15": "MacBook Air (15-inch, M2, 2023)",
        "Mac14,13": "Mac Studio (2023)",
        "Mac14,14": "Mac Studio (2023)",
        "Mac14,8": "Mac Pro (2023)",
        "Mac15,3": "MacBook Pro (14-inch, Nov 2023)",
        "Mac15,6": "MacBook Pro (14-inch, Nov 2023)",
        "Mac15,8": "MacBook Pro (14-inch, Nov 2023)",
        "Mac15,10": "MacBook Pro (14-inch, Nov 2023)",
        "Mac15,7": "MacBook Pro (16-inch, Nov 2023)",
        "Mac15,9": "MacBook Pro (16-inch, Nov 2023)",
        "Mac15,11": "MacBook Pro (16-inch, Nov 2023)",
        "Mac15,4": "iMac (24-inch, 2023)",
        "Mac15,5": "iMac (24-inch, 2023)",
        "Mac15,12": "MacBook Air (13-inch, M3, 2024)",
        "Mac15,13": "MacBook Air (15-inch, M3, 2024)",
        "Mac15,14": "Mac Studio (2025)",
        "Mac16,1": "MacBook Pro (14-inch, M4, 2024)",
        "Mac16,6": "MacBook Pro (14-inch, 2024)",
        "Mac16,8": "MacBook Pro (14-inch, 2024)",
        "Mac16,5": "MacBook Pro (16-inch, 2024)",
        "Mac16,7": "MacBook Pro (16-inch, 2024)",
        "Mac16,2": "iMac (24-inch, 2024)",
        "Mac16,3": "iMac (24-inch, 2024)",
        "Mac16,10": "Mac mini (2024)",
        "Mac16,11": "Mac mini (2024)",
        "Mac16,12": "MacBook Air (13-inch, M4, 2025)",
        "Mac16,13": "MacBook Air (15-inch, M4, 2025)",
        "Mac16,9": "Mac Studio (2025)",
    ]

    /// Marketing name: IORegistry product-name first, then the table, then system_profiler's machine name
    /// with the identifier, then the identifier alone.
    public static func marketingName(identifier: String?, productName: String?, machineName: String?) -> String? {
        if let p = productName?.trimmingCharacters(in: .whitespaces), !p.isEmpty { return p }
        if let id = identifier, let n = names[id] { return n }
        if let m = machineName, let id = identifier { return "\(m) (\(id))" }
        return machineName ?? identifier
    }
}

/// Chip facts that are not exposed by an API (Neural Engine core count is 16 on every M-series chip so far).
public enum ChipFacts {
    public static func neuralEngineCores(chipName: String) -> Int? {
        let n = chipName.lowercased()
        guard n.contains("apple m") else { return nil }
        return n.contains("ultra") ? 32 : 16
    }

    /// "Apple M4 Pro" -> ("M4", "Pro"); used for the drawing's engraving.
    public static func shortName(_ chipName: String) -> String {
        chipName.replacingOccurrences(of: "Apple ", with: "").trimmingCharacters(in: .whitespaces)
    }
}
