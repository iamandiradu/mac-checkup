import Foundation
import CSensors

/// AppleSMC user client. Reading is unprivileged. Writing needs root: call `write` only from a
/// privileged helper run (see `ModuleDescriptor.helperMain`).
public final class SMC {
    public static let shared = SMC()

    private var conn: UInt32 = 0
    private let lock = NSLock()

    public init() { conn = cssmc_open() }
    deinit { cssmc_close(conn) }

    public var isAvailable: Bool { conn != 0 }

    public static func fourCC(_ s: String) -> UInt32 {
        var v: UInt32 = 0
        for b in s.utf8.prefix(4) { v = (v << 8) | UInt32(b) }
        return v
    }

    public static func string(fourCC v: UInt32) -> String {
        let bytes = [UInt8(v >> 24 & 0xff), UInt8(v >> 16 & 0xff), UInt8(v >> 8 & 0xff), UInt8(v & 0xff)]
        return String(decoding: bytes, as: UTF8.self)
    }

    public struct Value: Sendable {
        public var key: String
        public var type: String
        public var bytes: [UInt8]
        /// Numeric interpretation, nil for unknown types.
        public var double: Double? { SMC.decode(type: type, bytes: bytes) }
    }

    /// Writes raw bytes to a key. Returns false without root, for unknown keys or when SMC rejects the value.
    public func write(_ key: String, bytes: [UInt8]) -> Bool {
        guard conn != 0, key.utf8.count == 4, !bytes.isEmpty, bytes.count <= 32 else { return false }
        lock.lock(); defer { lock.unlock() }
        return bytes.withUnsafeBufferPointer { cssmc_write(conn, SMC.fourCC(key), $0.baseAddress!, UInt32($0.count)) }
    }

    public func read(_ key: String) -> Value? {
        guard conn != 0, key.utf8.count == 4 else { return nil }
        var v = CSSMCValue()
        lock.lock(); let ok = cssmc_read(conn, SMC.fourCC(key), &v); lock.unlock()
        guard ok else { return nil }
        let bytes = withUnsafeBytes(of: v.bytes) { Array($0.prefix(Int(v.size))) }
        return Value(key: key, type: SMC.string(fourCC: v.type), bytes: bytes)
    }

    public func double(_ key: String) -> Double? { read(key)?.double }

    /// Number of keys (#KEY).
    public var keyCount: Int { Int(double("#KEY") ?? 0) }

    /// Enumerates every key name (a few thousand calls, ~50 ms; cache the result).
    public func allKeys() -> [String] {
        let n = keyCount
        guard n > 0 else { return [] }
        var out: [String] = []
        out.reserveCapacity(n)
        for i in 0..<n {
            lock.lock(); let k = cssmc_key_at_index(conn, UInt32(i)); lock.unlock()
            if k != 0 { out.append(SMC.string(fourCC: k)) }
        }
        return out
    }

    /// Pure decoder for SMC data types (unit-tested).
    public static func decode(type: String, bytes: [UInt8]) -> Double? {
        switch type {
        case "flt ":
            guard bytes.count >= 4 else { return nil }
            let bits = UInt32(bytes[0]) | UInt32(bytes[1]) << 8 | UInt32(bytes[2]) << 16 | UInt32(bytes[3]) << 24
            let f = Float(bitPattern: bits)
            return f.isFinite ? Double(f) : nil
        case "ui8 ", "flag": return bytes.first.map(Double.init)
        case "ui16": return bytes.count >= 2 ? Double(UInt16(bytes[0]) << 8 | UInt16(bytes[1])) : nil
        case "ui32":
            guard bytes.count >= 4 else { return nil }
            return Double(UInt32(bytes[0]) << 24 | UInt32(bytes[1]) << 16 | UInt32(bytes[2]) << 8 | UInt32(bytes[3]))
        case "si8 ": return bytes.first.map { Double(Int8(bitPattern: $0)) }
        case "si16": return bytes.count >= 2 ? Double(Int16(bitPattern: UInt16(bytes[0]) << 8 | UInt16(bytes[1]))) : nil
        case "sp78": return bytes.count >= 2 ? Double(Int16(bitPattern: UInt16(bytes[0]) << 8 | UInt16(bytes[1]))) / 256 : nil
        case "fpe2": return bytes.count >= 2 ? Double(UInt16(bytes[0]) << 8 | UInt16(bytes[1])) / 4 : nil
        default: return nil
        }
    }

    /// Fans from FNum / F{i}Ac / F{i}Mn / F{i}Mx. Empty on fanless Macs.
    public func fans() -> [FanReading] {
        guard let n = double("FNum"), n >= 1 else { return [] }
        return (0..<Int(n)).compactMap { i in
            guard let rpm = double("F\(i)Ac") else { return nil }
            return FanReading(index: i, rpm: rpm, minRPM: double("F\(i)Mn"), maxRPM: double("F\(i)Mx"))
        }
    }

    /// Whole-system power in W (PSTR), when the key exists and is plausible.
    public func systemPower() -> Double? { double("PSTR").flatMap { $0 > 0 && $0 < 1000 ? $0 : nil } }
    /// CPU (processor cores) power in W (PHPC). Fallback for when IOReport's "CPU Energy"
    /// reads zero for unprivileged processes. Not present on every model.
    public func cpuPower() -> Double? { double("PHPC").flatMap { $0 > 0 && $0 < 500 ? $0 : nil } }
    /// DC-in (adapter) power in W (PDTR).
    public func adapterPower() -> Double? { double("PDTR").flatMap { $0 >= 0 && $0 < 1000 ? $0 : nil } }
}
