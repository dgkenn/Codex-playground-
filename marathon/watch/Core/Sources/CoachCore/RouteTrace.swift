// The GPS line, kept faithful to the streets. The watch hands over every fix (about one a second)
// with its accuracy; a fix is kept when it is good (±25 m or better) and has moved a few metres
// from the last one kept, with its time. At the finish the line is lightly smoothed (to take out
// GPS wobble on a straight road) and simplified with Douglas–Peucker at 2 m, which keeps every
// corner and drops the redundant points on straights: a 40-minute run is a few hundred points.

import Foundation

public struct RoutePoint: Equatable, Sendable {
    public let t: Int
    public let lat: Double
    public let lon: Double
    public init(t: Int, lat: Double, lon: Double) { self.t = t; self.lat = lat; self.lon = lon }
}

public enum RouteTrace {
    public static let maxAccuracyM = 25.0
    public static let minStepM = 3.0
    public static let toleranceM = 2.0

    /// Metres between two points (equirectangular: exact enough over a run's few metres).
    public static func distance(_ a: RoutePoint, _ b: RoutePoint) -> Double {
        let k = 111_320.0, x = (b.lon - a.lon) * k * cos((a.lat + b.lat) / 2 * .pi / 180), y = (b.lat - a.lat) * k
        return (x * x + y * y).squareRoot()
    }

    /// Weighted three-point smoothing; the ends stay where they are.
    public static func smooth(_ p: [RoutePoint]) -> [RoutePoint] {
        guard p.count > 2 else { return p }
        var out = [p[0]]
        for i in 1..<(p.count - 1) {
            out.append(RoutePoint(t: p[i].t, lat: 0.25 * p[i - 1].lat + 0.5 * p[i].lat + 0.25 * p[i + 1].lat,
                                  lon: 0.25 * p[i - 1].lon + 0.5 * p[i].lon + 0.25 * p[i + 1].lon))
        }
        out.append(p[p.count - 1])
        return out
    }

    /// Douglas–Peucker: drop points within `tolerance` metres of the line through their neighbours.
    public static func simplify(_ p: [RoutePoint], tolerance: Double = toleranceM) -> [RoutePoint] {
        guard p.count > 2 else { return p }
        let lat0 = p[0].lat, k = 111_320.0, kx = k * cos(lat0 * .pi / 180)
        let xy = p.map { (($0.lon - p[0].lon) * kx, ($0.lat - p[0].lat) * k) }
        var keep = [Bool](repeating: false, count: p.count)
        keep[0] = true; keep[p.count - 1] = true
        var stack = [(0, p.count - 1)]
        while let (a, b) = stack.popLast() {
            guard b > a + 1 else { continue }
            let (ax, ay) = xy[a], (bx, by) = xy[b]
            let dx = bx - ax, dy = by - ay, len2 = dx * dx + dy * dy
            var worst = -1.0, at = a
            for i in (a + 1)..<b {
                let (px, py) = xy[i]
                let d: Double
                if len2 == 0 {
                    d = ((px - ax) * (px - ax) + (py - ay) * (py - ay)).squareRoot()
                } else {
                    let u = max(0, min(1, ((px - ax) * dx + (py - ay) * dy) / len2))
                    let qx = ax + u * dx - px, qy = ay + u * dy - py
                    d = (qx * qx + qy * qy).squareRoot()
                }
                if d > worst { worst = d; at = i }
            }
            if worst > tolerance { keep[at] = true; stack.append((a, at)); stack.append((at, b)) }
        }
        return p.indices.filter { keep[$0] }.map { p[$0] }
    }

    /// The line as it goes into the session.
    public static func finish(_ p: [RoutePoint]) -> [RoutePoint] { simplify(smooth(p)) }
}
