import Foundation
import Combine
import AppKit
import CheckupCore

public enum FanPreset: Equatable, Codable, Sendable {
    case automatic, quiet, balanced, maximum
    /// Fraction (0…1 between the fan's minimum and maximum) per fan index.
    case custom([Int: Double])

    var name: String {
        switch self {
        case .automatic: "automatic"
        case .quiet: "quiet"
        case .balanced: "balanced"
        case .maximum: "maximum"
        case .custom: "custom"
        }
    }

    var label: String {
        switch self {
        case .automatic: L.s("thermal.fan.preset.auto", "Automatic")
        case .quiet: L.s("thermal.fan.preset.quiet", "Quiet")
        case .balanced: L.s("thermal.fan.preset.medium", "Medium")
        case .maximum: L.s("thermal.fan.preset.max", "Maximum")
        case .custom: L.s("thermal.fan.preset.custom", "Custom")
        }
    }

    /// Fraction for one fan (nil = automatic).
    func fraction(for index: Int) -> Double? {
        switch self {
        case .automatic: nil
        case .quiet: 0
        case .balanced: 0.5
        case .maximum: 1
        case .custom(let m): m[index] ?? 0.5
        }
    }
}

/// Fan control. Reading is unprivileged (SensorHub fans). Writing SMC keys needs root: every apply is ONE
/// admin prompt that re-runs this app as `--helper thermal-stress fan …` (see `FanHelper`). Automatic mode is
/// restored on preset Automatic, at test end, at quit, at next launch after a crash and at the critical limit.
@MainActor
public final class FanController: ObservableObject {
    public static let shared = FanController()
    public static let journalKind = "thermal-stress.fan"
    static let journalKey = "thermal-stress.fan.mode"

    @Published public private(set) var fans: [FanReading] = []
    @Published public private(set) var manual = false
    @Published private(set) var preset: FanPreset = .automatic
    @Published private(set) var busy = false
    /// Firmware refused manual mode: the window stays read-only and says so.
    @Published private(set) var writeRejected = false
    @Published private(set) var lastMessage: String?
    /// Thermal safety: return to automatic when the CPU or GPU reaches this temperature (°C).
    @Published var safetyEnabled: Bool { didSet { SettingsStore.shared.setValue("thermal-stress.fan.safety", safetyEnabled) } }
    @Published var safetyLimit: Double { didSet { SettingsStore.shared.setValue("thermal-stress.fan.safetyLimit", safetyLimit) } }

    private var sub: AnyCancellable?
    private var wakeObserver: NSObjectProtocol?
    /// When the user last cancelled an automatic-restore prompt; the safety check waits before asking again.
    private var restoreDeclinedAt: Date?
    nonisolated static let safetyRetryInterval: TimeInterval = 60

