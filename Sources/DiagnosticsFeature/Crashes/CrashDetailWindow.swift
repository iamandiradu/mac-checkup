import SwiftUI
import AppKit
import CheckupCore

/// Auxiliary window "crash-detail" (value = report file name): decoded report, suspected extension,
/// backtrace summary, loaded third-party extensions, advice, Copy, Open in Console, Reveal.
public struct CrashDetailWindow: View {
    let value: String?
    @State private var detail: ReportDetail?
    @State private var missing = false
    @State private var loadedKexts: [LoadedKext] = []
    @Environment(\.colorScheme) private var scheme
    public init(value: String? = nil) { self.value = value }

    public var body: some View {
        Group {
            if let d = detail { content(d) }
            else if missing { StateView(.empty(L.s("diag.window.missing", "This report is no longer available."))) }
            else { StateView(.loading(nil)) }
        }
        .frame(minWidth: 620, minHeight: 520)
        .task(id: value) { await load() }
    }

    private func load() async {
        guard let name = value else { missing = true; return }
        let r = await Task.detached { () -> ReportDetail? in
            guard let f = CrashStore.shared.report(named: name) else { return nil }
            return ReportDetail.load(f)
        }.value
        if let r { detail = r } else { missing = true }
        if r?.panic != nil {
            let out = await CommandRunner.run("/usr/bin/kmutil", ["showloaded", "--list-only"], timeout: 30)
            loadedKexts = ExtensionParsers.loadedKexts(out.stdout).filter(\.isThirdParty)
        }
    }

    @ViewBuilder
    private func content(_ d: ReportDetail) -> some View {
        let palette = Palette.current(scheme)
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let p = d.panic {
                        let c = PanicCauses.likelyCause(p)
                        Text(c.title).font(.title2.weight(.semibold))
                        Text(L.s("diag.window.when", "{0} · {1}", d.file.kind.label, Format.date(d.file.date, time: true))).foregroundStyle(.secondary)
                        Text(c.explanation).fixedSize(horizontal: false, vertical: true)
                        NumberedSteps(steps: c.advice)
                        if let k = p.thirdPartyKexts.first {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(L.s("diag.window.suspect", "Suspected extension")).font(.headline)
                                Text("\(k.bundleID) \(k.version ?? "")").font(.system(.body, design: .monospaced))
                                Text(L.s("diag.window.suspectX", "Not part of macOS. Update or remove the app that installed it.")).font(.callout).foregroundStyle(.secondary)
                            }
                            .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: 8).fill(palette.color(for: c.severity).opacity(0.12)))
                        }
                        SectionCard(L.s("diag.crash.kexts", "Extensions in backtrace")) {
                            if p.kextsInBacktrace.isEmpty { Text(L.s("diag.window.noKexts", "None listed.")).foregroundStyle(.secondary) }
                            ForEach(p.kextsInBacktrace, id: \.bundleID) { k in
                                HStack { Text(k.bundleID).font(.system(.callout, design: .monospaced)).textSelection(.enabled); Spacer(); Text(k.version ?? "").foregroundStyle(.secondary)
                                    if k.isThirdParty { Chip(text: L.s("diag.window.thirdParty", "third-party"), severity: .warning) } }
                            }
                        }
                        SectionCard(L.s("diag.window.loaded", "Third-party kernel extensions loaded now")) {
                            if loadedKexts.isEmpty { Text(L.s("diag.window.noneLoaded", "None. On Apple silicon this is normal.")).foregroundStyle(.secondary) }
                            ForEach(loadedKexts, id: \.bundleID) { k in Text("\(k.bundleID) (\(k.version))").font(.system(.callout, design: .monospaced)) }
                        }
                        FactRow(L.s("diag.crash.task", "Panicked task"), p.panickedTask)
                        FactRow(L.s("diag.crash.lastKext", "Last started extension"), p.lastStartedKext)
                        FactRow(L.s("diag.crash.os", "macOS build"), p.osVersion ?? p.productVersion)
                        FactRow(L.s("diag.crash.kernel", "Kernel"), p.kernelVersion)
                        FactRow(L.s("diag.crash.iboot", "Firmware"), p.iBootVersion)
                        FactRow(L.s("diag.crash.secureBoot", "Secure boot"), p.secureBoot)
                        Text(L.s("diag.window.raw", "Full panic text")).font(.headline)
                        MonoBox(text: p.panicString, maxHeight: 320)
                    } else {
                        Text(d.file.process ?? d.file.kind.label).font(.title2.weight(.semibold))
                        Text(L.s("diag.window.when", "{0} · {1}", d.file.kind.label, Format.date(d.file.date, time: true))).foregroundStyle(.secondary)
                        if let i = d.ips {
                            FactRow(L.s("diag.crash.exception", "Exception"), i.exceptionType.map { [$0, i.signal, i.exceptionCodes].compactMap { $0 }.joined(separator: " ") })
                            FactRow(L.s("diag.crash.termination", "Termination"), i.terminationIndicator.map { "\($0) (\(i.terminationNamespace ?? ""))" })
                            FactRow(L.s("diag.crash.path", "Program"), i.processPath.map(ReportScanner.redact))
                            FactRow(L.s("diag.crash.version", "App version"), i.appVersion)
                            FactRow(L.s("diag.crash.os", "macOS build"), i.osVersion)
                            if !i.crashedFrames.isEmpty {
                                Text(L.s("diag.crash.frames", "Crashed thread")).font(.headline)
                                MonoBox(text: i.crashedFrames.joined(separator: "\n"), maxHeight: 180)
                            }
                            if !i.thirdPartyImages.isEmpty {
                                FactRow(L.s("diag.window.images", "Non-Apple code loaded"), i.thirdPartyImages.prefix(12).joined(separator: ", "))
                            }
                        }
                        Text(L.s("diag.window.rawReport", "Report text")).font(.headline)
                        MonoBox(text: String(d.raw.prefix(60_000)), maxHeight: 320)
                    }
                }.padding(20)
            }
            Divider()
            HStack {
                Button(L.s("diag.window.copy", "Copy report")) { Pasteboard.copy(d.plainText()) }
                Button(L.s("diag.window.console", "Open in Console")) { LogExport.openConsole(file: d.file.url) }
                Button(L.s("diag.window.reveal", "Show in Finder")) { NSWorkspace.shared.activateFileViewerSelecting([d.file.url]) }
                Spacer()
            }.padding(12)
        }
    }
}
