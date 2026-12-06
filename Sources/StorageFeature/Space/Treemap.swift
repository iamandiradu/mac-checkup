import Foundation
import CoreGraphics

/// Squarified treemap layout (Bruls, Huizing, van Wijk). Pure: areas are proportional to weights and every
/// rectangle stays inside `rect`.
public enum Treemap {

    public static func layout(_ items: [(id: String, weight: Double)], in rect: CGRect) -> [(id: String, rect: CGRect)] {
        let positive = items.filter { $0.weight > 0 }.sorted { $0.weight > $1.weight }
        guard !positive.isEmpty, rect.width > 0, rect.height > 0 else { return [] }
        let total = positive.reduce(0) { $0 + $1.weight }
        let area = Double(rect.width * rect.height)
        let scaled = positive.map { (id: $0.id, area: $0.weight / total * area) }
        var out: [(id: String, rect: CGRect)] = []
        var remaining = rect
        var row: [(id: String, area: Double)] = []
        var i = 0
        while i < scaled.count {
            let item = scaled[i]
            let side = Double(min(remaining.width, remaining.height))
            if row.isEmpty || worst(row + [item], side: side) <= worst(row, side: side) {
                row.append(item); i += 1
            } else {
                remaining = place(row, in: remaining, into: &out)
                row = []
            }
        }
        if !row.isEmpty { _ = place(row, in: remaining, into: &out) }
        return out
    }

    /// Worst aspect ratio of a row laid along a side of length `side`.
    static func worst(_ row: [(id: String, area: Double)], side: Double) -> Double {
        let s = row.reduce(0) { $0 + $1.area }
        guard s > 0, side > 0 else { return .infinity }
        let maxA = row.map(\.area).max() ?? 0, minA = row.map(\.area).min() ?? 0
        let w2 = side * side
        return max(w2 * maxA / (s * s), (s * s) / (w2 * max(minA, 1e-12)))
    }

    /// Lays a row along the shorter side; returns the remaining rectangle.
    static func place(_ row: [(id: String, area: Double)], in r: CGRect, into out: inout [(id: String, rect: CGRect)]) -> CGRect {
        let s = row.reduce(0) { $0 + $1.area }
        if r.width >= r.height {
            // vertical strip on the left
            let w = CGFloat(s / Double(r.height))
            var y = r.minY
            for (k, item) in row.enumerated() {
                let h = k == row.count - 1 ? r.maxY - y : CGFloat(item.area / Double(w))
                out.append((item.id, CGRect(x: r.minX, y: y, width: min(w, r.width), height: max(0, h))))
                y += h
            }
            return CGRect(x: r.minX + w, y: r.minY, width: max(0, r.width - w), height: r.height)
        } else {
            let h = CGFloat(s / Double(r.width))
            var x = r.minX
            for (k, item) in row.enumerated() {
                let w = k == row.count - 1 ? r.maxX - x : CGFloat(item.area / Double(h))
                out.append((item.id, CGRect(x: x, y: r.minY, width: max(0, w), height: min(h, r.height))))
                x += w
            }
            return CGRect(x: r.minX, y: r.minY + h, width: r.width, height: max(0, r.height - h))
        }
    }
}
