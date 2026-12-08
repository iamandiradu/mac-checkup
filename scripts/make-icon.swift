// Draws the Mac Checkup app icon and writes scripts/AppIcon.icns.
// Usage: swift scripts/make-icon.swift
//
// Design: a blue squircle (the app's info/chart blue) with a white gauge ring and a pulse line,
// a "check-up" of the Mac. Everything is drawn with Core Graphics paths, no SF Symbols or other
// third-party artwork, so the icon can ship anywhere. Layout follows the macOS icon grid:
// 1024 px canvas, 824 px body inset 100 px, with room for the drop shadow.
import AppKit
import CoreGraphics
import Foundation

let root = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().deletingLastPathComponent()
let outICNS = root.appendingPathComponent("scripts/AppIcon.icns")
let outPNG = root.appendingPathComponent("docs/icon.png")

func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
            blue: CGFloat(hex & 0xff) / 255, alpha: a)
}

/// Rounded square with continuous-looking corners (cubic approximation of Apple's squircle).
func squircle(_ r: CGRect, radius: CGFloat) -> CGPath {
    let p = CGMutablePath()
    let k: CGFloat = 1.28 * radius   // how far the curve reaches along each edge
    let c: CGFloat = 0.36 * radius   // control point distance from the corner
    let (x0, y0, x1, y1) = (r.minX, r.minY, r.maxX, r.maxY)
    p.move(to: CGPoint(x: x0 + k, y: y0))
    p.addLine(to: CGPoint(x: x1 - k, y: y0))
    p.addCurve(to: CGPoint(x: x1, y: y0 + k), control1: CGPoint(x: x1 - c, y: y0), control2: CGPoint(x: x1, y: y0 + c))
    p.addLine(to: CGPoint(x: x1, y: y1 - k))
    p.addCurve(to: CGPoint(x: x1 - k, y: y1), control1: CGPoint(x: x1, y: y1 - c), control2: CGPoint(x: x1 - c, y: y1))
    p.addLine(to: CGPoint(x: x0 + k, y: y1))
    p.addCurve(to: CGPoint(x: x0, y: y1 - k), control1: CGPoint(x: x0 + c, y: y1), control2: CGPoint(x: x0, y: y1 - c))
    p.addLine(to: CGPoint(x: x0, y: y0 + k))
    p.addCurve(to: CGPoint(x: x0 + k, y: y0), control1: CGPoint(x: x0, y: y0 + c), control2: CGPoint(x: x0 + c, y: y0))
    p.closeSubpath()
    return p
}

