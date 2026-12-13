// A run for Strava: a TCX file (Garmin's Training Center format, which Strava reads) with every
// run and walk block as its own lap, heart rate, GPS, cumulative distance, cadence and power on
// a five-second grid, plus the activity's name and a heart-led description.
//
// Positions come from the route's own times (older runs without them: spread evenly over the run),
// interpolated between neighbours. Distance is integrated
// from the speed series and scaled to the run's recorded distance so Strava shows the same miles.

import Foundation

public enum StravaExport {
    public static func externalId(_ s: CompactSession) -> String {
        "zonetwo-" + s.startedAt.filter { $0.isNumber }
    }

    /// "Saturday morning run-walk".
    public static func name(_ s: CompactSession) -> String {
        let base = DateParse.iso(s.startedAt).map { RouteHeart.title($0) } ?? "Run"
        return s.stats.hrBlocks != nil || s.title.hasPrefix("Run-walk") ? base + "-walk" : base
    }

    public static func description(_ s: CompactSession, miles: Bool = true) -> String {
        var lines: [String] = []
        let kind = s.title
        lines.append("\(kind). Heart band \(Int(s.plan.floorBpm))–\(Int(s.plan.ceilingBpm)) bpm.")
        var heart: [String] = []
        if let sh = RouteHeart.shares(s) { heart.append("\(sh.inBand)% in my band") }
        if let a = s.stats.avgHr { heart.append("avg \(a) bpm") }
        if let p = s.stats.hrBlocks?.peakRunHr ?? s.stats.maxHr { heart.append("peak \(p)") }
        if !heart.isEmpty { lines.append(heart.joined(separator: " · ")) }
        if let hb = s.stats.hrBlocks, hb.runBlocks > 0 {
            lines.append("\(hb.blocksFull) of \(hb.runBlocks) run blocks in full under the ceiling.")
        }
        lines.append("Coached by Zone Two. Run by heart.")
        return lines.joined(separator: "\n")
    }

    /// Seconds-since-start → cumulative metres, from the speed series (decimetres per second).
    static func distances(_ s: CompactSession) -> [Double] {
        var out: [Double] = [], d = 0.0
        for i in s.t.indices {
            if i > 0 {
                let dt = Double(s.t[i] - s.t[i - 1])
                let v = Double(s.spd[i] ?? s.spd[i - 1] ?? 0) / 10
                d += max(0, v) * dt
            }
            out.append(d)
        }
        let target = Double(s.stats.distanceM)
        if target > 0, d > 0 { out = out.map { $0 * target / d } }
        return out
    }

    /// Position at `t` seconds, interpolated along the route.
    static func position(_ s: CompactSession, t: Double, duration: Double) -> (Double, Double)? {
        if let rt = s.routeT, rt.count == s.route.count, rt.count >= 2, s.route.allSatisfy({ $0.count == 2 }) {
            let r = s.route
            guard let j = rt.firstIndex(where: { Double($0) >= t }) else { return (r[r.count - 1][0], r[r.count - 1][1]) }
            if j == 0 { return (r[0][0], r[0][1]) }
            let f = (t - Double(rt[j - 1])) / max(1, Double(rt[j] - rt[j - 1]))
            return (r[j - 1][0] + (r[j][0] - r[j - 1][0]) * f, r[j - 1][1] + (r[j][1] - r[j - 1][1]) * f)
        }
        let r = s.route.filter { $0.count == 2 }
        guard r.count >= 2, duration > 0 else { return r.first.map { ($0[0], $0[1]) } }
        let x = min(1, max(0, t / duration)) * Double(r.count - 1)
        let i = min(r.count - 2, Int(x)), f = x - Double(i)
        return (r[i][0] + (r[i + 1][0] - r[i][0]) * f, r[i][1] + (r[i + 1][1] - r[i][1]) * f)
    }

