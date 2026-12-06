import Foundation

public struct CommandResult: Sendable {
    public var exitCode: Int32
    public var stdout: String
    public var stderr: String
    public var timedOut: Bool
    /// Output was cut at the byte cap.
    public var truncated: Bool
    /// The executable could not be started (missing binary, permission).
    public var launchFailed: Bool
    /// Admin runs only: the user dismissed the password dialog.
    public var cancelledByUser: Bool

    public var ok: Bool { exitCode == 0 && !timedOut && !launchFailed }

    public init(exitCode: Int32 = 0, stdout: String = "", stderr: String = "", timedOut: Bool = false,
                truncated: Bool = false, launchFailed: Bool = false, cancelledByUser: Bool = false) {
        self.exitCode = exitCode; self.stdout = stdout; self.stderr = stderr; self.timedOut = timedOut
        self.truncated = truncated; self.launchFailed = launchFailed; self.cancelledByUser = cancelledByUser
    }
}

/// Runs external tools. Always pass absolute executable paths and an argument ARRAY (no shell),
/// so user input can never be interpreted as shell syntax.
public enum CommandRunner {
    /// Runs a tool and collects its output.
    /// - Parameters:
    ///   - timeout: seconds; the process gets SIGTERM, then SIGKILL 2 s later.
    ///   - maxOutputBytes: cap per stream; output beyond it is dropped and `truncated` is set.
    public static func run(_ executable: String, _ arguments: [String] = [], timeout: TimeInterval = 30,
                           maxOutputBytes: Int = 8 * 1024 * 1024, environment: [String: String]? = nil,
                           stdin: Data? = nil, currentDirectory: URL? = nil) async -> CommandResult {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .utility).async {
                cont.resume(returning: runSync(executable, arguments, timeout: timeout, maxOutputBytes: maxOutputBytes,
                                               environment: environment, stdin: stdin, currentDirectory: currentDirectory))
            }
        }
    }

    /// Blocking variant for code that is already off the main thread.
    public static func runSync(_ executable: String, _ arguments: [String] = [], timeout: TimeInterval = 30,
                               maxOutputBytes: Int = 8 * 1024 * 1024, environment: [String: String]? = nil,
                               stdin: Data? = nil, currentDirectory: URL? = nil) -> CommandResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        if let environment {
            process.environment = ProcessInfo.processInfo.environment.merging(environment) { _, new in new }
        }
        if let currentDirectory { process.currentDirectoryURL = currentDirectory }
        let outPipe = Pipe(), errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        let inPipe: Pipe? = stdin == nil ? nil : Pipe()
        process.standardInput = inPipe ?? FileHandle.nullDevice

        let lock = NSLock()
        var outData = Data(), errData = Data()
        var truncated = false
        let group = DispatchGroup()
        func collect(_ pipe: Pipe, into keyPath: ReferenceWritableKeyPath<Box, Data>, box: Box) {
            group.enter()
            pipe.fileHandleForReading.readabilityHandler = { h in
                let chunk = h.availableData
                if chunk.isEmpty {
                    h.readabilityHandler = nil
                    group.leave()
                    return
                }
                lock.lock()
                let room = maxOutputBytes - box[keyPath: keyPath].count
                if room > 0 { box[keyPath: keyPath].append(chunk.prefix(room)) }
                if chunk.count > room { box.truncated = true }
                lock.unlock()
            }
        }
        let box = Box()
        collect(outPipe, into: \.out, box: box)
        collect(errPipe, into: \.err, box: box)

        do { try process.run() } catch {
            outPipe.fileHandleForReading.readabilityHandler = nil
            errPipe.fileHandleForReading.readabilityHandler = nil
            return CommandResult(exitCode: -1, stderr: error.localizedDescription, launchFailed: true)
        }
        if let inPipe, let stdin {
            inPipe.fileHandleForWriting.write(stdin)
            try? inPipe.fileHandleForWriting.close()
        }
        var timedOut = false
        let timer = DispatchWorkItem {
            guard process.isRunning else { return }
            timedOut = true
            process.terminate()
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timer)
        process.waitUntilExit()
        timer.cancel()
        _ = group.wait(timeout: .now() + 2)
        lock.lock()
        outData = box.out; errData = box.err; truncated = box.truncated
        lock.unlock()
        return CommandResult(exitCode: process.terminationStatus,
                             stdout: String(decoding: outData, as: UTF8.self),
                             stderr: String(decoding: errData, as: UTF8.self),
                             timedOut: timedOut, truncated: truncated)
    }

    private final class Box { var out = Data(); var err = Data(); var truncated = false }

    /// Streams stdout line by line (for long tools: diskutil verifyVolume, log show, traceroute).
    /// Cancelling the consuming task terminates the process. The stream ends when the process exits.
    public static func stream(_ executable: String, _ arguments: [String] = [], timeout: TimeInterval = 600,
                              mergeStderr: Bool = true) -> AsyncStream<String> {
        AsyncStream { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = mergeStderr ? pipe : FileHandle.nullDevice
            process.standardInput = FileHandle.nullDevice
            var buffer = Data()
            pipe.fileHandleForReading.readabilityHandler = { h in
                let chunk = h.availableData
                if chunk.isEmpty {
                    h.readabilityHandler = nil
                    if !buffer.isEmpty { continuation.yield(String(decoding: buffer, as: UTF8.self)) }
                    continuation.finish()
                    return
                }
                buffer.append(chunk)
                while let nl = buffer.firstIndex(of: 0x0A) {
                    let line = buffer[buffer.startIndex..<nl]
                    continuation.yield(String(decoding: line, as: UTF8.self))
                    buffer.removeSubrange(buffer.startIndex...nl)
                }
            }
            continuation.onTermination = { _ in if process.isRunning { process.terminate() } }
            do { try process.run() } catch {
                pipe.fileHandleForReading.readabilityHandler = nil
                continuation.finish()
                return
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                if process.isRunning { process.terminate() }
            }
        }
    }

    /// Quotes one argument for /bin/sh (single quotes, embedded quotes escaped).
    public static func shellQuote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Builds a shell command line from an executable and arguments, quoting each part.
    public static func shellCommand(_ executable: String, _ arguments: [String]) -> String {
        ([executable] + arguments).map(shellQuote).joined(separator: " ")
    }

    /// Escapes text for use inside an AppleScript string literal.
    public static func appleScriptQuote(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    /// Runs ONE shell script as root through the standard macOS password dialog
    /// (`do shell script … with administrator privileges`). Batch all privileged steps of a user
    /// action into one script so there is one prompt. Build the script with `shellCommand`/`shellQuote`.
    /// Never put passwords or secrets in the script. The exact script must have been shown to or
    /// confirmed by the user before calling this.
    public static func runAdmin(script: String, prompt: String? = nil, timeout: TimeInterval = 300) async -> CommandResult {
        var source = "do shell script \(appleScriptQuote(script))"
        if let prompt { source += " with prompt \(appleScriptQuote(prompt))" }
        source += " with administrator privileges"
        AppLog.info("admin command requested: \(script.prefix(400))")
        var r = await run("/usr/bin/osascript", ["-e", source], timeout: timeout)
        if !r.ok, r.stderr.contains("-128") || r.stderr.localizedCaseInsensitiveContains("User canceled") {
            r.cancelledByUser = true
        }
        return r
    }

    /// Runs AppleScript source without elevation (Finder / System Events automation; may show a consent prompt).
    public static func runAppleScript(_ source: String, timeout: TimeInterval = 60) async -> CommandResult {
        await run("/usr/bin/osascript", ["-e", source], timeout: timeout)
    }

    /// True when the current user is in the admin group (needed for `log show`, system DiagnosticReports).
    public static let isAdminUser: Bool = {
        var groups = [gid_t](repeating: 0, count: 64)
        let n = getgroups(64, &groups)
        guard n > 0, let admin = getgrnam("admin") else { return false }
        return groups.prefix(Int(n)).contains(admin.pointee.gr_gid)
    }()
}
