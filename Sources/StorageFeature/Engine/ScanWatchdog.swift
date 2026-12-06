import Foundation

/// Surface-scan watchdog (SMD Win views/MainWindow.SurfaceWatch.cs): SMART is re-read every minute; a hot drive pauses the
/// scan until it cooled by 5 °C; a drive that starts failing during the scan stops it. Also detects a stalled scan.
public struct ScanWatchdog: Equatable {
    public enum Decision: Equatable {
        case proceed
        case pause(temperature: Double)
        case resume
        case stop(Reason)
    }
    public enum Reason: Equatable {
        case mediaErrorsGrew(Int)
        case reallocatedGrew(Int)
        case spareDropped
        case criticalWarning
        case stalled
    }

    public static let interval: TimeInterval = 60
    public static let stallLimit: TimeInterval = 120

    public var isRotational: Bool
    public private(set) var paused = false
    var baseMedia: Double?
    var baseRealloc: Double?
    var baseSpare: Double?
    var baseCW: Int?

    public init(baseline: SmartData?, isRotational: Bool) {
        self.isRotational = isRotational
        baseMedia = baseline?.mediaErrors
        baseRealloc = baseline?.attribute(5).map { Double($0.raw) }
        baseSpare = baseline?.availableSparePercent
        baseCW = baseline?.criticalWarning
    }

    /// Too hot from this temperature (HDD 55 °C, SSD 70 °C).
    public var hotLimit: Double { isRotational ? 55 : 70 }

    /// Pure decision from a fresh SMART reading (nil when the disk has no SMART) and a temperature.
    public mutating func evaluate(smart: SmartData?, temperature: Double?) -> Decision {
        if let s = smart {
            if let m = s.mediaErrors, let b = baseMedia, m - b >= 8 { return .stop(.mediaErrorsGrew(Int(m - b))) }
            if let r = s.attribute(5).map({ Double($0.raw) }), let b = baseRealloc, r - b >= 8 { return .stop(.reallocatedGrew(Int(r - b))) }
            if let sp = s.availableSparePercent, let b = baseSpare, sp < b { return .stop(.spareDropped) }
            if let cw = s.criticalWarning, cw & ~0x02 != 0, (baseCW ?? 0) & ~0x02 == 0 { return .stop(.criticalWarning) }
        }
        let t = temperature ?? smart?.temperatureC
        if let t {
            if !paused && t >= hotLimit { paused = true; return .pause(temperature: t) }
            if paused && t <= hotLimit - 5 { paused = false; return .resume }
        }
        return .proceed
    }

    /// Pure stall detection: no block finished for `stallLimit` seconds while not paused.
    public static func isStalled(lastProgress: Date, now: Date, paused: Bool) -> Bool {
        !paused && now.timeIntervalSince(lastProgress) >= stallLimit
    }
}
