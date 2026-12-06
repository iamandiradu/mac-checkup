import Foundation
import CoreGraphics
import CheckupCore

/// Stress test report (PDF and HTML): verdict first, four key figures, processor and graphics sections,
/// then temperature and load over the whole session with test periods shaded. Light colours only.
enum StressReport {
    static func document(result: StressResult?, session: [SessionPoint], periods: [DateInterval],
                         machine: MachineInfo = .current, generated: Date = Date()) -> ReportDocument {
        var sections: [ReportSection] = []
        let overall: (text: String, severity: Severity)?
        if let r = result {
            overall = (r.verdict, r.severity)
            var key: [ReportRow] = [ReportRow(L.s("thermal.report.duration", "Duration"), Format.duration(r.duration))]
            if let t = r.maxCPU { key.append(ReportRow(L.s("thermal.report.maxcpu", "Highest CPU temperature"), Format.temperature(t), severity: ThermalLimits.cpu.severity(for: t))) }
            if let t = r.maxGPU { key.append(ReportRow(L.s("thermal.report.maxgpu", "Highest GPU temperature"), Format.temperature(t), severity: ThermalLimits.gpu.severity(for: t))) }
            key.append(ReportRow(L.s("thermal.report.errors", "Calculation errors"), String(r.integrityErrors), severity: r.integrityErrors > 0 ? .critical : .ok))
            if let tt = r.throttleText { key.append(ReportRow(L.s("thermal.report.throttling", "Throttling"), tt)) }
            sections.append(ReportSection(id: "stress.key", title: L.s("thermal.report.key", "Key figures"), severity: r.severity,
                                          summary: r.plan.sentence, rows: key, duration: r.duration))
            var test: [ReportRow] = [
                ReportRow(L.s("thermal.report.test", "Test"), r.plan.kind.label),
                ReportRow(L.s("thermal.report.intensity", "Intensity"), r.plan.intensity.label),
                ReportRow(L.s("thermal.report.started", "Started"), Format.date(r.started, time: true)),
            ]
            if let d = r.detail { test.append(ReportRow(L.s("thermal.report.detail", "Technical detail"), d)) }
            sections.append(ReportSection(id: "stress.test", title: L.s("thermal.report.testsection", "Test"), rows: test))
            if r.plan.kind.usesCPU {
                var rows = [ReportRow(L.s("thermal.report.chip", "Chip"), machine.chipName),
                            ReportRow(L.s("thermal.report.threads", "Test threads"), L.s("thermal.report.threads.value", "{0} of {1} cores", r.cpuThreads, machine.logicalCores))]
                if let t = r.maxCPU { rows.append(ReportRow(L.s("thermal.report.max", "Maximum temperature"), Format.temperature(t))) }
                if let t = r.avgCPU { rows.append(ReportRow(L.s("thermal.report.avg", "Average temperature"), Format.temperature(t))) }
                rows.append(ReportRow(L.s("thermal.report.errors", "Calculation errors"), String(r.cpuErrors), severity: r.cpuErrors > 0 ? .critical : .ok))
                if let tt = r.throttleText { rows.append(ReportRow(L.s("thermal.report.throttling", "Throttling"), tt)) }
                sections.append(ReportSection(id: "stress.cpu", title: L.s("thermal.card.cpu", "Processor"), rows: rows))
            }
            if r.plan.kind.usesGPU {
                var rows: [ReportRow] = []
                if let t = r.maxGPU { rows.append(ReportRow(L.s("thermal.report.max", "Maximum temperature"), Format.temperature(t))) }
                if let t = r.avgGPU { rows.append(ReportRow(L.s("thermal.report.avg", "Average temperature"), Format.temperature(t))) }
                if let p = r.gpuPassesPerSecond { rows.append(ReportRow(L.s("thermal.report.passes", "Passes per second"), Format.number(p, decimals: 1))) }
                rows.append(ReportRow(L.s("thermal.report.errors", "Calculation errors"), String(r.gpuErrors), severity: r.gpuErrors > 0 ? .critical : .ok))
                sections.append(ReportSection(id: "stress.gpu", title: L.s("thermal.card.gpu", "Graphics"), rows: rows))
            }
            if r.plan.kind == .system {
                var rows: [ReportRow] = []
                if let mb = r.memoryMB { rows.append(ReportRow(L.s("thermal.report.memory", "Memory tested"), Format.bytes(UInt64(mb) << 20))) }
                rows.append(ReportRow(L.s("thermal.report.memerrors", "Memory errors"), String(r.memoryErrors), severity: r.memoryErrors > 0 ? .critical : .ok))
                rows.append(ReportRow(L.s("thermal.report.diskfaults", "Disk problems"), String(r.diskFaults), severity: r.diskFaults > 0 ? .warning : .ok))
                sections.append(ReportSection(id: "stress.system", title: L.s("thermal.report.systemsection", "Memory and disk"), rows: rows))
            }
        } else {
            overall = (L.s("thermal.report.notest", "No stress test has been run in this session. The charts show the temperatures since Mac Checkup started."), .notTested)
        }
        if session.count >= 2 {
            sections.append(ReportSection(id: "stress.temps", title: L.s("thermal.report.tempchart", "Temperature over the session"),
                                          summary: L.s("thermal.report.legend.temp", "Blue: processor, orange: graphics. Shaded: stress test running."),
                                          figure: figure(session: session, periods: periods, series: [\.cpuTemp, \.gpuTemp], fixedMax: nil)))
            sections.append(ReportSection(id: "stress.load", title: L.s("thermal.report.loadchart", "Load over the session"),
                                          summary: L.s("thermal.report.legend.load", "Blue: processor load, orange: graphics load (0–100 %)."),
                                          figure: figure(session: session, periods: periods, series: [\.cpuLoad, \.gpuLoad], fixedMax: 100)))
        }
        return ReportDocument(title: L.s("thermal.report.title", "Stress test report"),
                              subtitle: [machine.marketingName ?? machine.modelIdentifier, machine.chipName].joined(separator: " · "),
                              generated: generated, overall: overall, sections: sections)
    }

