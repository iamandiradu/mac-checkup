import Foundation

/// A kernel extension named in a panic backtrace.
public struct PanicKext: Equatable, Sendable, Hashable {
    public var bundleID: String
    public var version: String?
    public var isThirdParty: Bool { !bundleID.hasPrefix("com.apple.") }
}

/// Fields read from a panic report. The raw text is always kept so nothing is lost when Apple
/// changes the format.
public struct PanicInfo: Equatable, Sendable {
    public var panicString: String
    /// Text after "panic(cpu N caller 0x…): ".
    public var reason: String
    public var cpu: Int?
    public var panickedTask: String?
    public var panickedPID: Int?
    public var kextsInBacktrace: [PanicKext] = []
    public var lastStartedKext: String?
    public var osVersion: String?
    public var kernelVersion: String?
    public var iBootVersion: String?
    public var secureBoot: String?
    public var date: Date?
    public var productVersion: String?

    public var thirdPartyKexts: [PanicKext] { kextsInBacktrace.filter(\.isThirdParty) }

    /// One-line short form of the reason for list rows.
    public var shortReason: String {
        let firstLine = reason.split(separator: "\n").first.map(String.init) ?? reason
        return firstLine.count > 120 ? String(firstLine.prefix(117)) + "…" : firstLine
    }
}

public enum PanicParser {
    /// Accepts a `.panic`/`.ips` file (JSON header + body with `panicString`) or legacy plain text.
    public static func parse(_ text: String) -> PanicInfo? {
        var panicText: String?
        var date: Date?
        var product: String?
        if let ips = IPSParser.parse(text) {
            panicText = ips.panicString
            date = ips.timestamp
            product = ips.osVersion
        }
        if panicText == nil, let r = text.range(of: "panic(") {
            panicText = String(text[r.lowerBound...])
        }
        guard let ps = panicText, !ps.isEmpty else { return nil }
        var info = parseString(ps)
        info.date = date
        info.productVersion = product
        return info
    }

    /// Parses the panic string itself (pure, tolerant).
    public static func parseString(_ ps: String) -> PanicInfo {
        var info = PanicInfo(panicString: ps, reason: "")
        // panic(cpu 4 caller 0xfffffe0028f4c2a4): <reason>
        if let m = firstMatch(#"panic\(cpu (\d+) caller 0x[0-9a-fA-F]+\):\s*(.*)"#, in: ps) {
            info.cpu = Int(m[1])
            info.reason = m[2].trimmingCharacters(in: .whitespaces)
        } else if let m = firstMatch(#"panic\([^)]*\):\s*(.*)"#, in: ps) {
            info.reason = m[1].trimmingCharacters(in: .whitespaces)
        } else {
            info.reason = ps.split(separator: "\n").first.map(String.init) ?? ps
        }
        // Some reasons continue on the following lines (watchdog service line). Keep only the first.
        if let m = firstMatch(#"Panicked task 0x[0-9a-fA-F]+:.*?pid (\d+):\s*(\S[^\n]*)"#, in: ps) {
            info.panickedPID = Int(m[1])
            info.panickedTask = m[2].trimmingCharacters(in: .whitespaces)
        }
        info.osVersion = lineValue("OS version:", in: ps)
        info.kernelVersion = lineValue("Kernel version:", in: ps)
        info.iBootVersion = lineValue("iBoot version:", in: ps)
        info.secureBoot = lineValue("secure boot?:", in: ps)
        if let m = firstMatch(#"last started kext at \d+:\s*(\S+)"#, in: ps) { info.lastStartedKext = m[1] }
        info.kextsInBacktrace = kexts(in: ps)
        return info
    }

    /// Bundle ids listed under "Kernel Extensions in backtrace:" (dependency lines are skipped).
    static func kexts(in ps: String) -> [PanicKext] {
        guard let r = ps.range(of: "Kernel Extensions in backtrace:") else { return [] }
        var out: [PanicKext] = []
        var seen = Set<String>()
        for raw in ps[r.upperBound...].split(separator: "\n", omittingEmptySubsequences: false).dropFirst() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { if out.isEmpty { continue } else { break } }
            if line.hasPrefix("dependency:") { continue }
            guard let m = firstMatch(#"^([A-Za-z0-9_.\-]+)\(([^)]*)\)"#, in: line) else { break }
            if seen.insert(m[1]).inserted { out.append(PanicKext(bundleID: m[1], version: m[2].isEmpty ? nil : m[2])) }
        }
        return out
    }

    static func lineValue(_ prefix: String, in text: String) -> String? {
        for raw in text.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix(prefix) {
                let v = line.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
                return v.isEmpty ? nil : v
            }
        }
        return nil
    }

    static func firstMatch(_ pattern: String, in text: String) -> [String]? {
        guard let re = try? NSRegularExpression(pattern: pattern, options: []) else { return nil }
        let ns = text as NSString
        guard let m = re.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return (0..<m.numberOfRanges).map { i in
            let r = m.range(at: i)
            return r.location == NSNotFound ? "" : ns.substring(with: r)
        }
    }
}
