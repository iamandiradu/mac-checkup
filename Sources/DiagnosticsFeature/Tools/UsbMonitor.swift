import Foundation
import IOKit
import IOKit.usb
import SwiftUI
import CheckupCore

/// USB connect/disconnect monitor (the SMD Win "USB monitor": devices that drop out).
/// Uses IOServiceAddMatchingNotification on IOUSBHostDevice; no privileges needed.
public struct UsbEvent: Identifiable, Equatable, Sendable {
    public enum Kind: String, Sendable { case connected, disconnected }
    public var id = UUID()
    public var date: Date
    public var kind: Kind
    public var name: String
    public var vendorProduct: String?
}

public enum UsbMonitorLogic {
    /// Pure: devices that disconnected at least `threshold` times within `window` seconds ("drops out").
    public static func flaky(_ events: [UsbEvent], window: TimeInterval = 600, threshold: Int = 3, now: Date = Date()) -> [String: Int] {
        var counts: [String: Int] = [:]
        for e in events where e.kind == .disconnected && now.timeIntervalSince(e.date) <= window {
            counts[e.name, default: 0] += 1
        }
        return counts.filter { $0.value >= threshold }
    }

    static func describe(_ service: io_service_t) -> (name: String, ids: String?) {
        let props = IORegistry.properties(of: service) ?? [:]
        let name = (props["USB Product Name"] as? String) ?? (props["kUSBProductString"] as? String)
            ?? ioName(service) ?? L.s("diag.usb.unknown", "USB device")
        var ids: String?
        if let v = props["idVendor"] as? Int, let p = props["idProduct"] as? Int {
            ids = String(format: "%04X:%04X", v, p)
        }
        return (name, ids)
    }

    private static func ioName(_ s: io_service_t) -> String? {
        var buf = [CChar](repeating: 0, count: 128)
        guard IORegistryEntryGetName(s, &buf) == KERN_SUCCESS else { return nil }
        return String(cString: buf)
    }
}

/// Keeps the notification ports alive while the monitor is open.
public final class UsbMonitorStore: ObservableObject {
    public static let shared = UsbMonitorStore()
    @Published public private(set) var events: [UsbEvent] = []
    @Published public private(set) var connected: [(name: String, ids: String?)] = []
    @Published public private(set) var running = false
    private var port: IONotificationPortRef?
    private var addIter: io_iterator_t = 0
    private var removeIter: io_iterator_t = 0
    private var primed = false

    @MainActor
    public func start() {
        guard !running else { return }
        guard let p = IONotificationPortCreate(kIOMainPortDefault) else { return }
        port = p
        IONotificationPortSetDispatchQueue(p, DispatchQueue.main)
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        let added: IOServiceMatchingCallback = { refcon, iter in
            guard let refcon else { return }
            Unmanaged<UsbMonitorStore>.fromOpaque(refcon).takeUnretainedValue().drain(iter, kind: .connected)
        }
        let removed: IOServiceMatchingCallback = { refcon, iter in
            guard let refcon else { return }
            Unmanaged<UsbMonitorStore>.fromOpaque(refcon).takeUnretainedValue().drain(iter, kind: .disconnected)
        }
        primed = false
        IOServiceAddMatchingNotification(p, kIOFirstMatchNotification, IOServiceMatching("IOUSBHostDevice"), added, ctx, &addIter)
        IOServiceAddMatchingNotification(p, kIOTerminatedNotification, IOServiceMatching("IOUSBHostDevice"), removed, ctx, &removeIter)
        // Arm the iterators; the first pass lists devices already present (not shown as events).
        connected = []
        drain(addIter, kind: .connected)
        drain(removeIter, kind: .disconnected)
        primed = true
        running = true
    }

    @MainActor
    public func stop() {
        if addIter != 0 { IOObjectRelease(addIter); addIter = 0 }
        if removeIter != 0 { IOObjectRelease(removeIter); removeIter = 0 }
        if let p = port { IONotificationPortDestroy(p); port = nil }
        running = false
    }

    @MainActor public func clear() { events = [] }

    fileprivate func drain(_ iter: io_iterator_t, kind: UsbEvent.Kind) {
        var s = IOIteratorNext(iter)
        while s != 0 {
            let d = UsbMonitorLogic.describe(s)
            if kind == .connected {
                connected.append(d)
            } else {
                if let i = connected.firstIndex(where: { $0.name == d.name && $0.ids == d.ids }) { connected.remove(at: i) }
            }
            if primed {
                events.insert(UsbEvent(date: Date(), kind: kind, name: d.name, vendorProduct: d.ids), at: 0)
                if events.count > 500 { events.removeLast(events.count - 500) }
            }
            IOObjectRelease(s)
            s = IOIteratorNext(iter)
        }
    }
}

struct UsbMonitorSheet: View {
    var close: () -> Void
    @ObservedObject private var store = UsbMonitorStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L.s("diag.usb.title", "USB monitor")).font(.title2.weight(.semibold))
            Text(L.s("diag.usb.intro", "Leave this open while you use the device that drops out. Every connect and disconnect is listed with the time. A device that disconnects on its own several times usually has a cable, hub or power problem."))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            let flaky = UsbMonitorLogic.flaky(store.events)
            if !flaky.isEmpty {
                ForEach(flaky.keys.sorted(), id: \.self) { name in
                    HStack(alignment: .top) {
                        StatusDot(.warning)
                        Text(L.s("diag.usb.flaky", "{0} disconnected {1} times in the last 10 minutes. Try another cable or port, connect it directly instead of through a hub, and avoid unpowered hubs for drives.", name, flaky[name] ?? 0))
                            .font(.callout).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(L.s("diag.usb.connected", "Connected now ({0})", store.connected.count)).font(.headline)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(Array(store.connected.enumerated()), id: \.offset) { _, d in
                                HStack { Text(d.name); Spacer(); if let ids = d.ids { Text(ids).font(.caption.monospaced()).foregroundStyle(.secondary) } }
                            }
                        }
                    }
                }
                .frame(width: 280)
                VStack(alignment: .leading, spacing: 6) {
                    Text(L.s("diag.usb.events", "Events")).font(.headline)
                    if store.events.isEmpty {
                        Text(L.s("diag.usb.noEvents", "No device was connected or disconnected since the monitor started.")).foregroundStyle(.secondary).font(.callout)
                        Spacer()
                    } else {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 4) {
                                ForEach(store.events) { e in
                                    HStack {
                                        StatusDot(e.kind == .connected ? .ok : .warning)
                                        Text(Format.date(e.date, time: true)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                        Text(e.kind == .connected ? L.s("diag.usb.in", "Connected") : L.s("diag.usb.out", "Disconnected")).font(.callout.weight(.medium))
                                        Text(e.name).font(.callout)
                                        if let ids = e.vendorProduct { Text(ids).font(.caption.monospaced()).foregroundStyle(.secondary) }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .frame(minHeight: 260)
            HStack {
                Button(L.s("diag.usb.clear", "Clear list")) { store.clear() }
                Spacer()
                Button(L.s("diag.close", "Close")) { close() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 720, height: 520)
        .onAppear { store.start() }
        .onDisappear { store.stop() }
    }
}
