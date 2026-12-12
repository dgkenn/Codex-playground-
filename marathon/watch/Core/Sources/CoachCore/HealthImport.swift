// Runs recorded by other apps and watches (Apple's Workout app, Garmin Connect, Strava, Polar Flow,
// Coros, Fitbit… anything that writes running workouts to Apple Health) become sessions here, so
// load, zones and progress see every run, not just Pace Coach's. They are not judged on the ladder.
//
// The iPhone reads the samples (Health.swift); this file turns them into the same 5-second session
// grid the watch writes. There are no blocks, so running and walking are told apart by speed.

import Foundation

public struct WorkoutSamples: Sendable {
    public var start: Date
    public var end: Date
    /// Who recorded it ("Garmin Connect", "Workout"…).
    public var sourceName: String
    /// Distance and steps from the workout's own totals when the samples are thin.
    public var totalDistanceM: Double?
    public var hr: [(at: Date, bpm: Double)] = []
    /// Distance pieces: each covers [start, end].
    public var distance: [(start: Date, end: Date, m: Double)] = []
    public var speed: [(at: Date, mps: Double)] = []
    public var power: [(at: Date, w: Double)] = []
    public var steps: [(start: Date, end: Date, count: Double)] = []
    public var route: [(at: Date, lat: Double, lon: Double)] = []
    /// Where it came in from ("Apple Health", "Strava").
    public var via = "Apple Health"

    public init(start: Date, end: Date, sourceName: String, totalDistanceM: Double? = nil) {
        self.start = start; self.end = end; self.sourceName = sourceName; self.totalDistanceM = totalDistanceM
    }
}

public enum HealthImport {
    /// Faster than this is running (the web app's jog threshold).
    public static let runMps = 1.95
    public static let step = 5