    private init() {
        safetyEnabled = SettingsStore.shared.value("thermal-stress.fan.safety", default: true)
        safetyLimit = SettingsStore.shared.value("thermal-stress.fan.safetyLimit", default: 95.0)
        manual = ChangeJournal.shared.record(forKey: Self.journalKey) != nil
        sub = SensorHub.shared.$latest.compactMap { $0 }.receive(on: RunLoop.main).sink { [weak self] s in
            MainActor.assumeIsolated { self?.handle(s) }
        }
        // Manual mode does not survive sleep reliably: return to automatic after wake.
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                if FanController.shared.manual { Task { _ = await FanController.shared.restoreAutomatic() } }
            }
        }
    }

    /// Pure: target RPM for a fraction between the fan's min and max (a target below the minimum is impossible).
    public nonisolated static func rpm(for fraction: Double, min: Double, max: Double) -> Double {
        let f = Swift.min(1, Swift.max(0, fraction.isFinite ? fraction : 0))
        let lo = Swift.min(min, max), hi = Swift.max(min, max)
        return (lo + f * (hi - lo)).rounded()
    }

    /// Helper arguments for a preset (pure, unit-tested). Automatic → one "fan auto" call.
    nonisolated static func helperCalls(for preset: FanPreset, fans: [FanReading]) -> [[String]] {
        if preset == .automatic { return [["fan", "auto"]] }
        return fans.compactMap { f in
            guard let lo = f.minRPM, let hi = f.maxRPM, hi > 0, let frac = preset.fraction(for: f.index) else { return nil }
            return ["fan", "set", String(f.index), String(Int(rpm(for: frac, min: lo, max: hi)))]
        }
    }

    /// One shell script for all calls (one password prompt).
    nonisolated static func script(for calls: [[String]]) -> String {
        calls.map { PrivilegedHelper.command(module: ThermalModule.id, arguments: $0) }.joined(separator: " && ")
    }

    /// Script for a manual preset: if any write is refused, the same root shell returns every fan to automatic
    /// before failing, so a half-applied manual mode can never stay behind (no second prompt needed).
    nonisolated static func applyScript(for calls: [[String]]) -> String {
        let auto = PrivilegedHelper.command(module: ThermalModule.id, arguments: ["fan", "auto"])
        return "{ \(script(for: calls)) ; } || { \(auto) ; exit 1 ; }"
    }

    /// Pure: may the safety check ask for the admin password now? (No prompt storm after a cancel.)
    nonisolated static func safetyMayPrompt(declinedAt: Date?, now: Date) -> Bool {
        guard let d = declinedAt else { return true }
        return now.timeIntervalSince(d) >= safetyRetryInterval
    }

    var canControl: Bool { !fans.isEmpty && fans.contains { $0.maxRPM != nil } && !writeRejected }

    private func handle(_ s: SensorSnapshot) {
        if s.fans != fans { fans = s.fans }
        guard manual, !busy else { return }
        // Critical limit always wins; the optional safety limit returns to automatic earlier.
        let hottest = [s.cpuTemp, s.gpuTemp].compactMap { $0 }.max() ?? 0
        let critical = min(ThermalLimits.cpu.critical, ThermalLimits.gpu.critical)
        if hottest >= critical || (safetyEnabled && hottest >= safetyLimit),
           Self.safetyMayPrompt(declinedAt: restoreDeclinedAt, now: Date()) {
            lastMessage = L.s("thermal.fan.safety.done", "The temperature reached {0}: the fans went back to automatic so macOS can cool the Mac.", Format.temperature(hottest))
            Task { _ = await restoreAutomatic() }
        }
    }

    /// Applies a preset to every fan. The window confirms before calling this.
    public func apply(preset: FanPreset) async -> Bool {
        if preset == .automatic { return await restoreAutomatic() }
        let calls = Self.helperCalls(for: preset, fans: fans)
        guard !calls.isEmpty else { return false }
        busy = true; defer { busy = false }
        let script = Self.applyScript(for: calls)
        _ = ChangeJournal.shared.record(ChangeRecord(key: Self.journalKey, module: ThermalModule.id, kind: Self.journalKind,
                                                     title: L.s("thermal.fan.journal", "Fans set to {0}", preset.label),
                                                     detail: script, original: .string("automatic"), applied: .string(preset.name),
                                                     temporary: true, needsAdmin: true))
        let r = await CommandRunner.runAdmin(script: script, prompt: L.s("thermal.fan.prompt", "Mac Checkup wants to change the fan speed."))
        if r.cancelledByUser {
            if !manual { ChangeJournal.shared.forget(key: Self.journalKey) }
            return false
        }
        // The helper reads F<n>Md/F<n>Tg back as root and prints "ok" only when the SMC took the values.
        let accepted = r.ok && r.stdout.contains("ok")
        if accepted {
            manual = true; self.preset = preset; writeRejected = false
            lastMessage = nil
            ActivityLog.shared.add(tool: L.s("thermal.window.fan-control", "Fan Control"), note: L.s("thermal.fan.journal", "Fans set to {0}", preset.label))
        } else {
            // Firmware refused manual mode: the apply script already returned every fan to automatic.
            writeRejected = true
            manual = false; self.preset = .automatic
            ChangeJournal.shared.forget(key: Self.journalKey)
            lastMessage = L.s("thermal.fan.rejected", "This Mac's firmware did not accept manual fan control. The fans stay automatic.")
            ActivityLog.shared.add(tool: L.s("thermal.window.fan-control", "Fan Control"), note: lastMessage ?? "", kind: .warn)
        }
        return accepted
    }

    /// Returns every fan to automatic (one prompt). Clears the journal record on success.
    public func restoreAutomatic() async -> Bool {
        busy = true; defer { busy = false }
        let script = Self.script(for: [["fan", "auto"]])
        let r = await CommandRunner.runAdmin(script: script, prompt: L.s("thermal.fan.prompt.auto", "Mac Checkup wants to return the fans to automatic control."))
        if r.cancelledByUser {
            restoreDeclinedAt = Date()
            lastMessage = L.s("thermal.fan.cancelled", "The fans are still under manual control. They return to automatic when Mac Checkup quits or at the next start.")
            return false
        }
        restoreDeclinedAt = nil
        manual = false; preset = .automatic
        ChangeJournal.shared.forget(key: Self.journalKey)
        ActivityLog.shared.add(tool: L.s("thermal.window.fan-control", "Fan Control"), note: L.s("thermal.fan.auto.done", "Fans returned to automatic"))
        return r.ok
    }

    func restoreAfterTest() async {
        if manual { _ = await restoreAutomatic() }
    }
}