    public static func tcx(_ raw: CompactSession) -> String {
        let s = raw.cleaned()
        let start = DateParse.iso(s.startedAt) ?? Date(timeIntervalSince1970: 0)
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        func at(_ t: Int) -> String { iso.string(from: start.addingTimeInterval(Double(t))) }
        let duration = Double(s.t.last ?? s.stats.durationS)
        let dist = distances(s)

        // Laps: one per block label; a run with no labels is one lap.
        var bounds: [(from: Int, to: Int, label: String)] = []
        let labels = s.labels.sorted { $0.t < $1.t }
        if labels.isEmpty {
            bounds = [(0, Int(duration), "run")]
        } else {
            for (k, l) in labels.enumerated() {
                let end = k + 1 < labels.count ? labels[k + 1].t : Int(duration)
                if end > l.t { bounds.append((l.t, end, l.label)) }
            }
            if let first = bounds.first, first.from > 0 { bounds[0] = (0, first.to, first.label) }
        }

        func esc(_ x: String) -> String {
            x.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
        }

        var x = """
        <?xml version="1.0" encoding="UTF-8"?>
        <TrainingCenterDatabase xmlns="http://www.garmin.com/xmlschemas/TrainingCenterDatabase/v2" xmlns:ns3="http://www.garmin.com/xmlschemas/ActivityExtension/v2">
          <Activities>
            <Activity Sport="Running">
              <Id>\(at(0))</Id>

        """
        for b in bounds {
            let idx = s.t.indices.filter { s.t[$0] >= b.from && (s.t[$0] < b.to || (b.to == Int(duration) && s.t[$0] <= b.to)) }
            guard !idx.isEmpty else { continue }
            let hrs = idx.compactMap { s.hr[$0] }
            let lapDist = (dist[idx.last!] - dist[idx.first!])
            x += "      <Lap StartTime=\"\(at(b.from))\">\n"
            x += "        <TotalTimeSeconds>\(b.to - b.from)</TotalTimeSeconds>\n"
            x += "        <DistanceMeters>\(String(format: "%.1f", max(0, lapDist)))</DistanceMeters>\n"
            x += "        <Calories>0</Calories>\n"
            if !hrs.isEmpty {
                x += "        <AverageHeartRateBpm><Value>\(Int((Double(hrs.reduce(0, +)) / Double(hrs.count)).rounded()))</Value></AverageHeartRateBpm>\n"
                x += "        <MaximumHeartRateBpm><Value>\(hrs.max()!)</Value></MaximumHeartRateBpm>\n"
            }
            x += "        <Intensity>\(b.label == "run" ? "Active" : "Resting")</Intensity>\n"
            x += "        <TriggerMethod>Manual</TriggerMethod>\n"
            x += "        <Notes>\(esc(b.label))</Notes>\n"
            x += "        <Track>\n"
            for i in idx {
                x += "          <Trackpoint>\n            <Time>\(at(s.t[i]))</Time>\n"
                if let (lat, lon) = position(s, t: Double(s.t[i]), duration: duration) {
                    x += "            <Position><LatitudeDegrees>\(String(format: "%.6f", lat))</LatitudeDegrees><LongitudeDegrees>\(String(format: "%.6f", lon))</LongitudeDegrees></Position>\n"
                }
                x += "            <DistanceMeters>\(String(format: "%.1f", dist[i]))</DistanceMeters>\n"
                if let h = s.hr[i] { x += "            <HeartRateBpm><Value>\(h)</Value></HeartRateBpm>\n" }
                var ext = ""
                if let v = s.spd[i] { ext += "<ns3:Speed>\(String(format: "%.2f", Double(v) / 10))</ns3:Speed>" }
                if let c = s.cad?[safe: i] ?? nil { ext += "<ns3:RunCadence>\(c / 2)</ns3:RunCadence>" }
                if let w = s.pwr?[safe: i] ?? nil { ext += "<ns3:Watts>\(w)</ns3:Watts>" }
                if !ext.isEmpty { x += "            <Extensions><ns3:TPX>\(ext)</ns3:TPX></Extensions>\n" }
                x += "          </Trackpoint>\n"
            }
            x += "        </Track>\n      </Lap>\n"
        }
        x += """
              <Creator xsi:type="Device_t" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance"><Name>Zone Two</Name></Creator>
            </Activity>
          </Activities>
        </TrainingCenterDatabase>

        """
        return x
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
