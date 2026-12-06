import SwiftUI
import CheckupCore

/// Land outline (Natural Earth 1:110m, public domain, via world-atlas, ISC — simplified to ~0.4°; rings "lon,lat" in tenths of a degree).
enum WorldLand {
    static let rings: [[CGPoint]] = {
        guard let d = NetResources.data("world-land", "txt"), let s = String(data: d, encoding: .utf8) else { return [] }
        return parse(s)
    }()

    static func parse(_ s: String) -> [[CGPoint]] {
        s.split(separator: "|").map { ring in
            ring.split(separator: " ").compactMap { pt -> CGPoint? in
                let p = pt.split(separator: ",")
                guard p.count == 2, let lon = Double(p[0]), let lat = Double(p[1]) else { return nil }
                return CGPoint(x: lon / 10, y: lat / 10)
            }
        }.filter { $0.count > 2 }
    }
}

struct MapPoint: Equatable, Identifiable {
    var lat: Double
    var lon: Double
    var label: String
    var precise: Bool
    var isTarget: Bool
    var id: String { "\(label)|\(lat)|\(lon)" }
}

/// Equirectangular map with auto-zoom on the points, arcs between consecutive points, hollow dots for approximate places.
struct WorldMapView: View {
    let points: [MapPoint]
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var scheme

    /// Visible lon/lat box around the points with a margin, never smaller than 30° x 18°. Pure.
    static func viewport(_ pts: [MapPoint], aspect: Double) -> (minLon: Double, maxLon: Double, minLat: Double, maxLat: Double) {
        guard !pts.isEmpty else { return (-180, 180, -60, 85) }
        var minLon = pts.map(\.lon).min()!, maxLon = pts.map(\.lon).max()!
        var minLat = pts.map(\.lat).min()!, maxLat = pts.map(\.lat).max()!
        let padLon = max(8, (maxLon - minLon) * 0.25), padLat = max(5, (maxLat - minLat) * 0.25)
        minLon -= padLon; maxLon += padLon; minLat -= padLat; maxLat += padLat
        var w = max(30, maxLon - minLon), h = max(18, maxLat - minLat)
        if w / h < aspect { w = h * aspect } else { h = w / aspect }
        let cLon = (minLon + maxLon) / 2, cLat = (minLat + maxLat) / 2
        return (max(-180, cLon - w / 2), min(180, cLon + w / 2), max(-85, cLat - h / 2), min(85, cLat + h / 2))
    }

    var body: some View {
        let p = Palette.current(scheme)
        Canvas { ctx, size in
            let vp = Self.viewport(points, aspect: Double(size.width / max(1, size.height)))
            func proj(_ lon: Double, _ lat: Double) -> CGPoint {
                CGPoint(x: (lon - vp.minLon) / (vp.maxLon - vp.minLon) * size.width, y: (vp.maxLat - lat) / (vp.maxLat - vp.minLat) * size.height)
            }
            var land = Path()
            for ring in WorldLand.rings {
                guard let f = ring.first else { continue }
                land.move(to: proj(f.x, f.y))
                for q in ring.dropFirst() { land.addLine(to: proj(q.x, q.y)) }
                land.closeSubpath()
            }
            ctx.fill(land, with: .color(.secondary.opacity(0.18)))
            ctx.stroke(land, with: .color(.secondary.opacity(0.3)), lineWidth: 0.5)
            for (a, b) in zip(points, points.dropFirst()) where a.label != b.label {
                let pa = proj(a.lon, a.lat), pb = proj(b.lon, b.lat)
                let mid = CGPoint(x: (pa.x + pb.x) / 2, y: min(pa.y, pb.y) - abs(pa.x - pb.x) * 0.2 - 6)
                var arc = Path(); arc.move(to: pa); arc.addQuadCurve(to: pb, control: mid)
                ctx.stroke(arc, with: .color(theme.chart.opacity(0.8)), lineWidth: 1.5)
            }
            var placed: [String: CGPoint] = [:]
            for m in points {
                let c = proj(m.lon, m.lat)
                let r: CGFloat = m.isTarget ? 5 : 4
                let dot = Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
                if m.precise { ctx.fill(dot, with: .color(m.isTarget ? p.ok : theme.chart)) }
                else { ctx.stroke(dot, with: .color(theme.chart), lineWidth: 1.5) }
                placed[m.label] = c
            }
            for (label, c) in placed {
                ctx.draw(Text(label).font(.caption2), at: CGPoint(x: c.x + 6, y: c.y - 8), anchor: .leading)
            }
        }
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.03)))
    }

    /// Merges consecutive hops in the same place: "8, 9 · Bucharest".
    static func merged(_ items: [(hop: Int, place: GeoPlaces.Place, target: Bool)]) -> [MapPoint] {
        var out: [MapPoint] = []
        var hopsAt: [String: [Int]] = [:]
        for i in items {
            let key = "\(i.place.lat),\(i.place.lon)"
            hopsAt[key, default: []].append(i.hop)
        }
        var seen = Set<String>()
        for i in items {
            let key = "\(i.place.lat),\(i.place.lon)"
            guard !seen.contains(key) else { continue }
            seen.insert(key)
            let hops = hopsAt[key]!.map(String.init).joined(separator: ", ")
            out.append(MapPoint(lat: i.place.lat, lon: i.place.lon, label: "\(hops) · \(i.place.label)", precise: i.place.precise,
                                isTarget: items.filter { "\($0.place.lat),\($0.place.lon)" == key }.contains { $0.target }))
        }
        return out
    }
}
