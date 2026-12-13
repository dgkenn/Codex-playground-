// Your runs, yours: GPX (route with times and heart rate, for any map or analysis tool), CSV (every
// five-second sample, for spreadsheets), and a CSV of every run's summary. TCX is StravaExport's.
// Treadmill runs are corrected here too: the runner enters what the treadmill said, and the run's
// distance and speeds are scaled to it; the factor learned improves the next one.

import Foundation

public enum RunExport {
    static func iso(_ d: Date) -> String {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime]; return f.string(from: d)
    }

    public static func gpx(_ raw: CompactSession) -> String {
        let s = raw.cleaned()
        let start = DateParse.iso(s.startedAt) ?? Date(timeIntervalSince1970: 0)
        var x = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1" creator="Zone Two" xmlns="http://www.topografix.com/GPX/1/1" xmlns:gpxtpx="http://www.garmin.com/xmlschemas/TrackPointExtension/v1">
          <metadata><name>\(StravaExport.name(s))</name><time>\(iso(start))</time></metadata>
          <trk><name>\(StravaExport.name(s))</name><type>running</type><trkseg>

        """
        for i in s.route.indices where s.route[i].count == 2 {
            let t = s.routeTime(i)
            let hr = nearestHr(s, t: t)
            x += "      <trkpt lat=\"\(String(format: "%.6f", s.route[i][0]))\" lon=\"\(String(format: "%.6f", s.route[i][1]))\"><time>\(iso(start.addingTimeInterval(t)))</time>"
            if let hr { x += "<extensions><gpxtpx:TrackPointExtension><gpxtpx:hr>\(hr)</gpxtpx:hr></gpxtpx:TrackPointExtension></extensions>" }
            x += "</trkpt>\n"
        }
        x += "    </trkseg></trk>\n</gpx>\n"
        return x
    }

    static func nearestHr(_ s: CompactSession, t: Double) -> Int? {
        guard !s.t.isEmpty else { return nil }
        var best = 0
        for i in s.t.indices where abs(Double(s.t[i]) - t) < abs(Double(s.t[best]) - t) { best = i }
        return abs(Double(s.t[best]) - t) <= 10 ? s.hr[best] : nil
    }

    public static func csv(_ raw: CompactSession) -> String {
        let s = raw.cleaned()
        let start = DateParse.iso(s.startedAt) ?? Date(timeIntervalSince1970: 0)
        let dist = StravaExport.distances(s)
        let labels = s.labels.sorted { $0.t < $1.t }
        var out = "seconds,time,phase,heart_rate,speed_mps,distance_m,cadence_spm,power_w\n"
        for i in s.t.indices {
            let t = s.t[i]
            let phase = labels.last { $0.t <= t }?.label ?? ""
            let cells: [String] = [
                "\(t)", iso(start.addingTimeInterval(Double(t))), phase,
                s.hr[i].map { "\($0)" } ?? "",
                s.spd[i].map { String(format: "%.2f", Double($0) / 10) } ?? "",
                String(format: "%.1f", dist[i]),
                (s.cad?[safe: i] ?? nil).map { "\($0)" } ?? "",
                (s.pwr?[safe: i] ?? nil).map { "\($0)" } ?? "",
            ]
            out += cells.joined(separator: ",") + "\n"
        }
        return out
    }

    public static func summaryCSV(_ runs: [CompactSession]) -> String {
        var out = "started_at,name,source,surface,duration_s,distance_m,avg_pace_s_per_km,avg_hr,max_hr,ceiling_bpm,floor_bpm,blocks_full,blocks,rpe\n"
        for s in runs.sorted(by: { $0.startedAt < $1.startedAt }) {
            let name = StravaExport.name(s).replacingOccurrences(of: ",", with: " ")
            let cells: [String] = [
                s.startedAt, name, s.stats.source, s.surface, "\(s.stats.durationS)", "\(s.stats.distanceM)",
                s.stats.avgPaceSecKm.map { String(format: "%.0f", $0) } ?? "", s.stats.avgHr.map { "\($0)" } ?? "",
                s.stats.maxHr.map { "\($0)" } ?? "", "\(Int(s.plan.ceilingBpm))", "\(Int(s.plan.floorBpm))",
                s.stats.hrBlocks.map { "\($0.blocksFull)" } ?? "", s.stats.hrBlocks.map { "\($0.runBlocks)" } ?? "",
                s.effort?.rpe.map { "\($0)" } ?? "",
            ]
            out += cells.joined(separator: ",") + "\n"
        }
        return out
    }
}

public enum Treadmill {
    public static func isTreadmill(_ s: CompactSession) -> Bool { s.surface == "treadmill" || s.plan.treadmill == true }

    /// The run with its distance (and speeds, pace, splits) scaled so the total is `actualM`.
    public static func calibrated(_ s: CompactSession, actualM: Double) -> CompactSession? {
        guard actualM > 0, s.stats.distanceM > 0,
              var json = try? JSONSerialization.jsonObject(with: Data(s.json().utf8)) as? [String: Any],
              var stats = json["stats"] as? [String: Any] else { return nil }
        let k = actualM / Double(s.stats.distanceM)
        stats["distanceM"] = Int(actualM.rounded())
        if let p = s.stats.avgPaceSecKm { stats["avgPaceSecKm"] = p / k }
        stats["splits"] = nil
        json["stats"] = stats
        if let spd = json["spd"] as? [Any] { json["spd"] = spd.map { v -> Any in (v as? Int).map { Int((Double($0) * k).rounded()) } ?? NSNull() } }
        guard let data = try? JSONSerialization.data(withJSONObject: json) else { return nil }
        return try? CompactSession.decode(data)
    }

    /// The running correction: the mean of the factors seen so far (treadmill ÷ watch).
    public static func factor(_ history: [Double]) -> Double? {
        let ok = history.filter { $0 > 0.6 && $0 < 1.6 }
        return ok.isEmpty ? nil : ok.reduce(0, +) / Double(ok.count)
    }
}
