import Foundation
import SystemConfiguration
import CheckupCore

/// Builds the diagnostic package (OV-12): every selected module contribution writes its files into a temporary
/// folder, text files are redacted when asked, and the folder is zipped with `ditto`. The temporary folder is
/// always removed afterwards.
public enum PackageBuilder {
    public struct Options {
        public var selected: Set<String>
        public var redact: Bool
        /// Destination folder, or the full .zip file URL.
        public var destination: URL
        public init(selected: Set<String>, redact: Bool, destination: URL) {
            self.selected = selected; self.redact = redact; self.destination = destination
        }
    }

    public enum PackageError: LocalizedError {
        case nothingSelected
        case zipFailed(String)
        public var errorDescription: String? {
            switch self {
            case .nothingSelected: return L.s("sysinfo.pkg.errNothing", "Select at least one item.")
            case .zipFailed(let detail): return L.s("sysinfo.pkg.errZip", "The ZIP file could not be created: {0}", detail)
            }
        }
    }

    /// Per-contribution time limit; a contribution that runs longer is skipped with a note.
    public static var contributionTimeout: TimeInterval = 120

    /// "MacCheckup_Diag_yyyy-MM-dd.zip"
    public static func fileName(date: Date = Date()) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return "MacCheckup_Diag_\(f.string(from: date)).zip"
    }

    /// A free file name in `folder` ("…_2.zip" when the day's package already exists).
    public static func uniqueURL(in folder: URL, name: String, exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }) -> URL {
        var url = folder.appendingPathComponent(name)
        var n = 2
        let base = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        while exists(url) {
            url = folder.appendingPathComponent("\(base)_\(n).\(ext)")
            n += 1
        }
        return url
    }

    public static func build(_ options: Options, progress: @escaping (Double, String) -> Void) async throws -> URL {
        try await build(options, contributions: ModuleRegistry.shared.diagnostics, progress: progress)
    }

    /// `progress(fraction, contribution id)`; the id is "" for the final ZIP step.
    public static func build(_ options: Options, contributions all: [DiagnosticContribution], progress: @escaping (Double, String) -> Void) async throws -> URL {
        let chosen = all.filter { options.selected.contains($0.id) }
        guard !chosen.isEmpty else { throw PackageError.nothingSelected }
        let fm = FileManager.default
        let date = Date()
        let folderName = (fileName(date: date) as NSString).deletingPathExtension
        let temp = fm.temporaryDirectory.appendingPathComponent("maccheckup-diag-\(UUID().uuidString)")
        let root = temp.appendingPathComponent(folderName)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: temp) }

        var skipped: [String] = []
        for (i, c) in chosen.enumerated() {
            try Task.checkCancellation()
            progress(Double(i) / Double(chosen.count + 1), c.id)
            let finished = await runWithTimeout(contributionTimeout) { await c.produce(root, options.redact) }
            if !finished { skipped.append(c.title()) }
            AppLog.info("diagnostic package: \(c.id) \(finished ? "done" : "timed out")")
        }
        try readme(included: chosen.map { $0.title() }, skipped: skipped, redacted: options.redact, date: date)
            .write(to: root.appendingPathComponent("README.txt"), atomically: true, encoding: .utf8)
        if options.redact { redactFolder(root, secrets: .current()) }
        try Task.checkCancellation()

        progress(Double(chosen.count) / Double(chosen.count + 1), "")
        let zip: URL
        if options.destination.pathExtension.lowercased() == "zip" {
            zip = options.destination
            try? fm.removeItem(at: zip)
        } else {
            try fm.createDirectory(at: options.destination, withIntermediateDirectories: true)
            zip = uniqueURL(in: options.destination, name: fileName(date: date))
        }
        let r = await CommandRunner.run("/usr/bin/ditto", ["-c", "-k", "--sequesterRsrc", "--keepParent", root.path, zip.path], timeout: 300)
        guard r.ok, fm.fileExists(atPath: zip.path) else { throw PackageError.zipFailed(r.stderr.isEmpty ? "ditto \(r.exitCode)" : r.stderr) }
        progress(1, "")
        ActivityLog.shared.add(tool: L.s("sysinfo.window.diagnostic-package", "Generate Diagnostic Package"), note: zip.lastPathComponent)
        return zip
    }

    /// Runs `work` and returns false when it did not finish in time (the work keeps running detached).
    static func runWithTimeout(_ seconds: TimeInterval, _ work: @escaping @Sendable () async -> Void) async -> Bool {
        await withTaskGroup(of: Bool.self) { group in
            group.addTask { await work(); return true }
            group.addTask { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)); return false }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }
    }

    static func readme(included: [String], skipped: [String], redacted: Bool, date: Date) -> String {
        var l: [String] = [
            "Mac Checkup " + AppVersion.display + " · " + L.s("sysinfo.window.diagnostic-package", "Generate Diagnostic Package"),
            Format.date(date, time: true),
        ]
        l += Branding.current.textLines
        l.append("")
        l.append(L.s("sysinfo.pkg.readmeContents", "Contents:"))
        l += included.map { "- " + $0 }
        if !skipped.isEmpty {
            l.append("")
            l.append(L.s("sysinfo.pkg.readmeSkipped", "Skipped because they took too long:"))
            l += skipped.map { "- " + $0 }
        }
        l.append("")
        l.append(redacted
                 ? L.s("sysinfo.pkg.readmeRedacted", "Personal details were removed: user name, computer name, serial numbers, MAC and IP addresses and the Wi-Fi name are replaced by placeholders such as <serial>.")
                 : L.s("sysinfo.pkg.readmePrivacy", "Privacy: these files contain serial numbers, the computer and user name, MAC and IP addresses and possibly the Wi-Fi name. Share them only with people you trust."))
        l.append(L.s("sysinfo.pkg.readmeAI", "You can give this ZIP to a technician or upload it to an AI assistant to help find the cause of a problem."))
        return l.joined(separator: "\n") + "\n"
    }

    // MARK: redaction

    public struct Secrets: Sendable {
        public var userNames: [String]
        public var hostNames: [String]
        public var serials: [String]
        public var extra: [String]

        public static func current() -> Secrets {
            let inv = InventoryStore.shared.inventory
            var hosts: [String] = []
            if let n = SCDynamicStoreCopyComputerName(nil, nil) as String? { hosts.append(n) }
            if let n = SCDynamicStoreCopyLocalHostName(nil) as String? { hosts.append(n); hosts.append(n + ".local") }
            var buf = [CChar](repeating: 0, count: 256)
            if gethostname(&buf, buf.count) == 0 { hosts.append(String(cString: buf)) }
            var serials = inv?.serials ?? []
            if let s = IORegistry.platformExpertString("IOPlatformSerialNumber") { serials.append(s) }
            if let s = IORegistry.platformExpertString("IOPlatformUUID") { serials.append(s) }
            return Secrets(userNames: [NSUserName(), NSFullUserName()], hostNames: hosts, serials: serials,
                           extra: [inv?.wifi?.ssid].compactMap { $0 })
        }
    }

    /// Pure: removes the user name, host names, serial numbers, MAC and IP addresses from `text`.
    public static func redact(_ text: String, userName: String, hostName: String, serials: [String]) -> String {
        redact(text, secrets: Secrets(userNames: [userName], hostNames: [hostName], serials: serials, extra: []))
    }

    public static func redact(_ text: String, secrets: Secrets) -> String {
        var s = text
        // All literal secrets together, longest first, so "Jane's MacBook (FAKESER1)" is replaced as a whole
        // before its parts.
        var pairs: [(String, String)] = []
        func add(_ list: [String], _ token: String, minLength: Int) {
            for v in list.map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) }) where v.count >= minLength { pairs.append((v, token)) }
        }
        add(secrets.serials, "<serial>", minLength: 6)
        add(secrets.hostNames, "<host>", minLength: 3)
        add(secrets.extra, "<wifi>", minLength: 2)
        add(secrets.userNames, "<user>", minLength: 3)
        var seen = Set<String>()
        for (v, token) in pairs.sorted(by: { $0.0.count > $1.0.count }) where seen.insert(v.lowercased()).inserted {
            s = s.replacingOccurrences(of: v, with: token, options: [.caseInsensitive])
        }
        s = regexReplace(s, pattern: #"(?<![0-9A-Fa-f:])(?:[0-9A-Fa-f]{2}[\-:]){5}[0-9A-Fa-f]{2}(?![0-9A-Fa-f:])"#, with: "<mac>")
        s = regexReplace(s, pattern: #"(?<![\d.])((25[0-5]|2[0-4]\d|1?\d?\d)\.){3}(25[0-5]|2[0-4]\d|1?\d?\d)(?![\d.])"#) { ip in
            (ip == "127.0.0.1" || ip == "0.0.0.0" || ip.hasPrefix("255.")) ? ip : "<ip>"
        }
        // IPv6: needs "::" or at least 5 groups so times like 14:03:11 stay untouched.
        s = regexReplace(s, pattern: #"(?<![0-9A-Za-z:])(?:[0-9A-Fa-f]{0,4}:){2,7}[0-9A-Fa-f]{0,4}(?:%[A-Za-z0-9]+)?(?![0-9A-Za-z:])"#) { m in
            let core = m.split(separator: "%").first.map(String.init) ?? m
            let groups = core.split(separator: ":", omittingEmptySubsequences: false).count
            guard core.contains("::") || groups >= 5 else { return m }
            guard core.contains(where: { $0.isHexDigit }) else { return m }
            if core == "::1" { return m }
            return "<ip>"
        }
        return s
    }

    static func regexReplace(_ s: String, pattern: String, with token: String) -> String {
        regexReplace(s, pattern: pattern) { _ in token }
    }

    static func regexReplace(_ s: String, pattern: String, transform: (String) -> String) -> String {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return s }
        let ns = s as NSString
        var out = ""
        var last = 0
        for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            out += transform(ns.substring(with: m.range))
            last = m.range.location + m.range.length
        }
        out += ns.substring(from: last)
        return out
    }

    static var maxRedactBytes = 64 * 1024 * 1024

    /// Redacts every UTF-8 text file under `folder` (binary files are left alone) and renames files
    /// whose names contain a secret.
    static func redactFolder(_ folder: URL, secrets: Secrets) {
        let fm = FileManager.default
        guard let e = fm.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey]) else { return }
        for case let url as URL in e {
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
            if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > maxRedactBytes {
                // Too large to check: leave it out rather than risk personal details in the package.
                let safeName = redact(url.lastPathComponent, secrets: secrets).replacingOccurrences(of: "<", with: "").replacingOccurrences(of: ">", with: "")
                try? fm.removeItem(at: url)
                try? (L.s("sysinfo.pkg.tooLarge", "{0} was left out: it is too large to remove personal details from.", safeName) + "\n")
                    .write(to: url.deletingLastPathComponent().appendingPathComponent(safeName + ".removed.txt"), atomically: true, encoding: .utf8)
                continue
            }
            if let data = try? Data(contentsOf: url), let text = String(data: data, encoding: .utf8) {
                let cleaned = redact(text, secrets: secrets)
                if cleaned != text { try? cleaned.write(to: url, atomically: true, encoding: .utf8) }
            }
            let name = url.lastPathComponent
            let cleanName = redact(name, secrets: secrets).replacingOccurrences(of: "<", with: "").replacingOccurrences(of: ">", with: "")
            if cleanName != name { try? fm.moveItem(at: url, to: url.deletingLastPathComponent().appendingPathComponent(cleanName)) }
        }
    }
}