/// Renders the icon at `size` px (square). Drawing is done in a 1024-unit space and scaled.
func render(size: Int) -> CGImage {
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.interpolationQuality = .high
    ctx.setShouldAntialias(true)
    let s = CGFloat(size) / 1024
    ctx.scaleBy(x: s, y: s)
    // Core Graphics is y-up; flip so the numbers below read top-down like a design file.
    ctx.translateBy(x: 0, y: 1024)
    ctx.scaleBy(x: 1, y: -1)

    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let shape = squircle(body, radius: 185)

    // Drop shadow (macOS icons sit slightly above the surface).
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: 10 * s), blur: 28 * s, color: rgb(0x000000, 0.32))
    ctx.addPath(shape)
    ctx.setFillColor(rgb(0x1F4FD1))
    ctx.fillPath()
    ctx.restoreGState()

    // Body: vertical blue gradient.
    ctx.saveGState()
    ctx.addPath(shape)
    ctx.clip()
    let bg = CGGradient(colorsSpace: cs, colors: [rgb(0x5AA9F8), rgb(0x2F7BF6), rgb(0x1A47C2)] as CFArray,
                        locations: [0, 0.45, 1])!
    ctx.drawLinearGradient(bg, start: CGPoint(x: 512, y: 100), end: CGPoint(x: 512, y: 924), options: [])
    // Soft top sheen.
    let sheen = CGGradient(colorsSpace: cs, colors: [rgb(0xFFFFFF, 0.22), rgb(0xFFFFFF, 0)] as CFArray,
                           locations: [0, 1])!
    ctx.drawLinearGradient(sheen, start: CGPoint(x: 512, y: 100), end: CGPoint(x: 512, y: 520), options: [])
    ctx.restoreGState()

    // Inner hairline so the edge reads on dark and light backgrounds.
    ctx.saveGState()
    ctx.addPath(squircle(body.insetBy(dx: 2, dy: 2), radius: 183))
    ctx.setStrokeColor(rgb(0xFFFFFF, 0.18))
    ctx.setLineWidth(4)
    ctx.strokePath()
    ctx.restoreGState()

    let center = CGPoint(x: 512, y: 540)
    let radius: CGFloat = 268
    // Gauge: 270° track, open at the bottom. Angles are in the flipped (y-down) space.
    let start = CGFloat.pi * 0.75, end = CGFloat.pi * 2.25
    ctx.setLineCap(.round)

    ctx.saveGState()
    ctx.addArc(center: center, radius: radius, startAngle: start, endAngle: end, clockwise: false)
    ctx.setStrokeColor(rgb(0xFFFFFF, 0.26))
    ctx.setLineWidth(54)
    ctx.strokePath()
    ctx.restoreGState()

    // Filled part of the gauge (about 80%), white with a soft glow.
    let fillEnd = start + (end - start) * 0.80
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 18 * s, color: rgb(0xFFFFFF, 0.45))
    ctx.addArc(center: center, radius: radius, startAngle: start, endAngle: fillEnd, clockwise: false)
    ctx.setStrokeColor(rgb(0xFFFFFF))
    ctx.setLineWidth(54)
    ctx.strokePath()
    ctx.restoreGState()

    // Pulse line across the middle: flat, small bump, tall spike, dip, flat.
    let pulse = CGMutablePath()
    let y = center.y + 10
    pulse.move(to: CGPoint(x: 322, y: y))
    pulse.addLine(to: CGPoint(x: 412, y: y))
    pulse.addLine(to: CGPoint(x: 446, y: y - 46))
    pulse.addLine(to: CGPoint(x: 486, y: y + 70))
    pulse.addLine(to: CGPoint(x: 540, y: y - 150))
    pulse.addLine(to: CGPoint(x: 586, y: y + 96))
    pulse.addLine(to: CGPoint(x: 618, y: y))
    pulse.addLine(to: CGPoint(x: 702, y: y))
    ctx.saveGState()
    ctx.setLineJoin(.round)
    ctx.setLineCap(.round)
    ctx.setShadow(offset: CGSize(width: 0, height: 6 * s), blur: 14 * s, color: rgb(0x0B2A80, 0.45))
    ctx.addPath(pulse)
    ctx.setStrokeColor(rgb(0x34C76F))   // the app's "ok" green
    ctx.setLineWidth(40)
    ctx.strokePath()
    ctx.restoreGState()

    // Small check-dot at the end of the gauge fill.
    let dot = CGPoint(x: center.x + radius * cos(fillEnd), y: center.y + radius * sin(fillEnd))
    ctx.setFillColor(rgb(0x34C76F))
    ctx.fillEllipse(in: CGRect(x: dot.x - 20, y: dot.y - 20, width: 40, height: 40))

    return ctx.makeImage()!
}

func writePNG(_ image: CGImage, to url: URL) throws {
    let rep = NSBitmapImageRep(cgImage: image)
    guard let data = rep.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "make-icon", code: 1, userInfo: [NSLocalizedDescriptionKey: "PNG encode failed"])
    }
    try data.write(to: url)
}

let fm = FileManager.default
let iconset = fm.temporaryDirectory.appendingPathComponent("AppIcon-\(UUID().uuidString).iconset")
try fm.createDirectory(at: iconset, withIntermediateDirectories: true)
defer { try? fm.removeItem(at: iconset) }

for base in [16, 32, 128, 256, 512] {
    try writePNG(render(size: base), to: iconset.appendingPathComponent("icon_\(base)x\(base).png"))
    try writePNG(render(size: base * 2), to: iconset.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
try writePNG(render(size: 1024), to: outPNG)

let task = Process()
task.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
task.arguments = ["-c", "icns", iconset.path, "-o", outICNS.path]
try task.run()
task.waitUntilExit()
guard task.terminationStatus == 0 else { fatalError("iconutil failed (\(task.terminationStatus))") }
print("Wrote \(outICNS.path)")
print("Wrote \(outPNG.path)")
