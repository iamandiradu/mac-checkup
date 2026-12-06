import Foundation

/// Single source for the version string shown in About, Settings, reports and the log.
public enum AppVersion {
    public static let fallbackVersion = "0.1.1"
    public static var version: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? fallbackVersion
    }
    public static var build: String {
        (Bundle.main.infoDictionary?["CFBundleVersion"] as? String) ?? "dev"
    }
    public static var buildDate: String? { Bundle.main.infoDictionary?["MCBuildDate"] as? String }
    public static var display: String { "\(version) (\(build))" }
    /// True when running from a real .app bundle (needed for notifications, login item, TCC prompts).
    public static var isBundled: Bool {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }
    /// GitHub repository used by "Check for updates" ("owner/name"); empty = unconfigured, the check refuses to run.
    public static let updateRepository = "iamandiradu/mac-checkup"

    /// Compares two semantic versions ignoring a pre-release suffix. Returns <0, 0, >0.
    public static func compare(_ a: String, _ b: String) -> Int {
        func parts(_ s: String) -> [Int] {
            let core = s.trimmingCharacters(in: CharacterSet(charactersIn: "vV ")).split(separator: "-").first.map(String.init) ?? s
            return core.split(separator: ".").map { Int($0) ?? 0 }
        }
        let pa = parts(a), pb = parts(b)
        for i in 0..<max(pa.count, pb.count) {
            let x = i < pa.count ? pa[i] : 0, y = i < pb.count ? pb[i] : 0
            if x != y { return x < y ? -1 : 1 }
        }
        return 0
    }
}