    /// Value range of the chart (pure).
    static func valueRange(_ session: [SessionPoint], series: [KeyPath<SessionPoint, Double?>], fixedMax: Double?) -> ClosedRange<Double> {
        if let m = fixedMax { return 0...m }
        let v = session.flatMap { p in series.compactMap { p[keyPath: $0] } }
        guard let lo = v.min(), let hi = v.max() else { return 0...100 }
        return ChartScale.temperatureRange(min: lo, max: hi)
    }

    static let colors: [(CGFloat, CGFloat, CGFloat)] = [(0.18, 0.48, 0.96), (0.85, 0.51, 0.0)]

    static func figure(session: [SessionPoint], periods: [DateInterval], series: [KeyPath<SessionPoint, Double?>], fixedMax: Double?) -> ReportFigure {
        guard let t0 = session.first?.time, let t1 = session.last?.time, t1 > t0 else {
            return ReportFigure(height: 1) { _, _ in }
        }
        let span = t1.timeIntervalSince(t0)
        let range = valueRange(session, series: series, fixedMax: fixedMax)
        let svg = svgChart(session: session, periods: periods, series: series, range: range, t0: t0, span: span)
        return ReportFigure(height: 150, svg: svg) { ctx, rect in
            ctx.saveGState()
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); ctx.fill(rect)
            ctx.setFillColor(CGColor(red: 0.85, green: 0.18, blue: 0.13, alpha: 0.12))
            for p in periods {
                let a = max(0, p.start.timeIntervalSince(t0) / span), b = min(1, p.end.timeIntervalSince(t0) / span)
                guard b > a else { continue }
                ctx.fill(CGRect(x: rect.minX + rect.width * a, y: rect.minY, width: max(1, rect.width * (b - a)), height: rect.height))
            }
            ctx.setStrokeColor(CGColor(red: 0.8, green: 0.8, blue: 0.82, alpha: 1)); ctx.setLineWidth(0.5)
            ctx.stroke(rect)
            for (i, kp) in series.enumerated() {
                let c = colors[i % colors.count]
                ctx.setStrokeColor(CGColor(red: c.0, green: c.1, blue: c.2, alpha: 1)); ctx.setLineWidth(1.2)
                var started = false
                for p in session {
                    guard let v = p[keyPath: kp] else { started = false; continue }
                    let x = rect.minX + rect.width * p.time.timeIntervalSince(t0) / span
                    let y = rect.minY + rect.height * (v - range.lowerBound) / max(1, range.upperBound - range.lowerBound)
                    if started { ctx.addLine(to: CGPoint(x: x, y: y)) } else { ctx.move(to: CGPoint(x: x, y: y)); started = true }
                }
                ctx.strokePath()
            }
            ctx.restoreGState()
        }
    }

    static func svgChart(session: [SessionPoint], periods: [DateInterval], series: [KeyPath<SessionPoint, Double?>],
                         range: ClosedRange<Double>, t0: Date, span: TimeInterval) -> String {
        let w = 600.0, h = 150.0
        var out = "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 \(Int(w)) \(Int(h))\" width=\"100%\" height=\"150\">"
        out += "<rect x=\"0\" y=\"0\" width=\"\(Int(w))\" height=\"\(Int(h))\" fill=\"none\" stroke=\"#ccc\"/>"
        for p in periods {
            let a = max(0, p.start.timeIntervalSince(t0) / span), b = min(1, p.end.timeIntervalSince(t0) / span)
            guard b > a else { continue }
            out += String(format: "<rect x=\"%.1f\" y=\"0\" width=\"%.1f\" height=\"%.0f\" fill=\"#d92d20\" fill-opacity=\"0.12\"/>", w * a, max(1, w * (b - a)), h)
        }
        let hex = ["#2F7BF6", "#D98200"]
        let step = max(1, session.count / 600)
        for (i, kp) in series.enumerated() {
            var pts: [String] = []
            for (j, p) in session.enumerated() where j % step == 0 {
                guard let v = p[keyPath: kp] else { continue }
                let x = w * p.time.timeIntervalSince(t0) / span
                let y = h - h * (v - range.lowerBound) / max(1, range.upperBound - range.lowerBound)
                pts.append(String(format: "%.1f,%.1f", x, y))
            }
            if pts.count > 1 { out += "<polyline fill=\"none\" stroke=\"\(hex[i % 2])\" stroke-width=\"1.5\" points=\"\(pts.joined(separator: " "))\"/>" }
        }
        return out + "</svg>"
    }
}
