import SwiftUI
import AppKit
import CheckupCore

/// Full self-test from the Developer panel: renders every page to PNG (ImageRenderer), records render time,
/// adds the quick self-test, and packs report.html + images into a ZIP in SelfTest-Results.
enum PageSnapshots {
    struct PageResult: Equatable {
        var page: String
        var title: String
        var milliseconds: Double
        var file: String?
    }

    @MainActor
    static func run(progress: @escaping (String) -> Void) async -> URL? {
        let stamp = AppPaths.fileStamp(seconds: true)
        let model = MachineInfo.current.modelIdentifier.replacingOccurrences(of: ",", with: "-")
        let name = "MacCheckup_SelfTest_\(model)_b\(AppVersion.build)_\(stamp)"
        let folder = AppPaths.folder("SelfTest-Results").appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var results: [PageResult] = []
        for page in ModuleRegistry.shared.pages {
            progress(page.title())
            await Task.yield()
            let start = Date()
            let view = page.makeView()
                .frame(width: 1100, height: 760, alignment: .topLeading)
                .environment(\.locale, LanguageStore.shared.locale)
                .background(Color(nsColor: .windowBackgroundColor))
            let renderer = ImageRenderer(content: view)
            renderer.scale = 1
            var file: String?
            if let image = renderer.nsImage, let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
               let png = rep.representation(using: .png, properties: [:]) {
                let f = "\(page.id.rawValue).png"
                try? png.write(to: folder.appendingPathComponent(f))
                file = f
            }
            results.append(PageResult(page: page.id.rawValue, title: page.title(), milliseconds: Date().timeIntervalSince(start) * 1000, file: file))
        }
        progress(L.s("shell.dev.selfTestRunning", "Running the self-test…"))
        let items = await SelfTest.run()
        let html = report(pages: results, items: items)
        try? html.write(to: folder.appendingPathComponent("report.html"), atomically: true, encoding: .utf8)
        try? SelfTest.text(items).write(to: folder.appendingPathComponent("self-test.txt"), atomically: true, encoding: .utf8)
        let zip = folder.deletingLastPathComponent().appendingPathComponent("\(name).zip")
        let r = await CommandRunner.run("/usr/bin/ditto", ["-c", "-k", "--keepParent", folder.path, zip.path], timeout: 120)
        AppLog.info("page self-test: \(results.count) pages, zip ok: \(r.ok)")
        return r.ok ? zip : folder
    }

    /// Pure HTML report (unit-tested for escaping).
    static func report(pages: [PageResult], items: [SelfTestItem]) -> String {
        let e = HTMLReport.escape
        var h = "<!doctype html><meta charset=utf-8><title>Mac Checkup self-test</title>"
        h += "<style>body{font:14px -apple-system,sans-serif;margin:24px}td,th{padding:4px 10px;text-align:left;border-bottom:1px solid #ddd}img{max-width:560px;border:1px solid #ccc;margin:6px 0}</style>"
        h += "<h1>Mac Checkup self-test</h1><p>\(e(AppVersion.display)) · \(e(MachineInfo.current.modelIdentifier)) · \(e(MachineInfo.current.chipName)) · result \(e(SelfTest.label(SelfTest.summary(items))))</p>"
        h += "<h2>Checks</h2><table><tr><th>Result</th><th>Check</th><th>Detail</th></tr>"
        for i in items { h += "<tr><td>\(e(SelfTest.label(i.severity)))</td><td>\(e(i.title))</td><td>\(e(i.detail))</td></tr>" }
        h += "</table><h2>Pages</h2><table><tr><th>Page</th><th>Render time</th></tr>"
        for p in pages { h += "<tr><td>\(e(p.title))</td><td>\(Int(p.milliseconds)) ms</td></tr>" }
        h += "</table>"
        for p in pages { if let f = p.file { h += "<h3>\(e(p.title))</h3><img src=\"\(e(f))\" alt=\"\(e(p.title))\">" } }
        return h
    }
}
