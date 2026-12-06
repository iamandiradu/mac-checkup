import SwiftUI
import AppKit
import CheckupCore

/// Tracks pinned widgets so the same PID is not pinned twice and new widgets are offset.
@MainActor
final class PinnedRegistry {
    static let shared = PinnedRegistry()
    private(set) var pinned: [Int32] = []

    func pin(_ pid: Int32) {
        if !pinned.contains(pid) { pinned.append(pid) }
        AppRouter.shared.openWindow(id: "pinned-process", value: String(pid))
    }

    func unpin(_ pid: Int32) { pinned.removeAll { $0 == pid } }

    /// Pure-ish: offset of the n-th widget so they do not stack exactly.
    func offset(for pid: Int32) -> CGFloat { CGFloat((pinned.firstIndex(of: pid) ?? 0) % 8) * 28 }
}

/// Auxiliary window "pinned-process" (value = pid): small always-on-top widget.
public struct PinnedProcessWindow: View {
    let value: String?
    public init(value: String? = nil) { self.value = value }

    public var body: some View {
        if let v = value, let pid = Int32(v) {
            PinnedContent(pid: pid)
        } else {
            StateView(.empty(L.s("soft.an.ended", "This process has ended.")))
        }
    }
}

struct PinnedContent: View {
    @StateObject private var mon: PidMonitor
    @State private var placed = false

    init(pid: Int32) { _mon = StateObject(wrappedValue: PidMonitor(pid: pid, withNetwork: false)) }

    var body: some View {
        let cpu = mon.cpu.suffix(60)
        let mem = mon.memory.suffix(60)
        let rd = mon.read.last ?? nil, wr = mon.write.last ?? nil
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                VStack(alignment: .leading, spacing: 0) {
                    Text(mon.name).font(.callout.weight(.semibold)).lineLimit(1)
                    Text("PID \(mon.pid)").font(.caption2).foregroundStyle(.secondary)
                }
                Spacer()
                if mon.ended { Text(L.s("soft.an.endedPill", "Process ended")).font(.caption2).foregroundStyle(.secondary) }
            }
            HStack {
                Text(L.s("soft.pin.cpu", "CPU {0}", Format.percent((cpu.last ?? nil) ?? 0))).font(.caption.monospacedDigit())
                Spacer()
                Text(L.s("soft.pin.max", "max {0}", Format.percent(mon.maxCPU))).font(.caption2).foregroundStyle(.secondary)
            }
            Sparkline(values: cpu, range: 0...max(100, ChartScale.niceMax(mon.maxCPU, floor: 1))).frame(height: 26)
            HStack {
                Text(L.s("soft.pin.ram", "RAM {0}", Format.bytes((mem.last ?? nil) ?? 0))).font(.caption.monospacedDigit())
                Spacer()
                Text(L.s("soft.pin.max", "max {0}", Format.bytes(mon.maxMemory))).font(.caption2).foregroundStyle(.secondary)
            }
            Sparkline(values: mem).frame(height: 26)
            Text(L.s("soft.pin.disk", "Disk R {0} · W {1}", Format.rate(rd ?? 0), Format.rate(wr ?? 0))).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
        }
        .padding(10)
        .frame(width: 230)
        .opacity(mon.ended ? 0.55 : 1)
        .background(WindowAccessor { w in
            w.level = .floating
            w.isMovableByWindowBackground = true
            w.collectionBehavior.insert(.canJoinAllSpaces)
            if !placed {
                placed = true
                if let screen = w.screen ?? NSScreen.main {
                    let off = PinnedRegistry.shared.offset(for: mon.pid)
                    let f = screen.visibleFrame
                    w.setFrameOrigin(NSPoint(x: f.maxX - w.frame.width - 24 - off, y: f.maxY - w.frame.height - 24 - off))
                }
            }
        })
        .onAppear { mon.start() }
        .onDisappear { mon.stop(); PinnedRegistry.shared.unpin(mon.pid) }
        .contextMenu {
            Button(L.s("soft.proc.analyze", "Analyze")) { AppRouter.shared.openWindow(id: "process-analyzer", value: String(mon.pid)) }
        }
    }
}
