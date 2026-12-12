// The post-run summary's numbers: this run against the average of the runs before it (up to five),
// with which direction counts as better. Distances and times first, then the heart: average and
// peak, time at Zone 2 or easier, beats per mile, one-minute recovery, drift, load, efficiency.

import Foundation

public struct SummaryMetric: Equatable, Sendable, Identifiable {
    public var id: String { key }
    public let key: String
    public let title: String
    public let value: Double
    /// The average of the runs before this one, when there are any with this number.
    public let average: Double?
    /// true: lower is better; false: higher is better; nil: neither (just information).
    public let lowerIsBetter: Bool?
    public let format: Format

    public enum Format: String, Sendable { case miles, clock, pace, bpm, percent, number, decimal }

    /// Change against the average, as a fraction.
    public var change: Double? { average.flatMap { $0 != 0 ? (value - $0) / abs($0) : nil } }

    /// Better (true), worse (false), or no meaningful change / no direction (nil).
    public var better: Bool? {
        guard let c = change, let lower = lowerIsBetter, abs(c) >= 0.02 else { return nil }
        return lower ? c < 0 : c > 0
    }

    public func text(_ v: Double, miles: Bool = true) -> String {
        switch format {
        case .miles: return miles ? String(format: "%.2f", v / 1609.344) : String(format: "%.2f", v / 1000)
        case .clock: return TrainingPaces.clock(v)
        case .pace: return TrainingPaces.text(v / (miles ? 1.609344 : 1), miles: miles).components(separatedBy: "/")[0]
        case .bpm: return "\(Int(v.rounded()))"
        case .percent: return "\(Int(v.rounded()))%"
        case .number: return "\(Int(v.rounded()))"
        case .decimal: return String(format: "%.2f", v)
        }
    }
}

public struct RunSummary: Sendable {
    public let run: RunMetrics
    public let headline: [SummaryMetric]
    public let heart: [SummaryMetric]
    public let comparedWith: Int
    /// A sentence or two: what stood out.
    public let story: [String]

    public static func make(_ s: CompactSession, history: [CompactSession], restingHr: Double, hrMax: Double) -> RunSummary? {
        guard let m = RunMetrics.of(s, restingHr: restingHr, hrMax: hrMax) else { return nil }
        let earlier = history.filter { $0.startedAt < s.startedAt && $0.startedAt != s.startedAt }.sorted { $0.startedAt > $1.startedAt }
        let pairs = earlier.compactMap { e in RunMetrics.of(e, restingHr: restingHr, hrMax: hrMax).map { (e, $0) } }.prefix(5)
        let before = pairs.map(\.1)
        func avg(_ k: (RunMetrics) -> Double?) -> Double? {
            let xs = before.compactMap(k)
            return xs.isEmpty ? nil : xs.reduce(0, +) / Double(xs.count)
        }
        func metric(_ key: String, _ title: String, _ k: @escaping (RunMetrics) -> Double?, lower: Bool?, _ f: SummaryMetric.Format) -> SummaryMetric? {
            guard let v = k(m) else { return nil }
            return SummaryMetric(key: key, title: title, value: v, average: avg(k), lowerIsBetter: lower, format: f)
        }
        let paceSecKm: (RunMetrics) -> Double? = { r in r.distanceM > 200 ? Double(r.durationS) / (Double(r.distanceM) / 1000) : nil }
        let easyShare: (RunMetrics) -> Double? = { r in
            let total = r.zoneS.reduce(0, +)
            return total > 0 ? Double(r.zoneS[0] + r.zoneS[1] + r.zoneS[2]) / Double(total) * 100 : nil
        }
        let headline = [
            metric("distance", "Distance", { Double($0.distanceM) }, lower: nil, .miles),
            metric("time", "Time", { Double($0.durationS) }, lower: nil, .clock),
            metric("pace", "Avg pace", paceSecKm, lower: true, .pace),
            metric("running", "Running", { $0.runningS > 0 ? Double($0.runningS) : nil }, lower: false, .clock),
        ].compactMap { $0 }
        func sessionAvg(_ k: (CompactSession) -> Int?) -> Double? {
            let xs = pairs.compactMap { k($0.0) }.map(Double.init)
            return xs.isEmpty ? nil : xs.reduce(0, +) / Double(xs.count)
        }
        var heart: [SummaryMetric] = []
        if let a = s.stats.avgHr {
            heart.append(SummaryMetric(key: "avgHr", title: "Avg heart rate", value: Double(a), average: sessionAvg { $0.stats.avgHr },
                                       lowerIsBetter: nil, format: .bpm))
        }
        if let x = s.stats.hrBlocks?.peakRunHr ?? s.stats.maxHr {
            heart.append(SummaryMetric(key: "maxHr", title: "Peak in the runs", value: Double(x),
                                       average: sessionAvg { $0.stats.hrBlocks?.peakRunHr ?? $0.stats.maxHr }, lowerIsBetter: nil, format: .bpm))
        }
        heart += [
            metric("easy", "Zone 2 or easier", easyShare, lower: false, .percent),
            metric("bpm", "Beats per mile", \.beatsPerMile, lower: true, .number),
            metric("hrr", "1-min recovery", \.hrr60, lower: false, .bpm),
            metric("drift", "Cardiac drift", \.driftPct, lower: true, .percent),
            metric("full", "Blocks run in full", \.fullBlocksPct, lower: false, .percent),
            metric("wpb", "Watts per beat", \.wattsPerBeat, lower: false, .decimal),
            metric("cadence", "Cadence", \.cadence, lower: nil, .number),
            metric("load", "Training load", { $0.trimp }, lower: nil, .number),
        ].compactMap { $0 }

        var story: [String] = []
        if let b = heart.first(where: { $0.key == "bpm" }), let c = b.change, b.better == true {
            story.append("Each mile cost \(Int(abs(c) * 100))% fewer heartbeats than your recent average: the engine is growing.")
        }
        if let r = heart.first(where: { $0.key == "hrr" }), r.better == true {
            story.append("Your heart rate came down faster in the walks than usual.")
        }
        if let f = heart.first(where: { $0.key == "full" }), f.value >= 99 {
            story.append("Every block ran its full time under the ceiling.")
        }
        if let e = heart.first(where: { $0.key == "easy" }), e.value >= 80 {
            story.append("\(Int(e.value.rounded()))% of the run at Zone 2 or easier: exactly where base fitness is built.")
        }
        if story.isEmpty, let d = heart.first(where: { $0.key == "drift" }), d.value > 10 {
            story.append("Heart rate drifted \(Int(d.value))% over the run blocks: heat, hills or a hard start. Start the next one easier.")
        }
        return RunSummary(run: m, headline: headline, heart: heart, comparedWith: before.count, story: story)
    }
}
