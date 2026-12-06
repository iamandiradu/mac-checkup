import SwiftUI
import CheckupCore

/// Auxiliary window "drive-tests": real capacity, sustained write, access time.
public struct DriveTestsWindow: View {
    let value: String?
    public init(value: String? = nil) { self.value = value }

    @ObservedObject private var store = StorageStore.shared
    @ObservedObject private var tests = MoreTests.shared
    @State private var diskID: String?
    @State private var volumeID: String?
    @State private var wholeDisk = false

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            PageHeader(L.s("storage.window.drive-tests", "More drive tests"),
                       subtitle: L.s("storage.more.subtitle", "Test files are always removed, also when you stop a test."))
            store.disks.view(loadingText: L.s("storage.loading", "Reading drives…")) { disks in
                let disk = disks.first { $0.id == (diskID ?? value) } ?? disks.first
                let vols = (disk?.volumes ?? []).filter { $0.mountPoint != nil && $0.isUserFacing && $0.writable && !$0.isLocked }
                let volume = vols.first { $0.id == volumeID } ?? vols.first
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Picker(L.s("storage.more.drive", "Drive"), selection: Binding(get: { disk?.id ?? "" }, set: { diskID = $0; volumeID = nil })) {
                            ForEach(disks) { Text($0.title).tag($0.id) }
                        }
                        Picker(L.s("storage.scan.volume", "Volume"), selection: Binding(get: { volume?.id ?? "" }, set: { volumeID = $0 })) {
                            ForEach(vols) { Text($0.name).tag($0.id) }
                        }
                    }
                    .disabled(tests.isRunning)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            if let disk {
                                card(.capacity, disk: disk, volume: volume,
                                     title: L.s("storage.more.cap.title", "Real capacity"),
                                     text: L.s("storage.more.cap.x", "For USB sticks and memory cards: fills the free space with known data, reads it back and finds where the data stops being correct. Fake sticks report more space than they have. Takes a while; uses all free space temporarily."),
                                     allowed: !disk.isInternal)
                                card(.sustained, disk: disk, volume: volume,
                                     title: L.s("storage.more.sus.title", "Sustained write"),
                                     text: L.s("storage.more.sus.x", "Writes one big file and shows the speed every second, to find the size of the fast cache and the speed after it. Never fills the drive: 10 % plus 5 GB stay free. Up to 10 minutes."),
                                     allowed: true)
                                card(.access, disk: disk, volume: volume,
                                     title: L.s("storage.more.acc.title", "Access time"),
                                     text: L.s("storage.more.acc.x", "For hard disks: random reads across the volume's files, averaged without the worst 2 %. Read-only."),
                                     allowed: true)
                                if disk.isRotational && !disk.isBootDisk {
                                    Toggle(L.s("storage.more.whole-disk", "Measure across the whole disk (needs password)"), isOn: $wholeDisk).disabled(tests.isRunning)
                                }
                            }
                        }
                    }
                }
            }
        }
        .padding(20)
        .frame(minWidth: 640, minHeight: 520)
        .onAppear { if store.disks.value == nil { Task { await store.reload() } } }
    }

    @ViewBuilder func card(_ kind: MoreTests.Kind, disk: PhysicalDisk, volume: VolumeInfo?, title: String, text: String, allowed: Bool) -> some View {
        SectionCard(title) {
            VStack(alignment: .leading, spacing: 8) {
                Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if !allowed {
                    Text(L.s("storage.more.cap.internal", "Not for the internal drive: its capacity is genuine and the test would fill it.")).font(.caption)
                } else {
                    HStack {
                        if case .running(let k, _, _) = tests.state, k == kind {
                            Button(L.s("storage.stop", "Stop")) { tests.stop() }
                        } else {
                            Button(L.s("storage.more.start", "Start")) { start(kind, disk: disk, volume: volume) }
                                .disabled(tests.isRunning || (volume == nil && !(kind == .access && wholeDisk)))
                        }
                    }
                }
                switch tests.state {
                case .running(let k, let f, let d) where k == kind:
                    ProgressView(value: f)
                    Text(d).font(.caption.monospacedDigit())
                    if kind == .sustained && !tests.speeds.isEmpty {
                        Sparkline(values: tests.speeds.map { $0 }, hoverFormat: { Format.rate($0 * 1_048_576) }).frame(height: 60)
                    }
                case .finished(let k, let sev, let t) where k == kind:
                    HStack(alignment: .top) { StatusDot(sev); Text(t) }
                    if kind == .sustained && !tests.speeds.isEmpty {
                        Sparkline(values: tests.speeds.map { $0 }, hoverFormat: { Format.rate($0 * 1_048_576) }).frame(height: 60)
                    }
                case .failed(let k, let t) where k == kind:
                    Text(t).font(.caption)
                default: EmptyView()
                }
            }
        }
    }

    func start(_ kind: MoreTests.Kind, disk: PhysicalDisk, volume: VolumeInfo?) {
        switch kind {
        case .capacity:
            guard let v = volume, Confirm.ask(title: L.s("storage.more.cap.confirm", "Fill the free space of {0}?", v.name),
                                              message: L.s("storage.more.cap.confirm.x", "Test files of about {0} are written and then removed. Your existing files are not touched.", Format.bytes(v.freeBytes ?? 0)),
                                              confirmTitle: L.s("storage.more.start", "Start")) else { return }
            tests.start(.capacity, disk: disk, volume: v)
        case .sustained:
            guard let v = volume, Confirm.ask(title: L.s("storage.more.sus.confirm", "Run the sustained write test on {0}?", v.name),
                                              message: L.s("storage.more.sus.confirm.x", "A temporary file of up to 64 GB is written and removed afterwards. On battery the result may be lower."),
                                              confirmTitle: L.s("storage.more.start", "Start")) else { return }
            tests.start(.sustained, disk: disk, volume: v)
        case .access:
            if wholeDisk { tests.startDeviceAccess(disk: disk) } else { tests.start(.access, disk: disk, volume: volume) }
        }
    }
}