/// Root-side fan writes (runs inside `MacCheckup --helper thermal-stress …`). Accepts only
/// `fan auto` and `fan set <index> <rpm>`; validates the index against FNum and clamps the RPM to the fan's
/// min/max read from the SMC. Prints "ok" or "failed" and returns 0/1.
enum FanHelper {
    /// Parsed helper request (pure, unit-tested).
    enum Request: Equatable { case auto, set(index: Int, rpm: Double) }

    static func parse(_ args: [String]) -> Request? {
        guard args.first == "fan", args.count >= 2 else { return nil }
        switch args[1] {
        case "auto" where args.count == 2: return .auto
        case "set" where args.count == 4:
            guard let i = Int(args[2]), i >= 0, i < 16, let rpm = Double(args[3]), rpm.isFinite, rpm >= 0, rpm < 20_000 else { return nil }
            return .set(index: i, rpm: rpm)
        default: return nil
        }
    }

    /// Encodes a value in an SMC data type (pure, unit-tested). nil for unsupported types.
    static func encode(_ value: Double, type: String) -> [UInt8]? {
        switch type {
        case "flt ":
            let bits = Float(value).bitPattern
            return [UInt8(bits & 0xFF), UInt8((bits >> 8) & 0xFF), UInt8((bits >> 16) & 0xFF), UInt8(bits >> 24)]
        case "ui8 ", "flag": return [UInt8(clamping: Int(value.rounded()))]
        case "ui16": let v = UInt16(clamping: Int(value.rounded())); return [UInt8(v >> 8), UInt8(v & 0xFF)]
        case "fpe2": let v = UInt16(clamping: Int((value * 4).rounded())); return [UInt8(v >> 8), UInt8(v & 0xFF)]
        default: return nil
        }
    }

    static func main(_ args: [String]) -> Int32 {
        guard let req = parse(args) else { print("failed: bad arguments"); return 1 }
        let smc = SMC()
        guard smc.isAvailable, let count = smc.double("FNum").map(Int.init), count > 0 else { print("failed: no fans"); return 1 }
        func modeKey(_ i: Int) -> String? { ["F\(i)Md", "F\(i)md"].first { smc.read($0) != nil } }
        func write(_ key: String, _ value: Double) -> Bool {
            guard let v = smc.read(key), let bytes = encode(value, type: v.type) else { return false }
            return smc.write(key, bytes: bytes)
        }
        switch req {
        case .auto:
            var ok = true
            for i in 0..<count { if let k = modeKey(i) { ok = write(k, 0) && ok } }
            if smc.read("Ftst") != nil { _ = write("Ftst", 0) }
            print(ok ? "ok" : "failed"); return ok ? 0 : 1
        case .set(let i, let rpm):
            guard i < count, let lo = smc.double("F\(i)Mn"), let hi = smc.double("F\(i)Mx"), hi > 0 else { print("failed: bad fan"); return 1 }
            let target = FanController.rpm(for: hi > lo ? (rpm - lo) / (hi - lo) : 1, min: lo, max: hi)
            if smc.read("Ftst") != nil { _ = write("Ftst", 1) }
            guard let k = modeKey(i), write(k, 1), write("F\(i)Tg", target) else { print("failed: rejected"); return 1 }
            // Verify the write took effect.
            let mode = smc.double(k) ?? 0
            let tg = smc.double("F\(i)Tg") ?? 0
            let ok = mode >= 1 && abs(tg - target) < 50
            print(ok ? "ok" : "failed: not accepted"); return ok ? 0 : 1
        }
    }
}
