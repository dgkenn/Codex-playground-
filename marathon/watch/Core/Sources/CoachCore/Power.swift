// Power-led pacing. Heart rate answers effort 10–20 s late; running power (Apple Watch) answers at
// once. From past runs, learn the athlete's own line between power and the heart rate it settles to,
// then the watts that end at the ceiling. In the first minutes of a block, running above those watts
// gets "ease off" before heart rate has caught up, so the block is not cut short.
//
// The fit: heart rate at t against the mean power over [t−60, t−15] s, run-block samples at least
// 90 s into the block (where heart rate has had time to settle), the most recent runs with power.

import Foundation

public struct PowerModel: Codable, Equatable, Sendable {
    /// Steady heart rate ≈ intercept + slope × watts.
    public let intercept: Double
    public let slope: Double
    public let samples: Int
    /// How well the line fits (r²).
    public let r2: Double

    /// The power heart rate settles at `bpm` from.
    public func watts(atHr bpm: Double) -> Double { (bpm - intercept) / slope }
}

public enum PowerGuide {
    public static let minSamples = 30
    public static let recentRuns = 8

    public static func fit(_ sessions: [CompactSession]) -> PowerModel? {
        var xs: [Double] = [], ys: [Double] = []
        let withPower = sessions.filter { $0.pwr?.contains { ($0 ?? 0) > 0 } == true }
            .sorted { $0.startedAt > $1.startedAt }.prefix(recentRuns)
        for raw in withPower {
            let s = raw.cleaned()
            guard let pwr = s.pwr else { continue }
            let labels = RunMetrics.labelSeries(s)
            var blockStart = 0
            for i in 0..<s.t.count {
                if labels[i] == "run" && (i == 0 || labels[i - 1] != "run") { blockStart = s.t[i] }
                guard labels[i] == "run", s.t[i] - blockStart >= 90, let h = s.hr[i], h > 60 else { continue }
                var sum = 0.0, n = 0
                for j in stride(from: i, through: 0, by: -1) {
                    let dt = s.t[i] - s.t[j]
                    if dt > 60 { break }
                    if dt >= 15, let w = pwr[j], w > 50 { sum += Double(w); n += 1 }
                }
                guard n >= 4 else { continue }
                xs.append(sum / Double(n)); ys.append(Double(h))
            }
        }
        guard xs.count >= minSamples else { return nil }
        let mx = xs.reduce(0, +) / Double(xs.count), my = ys.reduce(0, +) / Double(ys.count)
        var sxy = 0.0, sxx = 0.0, syy = 0.0
        for (x, y) in zip(xs, ys) { sxy += (x - mx) * (y - my); sxx += (x - mx) * (x - mx); syy += (y - my) * (y - my) }
        guard sxx > 0, syy > 0 else { return nil }
        let b = sxy / sxx
        // A plausible line only: heart rate rises with power, a few bpm per 10 W, and the fit means something.
        let r2 = (sxy * sxy) / (sxx * syy)
        guard b > 0.05, b < 2, r2 >= 0.2 else { return nil }
        return PowerModel(intercept: my - b * mx, slope: b, samples: xs.count, r2: r2)
    }

    /// The watts to stay under in a run block for a ceiling: a little below where heart rate would
    /// settle at the ceiling, so the block runs its full time.
    public static func ceilingWatts(_ model: PowerModel?, ceilingBpm: Double, marginBpm: Double = 3) -> Double? {
        guard let m = model else { return nil }
        let w = m.watts(atHr: ceilingBpm - marginBpm)
        return w > 80 && w < 600 ? w.rounded() : nil
    }
}

/// Inside a run: watch 10 s of power against the learned watts, early in each block.
public struct PowerWatch: Sendable {
    public let ceilingWatts: Double
    /// Power cues only in this part of a block; later, heart rate has caught up and leads.
    public var fromS: Double = 20
    public var untilS: Double = 150
    private var recent: [(t: Double, w: Double)] = []

    public init(ceilingWatts: Double) { self.ceilingWatts = ceilingWatts }

    public mutating func add(_ w: Double?, at t: Double) {
        if let w, w > 0 { recent.append((t, w)) }
        recent.removeAll { t - $0.t > 10 }
    }

    public var mean: Double? {
        recent.count >= 5 ? recent.reduce(0) { $0 + $1.w } / Double(recent.count) : nil
    }

    /// True when the athlete is running hotter than the ceiling allows, early in the block.
    public func tooHard(blockElapsedS e: Double) -> Bool {
        guard e >= fromS, e <= untilS, let m = mean else { return false }
        return m > ceilingWatts * 1.04
    }
}