    public static func session(_ w: WorkoutSamples) -> CompactSession? {
        let total = Int(w.end.timeIntervalSince(w.start).rounded())
        guard total >= 300 else { return nil }
        let n = total / step + 1
        let ts = (0..<n).map { $0 * step }
        func at(_ i: Int) -> Date { w.start.addingTimeInterval(Double(ts[i])) }

        // Heart rate: the nearest reading within 10 s.
        let hrSorted = w.hr.sorted { $0.at < $1.at }
        var hr = [Int?](repeating: nil, count: n), k = 0
        for i in 0..<n {
            let t = at(i)
            while k + 1 < hrSorted.count && hrSorted[k + 1].at <= t { k += 1 }
            var best: (d: Double, v: Double)?
            for j in [k, k + 1] where j < hrSorted.count {
                let d = abs(hrSorted[j].at.timeIntervalSince(t))
                if d <= 10 && (best == nil || d < best!.d) { best = (d, hrSorted[j].bpm) }
            }
            hr[i] = best.map { Int($0.v.rounded()) }
        }

        // Cumulative distance on the grid (pieces spread evenly over their span).
        var cum = [Double](repeating: 0, count: n)
        for p in w.distance {
            let a = p.start.timeIntervalSince(w.start), b = max(p.end.timeIntervalSince(w.start), a + 1)
            for i in 0..<n {
                let t = Double(ts[i])
                if t >= b { cum[i] += p.m } else if t > a { cum[i] += p.m * (t - a) / (b - a) }
            }
        }
        // Speed: the app's own speed samples where it wrote them, else distance over 10 s.
        let spdSorted = w.speed.sorted { $0.at < $1.at }
        var spd = [Double?](repeating: nil, count: n)
        for i in 0..<n {
            if let s = spdSorted.last(where: { abs($0.at.timeIntervalSince(at(i))) <= 6 }) { spd[i] = s.mps; continue }
            if !w.distance.isEmpty, i >= 2 { spd[i] = max(0, (cum[i] - cum[i - 2]) / Double(2 * step)) }
        }
        // Smooth over 15 s before telling running from walking.
        let smooth: [Double?] = (0..<n).map { i in
            let xs = (max(0, i - 1)...min(n - 1, i + 1)).compactMap { spd[$0] }
            return xs.isEmpty ? nil : xs.reduce(0, +) / Double(xs.count)
        }
        var labels: [SessionLabel] = [SessionLabel(t: 0, label: "")]
        var cur = "", runS = 0
        for i in 0..<n {
            guard let v = smooth[i] else { continue }
            let l = v >= runMps ? "run" : "walk"
            if l == "run" { runS += step }
            if l != cur {
                // A change must hold 20 s (four samples) to count, so a stoplight is not a walk block.
                let ahead = (i..<min(n, i + 4)).allSatisfy { j in smooth[j].map { ($0 >= runMps ? "run" : "walk") == l } ?? true }
                if ahead || cur == "" { labels.append(SessionLabel(t: ts[i], label: l)); cur = l }
            }
        }
        let pwr: [Int?] = (0..<n).map { i in
            w.power.last(where: { abs($0.at.timeIntervalSince(at(i))) <= 6 }).map { Int($0.w.rounded()) }
        }
        let cad: [Int?] = (0..<n).map { i in
            let t = at(i)
            guard let s = w.steps.first(where: { $0.start <= t && $0.end >= t }), s.end > s.start else { return nil }
            let spm = s.count / s.end.timeIntervalSince(s.start) * 60
            return spm > 40 && spm < 250 ? Int(spm.rounded()) : nil
        }

        let distance = w.totalDistanceM ?? cum.last ?? 0
        let known = hr.compactMap { $0 }
        var splits: [SessionSplit] = []
        var next = 1609.344, lastT = 0
        for i in 0..<n where cum[i] >= next {
            splits.append(SessionSplit(n: splits.count + 1, atS: ts[i], tookS: ts[i] - lastT, paceSecKm: Double(ts[i] - lastT) / 1.609344))
            lastT = ts[i]; next += 1609.344
        }
        let moving = smooth.filter { ($0 ?? 0) > 0.5 }.count * step
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let routeStep = w.route.enumerated().filter { $0.offset % 15 == 0 }.map { [($0.element.lat * 1e5).rounded() / 1e5, ($0.element.lon * 1e5).rounded() / 1e5] }
        let stats = SessionStats(
            durationS: total, movingS: moving, distanceM: Int(distance.rounded()),
            avgPaceSecKm: distance > 50 && moving > 0 ? Double(moving) / (distance / 1000) : nil,
            avgHr: known.isEmpty ? nil : Int((Double(known.reduce(0, +)) / Double(known.count)).rounded()),
            maxHr: known.max(), minHr: known.min(),
            hrCoveragePct: Int((100 * Double(known.count) / Double(n)).rounded()),
            runningS: runS, ascentM: nil, descentM: nil, gradeKnownPct: nil,
            splits: splits, source: "health", hrBlocks: nil,
            avgCadence: mean(cad, where: smooth.map { ($0 ?? 0) >= runMps }),
            avgPowerW: mean(pwr, where: smooth.map { ($0 ?? 0) >= runMps }), hrBandPct: nil)
        let minutes = Int((Double(total) / 60).rounded())
        return CompactSession(
            schemaVersion: 2, startedAt: iso.string(from: w.start),
            title: "Run: \(minutes) min (\(w.sourceName))", mode: "continuous", surface: "road",
            notes: "Imported from \(w.via), recorded by \(w.sourceName).",
            stats: stats, stepS: step, t0: 0, nFull: total, t: ts, hr: hr,
            spd: spd.map { $0.map { Int(($0 * 10).rounded()) } },
            grd: Array(repeating: nil, count: n), acc: Array(repeating: nil, count: n),
            labels: labels, route: routeStep, log: [], plan: .standard, alt: nil, effort: nil,
            cad: cad.contains { $0 != nil } ? cad : nil, pwr: pwr.contains { $0 != nil } ? pwr : nil)
    }

    static func mean(_ xs: [Int?], where keep: [Bool]) -> Int? {
        let v = zip(xs, keep).compactMap { $1 ? $0 : nil }
        return v.isEmpty ? nil : Int((Double(v.reduce(0, +)) / Double(v.count)).rounded())
    }

    /// Already here: a session that started within 10 minutes of this workout (the watch's own run,
    /// which Pace Coach also saves to Health, or one imported before).
    public static func isDuplicate(_ start: Date, of existing: [CompactSession]) -> Bool {
        existing.contains { s in DateParse.iso(s.startedAt).map { abs($0.timeIntervalSince(start)) < 600 } ?? false }
    }
}

extension CompactSession {
    /// Recorded by another app and brought in from Apple Health.
    public var fromHealth: Bool { stats.source == "health" }
}
