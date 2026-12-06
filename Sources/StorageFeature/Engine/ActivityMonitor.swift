import Foundation
import CheckupCore

/// Per-disk activity (read/write rate, response time, busy %) from IOBlockStorageDriver statistics, one point per
/// second, kept in a shared 3600-point ring buffer so every tab shows the same history. Runs while a storage view
/// is visible or a test runs (balanced `retain()` / `release()`).
@MainActor
public final class ActivityMonitor: ObservableObject {
    public static let shared = ActivityMonitor()
    public static let capacity = 3600

    @Published public private(set) var tick = 0
    private var buffers: [String: RingBuffer<DiskActivityPoint?>] = [:]
    private var last: [String: DiskCounters] = [:]
    private var lastTime: Date?
    private var timer: Timer?
    private var users = 0
    private var sampling = false

    public func retain() {
        users += 1
        if timer == nil {
            sample()
            timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
                Task { @MainActor in ActivityMonitor.shared.sample() }
            }
        }
    }

    public func release() {
        users = max(0, users - 1)
        if users == 0 { timer?.invalidate(); timer = nil; lastTime = nil }
    }

    func sample() {
        guard !sampling else { return }
        sampling = true
        Task.detached(priority: .utility) {
            let c = DiskCollector.counters()
            await MainActor.run { ActivityMonitor.shared.ingest(c, at: Date()) }
        }
    }

    func ingest(_ counters: [String: DiskCounters], at now: Date) {
        sampling = false
        if let t = lastTime {
            let dt = now.timeIntervalSince(t)
            for (id, c) in counters {
                var buf = buffers[id] ?? RingBuffer(capacity: Self.capacity)
                buf.append(last[id].map { DiskActivityPoint.delta($0, c, dt: dt) })
                buffers[id] = buf
            }
        }
        last = counters
        lastTime = now
        tick += 1
    }

    /// Points of one disk, oldest → newest (nil = no reading at that second).
    public func history(_ diskID: String, last n: Int) -> [DiskActivityPoint?] {
        buffers[diskID]?.suffix(n) ?? []
    }

    public func hasCounters(_ diskID: String) -> Bool { buffers[diskID] != nil || last[diskID] != nil }

    public func latest(_ diskID: String) -> DiskActivityPoint? { buffers[diskID]?.last ?? nil }
}
