// Heart rate you can coach from. What a Garmin does quietly, done in the open:
//
//   HrCleaner   second by second, after HrFusion has picked the armband or the wrist:
//               - spikes (a strap glitch, a loose optical sensor) are held, not followed: a jump faster
//                 than the heart can move (10 bpm + 3 bpm/s) waits until the new level holds for 5 s;
//               - cadence lock (a wrist sensor counting footfalls: it jumps up onto the step rate) is
//                 held at the last good value for up to a minute;
//               - a one-dimensional Kalman filter blends what is left, trusting the armband (±2 bpm)
//                 more than the wrist (±4), and the wrist less in its first minute;
//               - every second gets a quality (1 armband, 0.8 wrist, 0.6 settling, 0.4 spike held,
//                 0.3 lock held), recorded with the run so later analysis can weigh it.
//   HrClean     the same ideas for a stored run (five-second grid): isolated spikes replaced by the
//               local median (a Hampel filter), cadence-locked stretches dropped. Every analysis reads
//               `CompactSession.cleanHr`, so older runs and runs from other apps improve too.
//   RRClean     beat-to-beat intervals corrected with Lipponen & Tarvainen (2019), "A robust algorithm
//               for heart rate variability time series artefact correction using novel beat
//               classification" (the method Kubios and NeuroKit2 use): ectopic, missed, extra and
//               long/short beats classified from the successive differences and the deviation from
//               the local median, with thresholds scaled to the local spread, then fixed (missed split,
//               extra merged, the rest replaced by the local median). DFA-α1 uses the corrected beats.

import Foundation

public final class HrCleaner {
    /// Process noise, bpm² per second: how fast the true heart rate is allowed to wander.
    public static let q = 4.0
    /// Measurement noise, bpm²: the armband (chest-strap grade), the wrist.
    public static let bandR = 4.0
    public static let wristR = 16.0
    /// The wrist's first minute after it starts being used is "settling".
    public static let wristSettleS = 60.0
    /// A jump bigger than this (bpm), plus `riseBpmPerS` per second since the last accepted reading, is a spike.
    public static let jumpBpm = 10.0
    public static let riseBpmPerS = 3.0
    /// A new level is real once it has held (within `holdSpreadBpm`) for this long.
    public static let holdS = 5.0
    public static let holdSpreadBpm = 8.0
    /// Cadence lock: within this of the step rate, after a jump of `lockJumpBpm` in 10 s; held at most `lockHoldS`.
    public static let lockWithinBpm = 5.0
    public static let lockJumpBpm = 15.0
    public static let lockHoldS = 60.0

    public struct Out: Equatable, Sendable {
        public let bpm: Double
        public let quality: Double
        public let source: HrSource
    }

    private var h: Double?
    private var p = 25.0
    private var lastT: Double?
    private var accepted: (x: Double, t: Double)?
    private var pending: [(t: Double, x: Double)] = []
    private var recent: [(t: Double, x: Double)] = []
    private var lastGood: (bpm: Double, t: Double)?
    private var lockSince: Double?
    private var wristSince: Double?
    private var inSpike = false
    public private(set) var spikes = 0
    public private(set) var lockS = 0.0
    public private(set) var locks = 0
    public private(set) var totalS = 0.0
    public private(set) var goodS = 0.0

    public init() {}

    /// Share of the time with heart rate that was good (quality ≥ 0.7), percent.
    public var goodPct: Int? { totalS > 0 ? Int((goodS / totalS * 100).rounded()) : nil }

    /// One second. `cadence` in steps per minute when the pedometer has it.
    public func step(t: Double, reading: HrFusion.Reading?, cadence: Double?) -> (out: Out?, note: String?) {
        guard let r = reading else {
            if let lt = lastT, t - lt > 15 { h = nil; accepted = nil; pending = []; lockSince = nil }
            return (nil, nil)
        }
        let dt = lastT.map { min(max(t - $0, 0), 5) } ?? 1
        lastT = t
        let x = r.bpm
        var quality = r.source == .band ? 1.0 : 0.8
        if r.source == .wrist {
            if wristSince == nil { wristSince = t }
            if t - wristSince! < Self.wristSettleS { quality = 0.6 }
        } else {
            wristSince = nil
        }
        totalS += dt
        var note: String?

        // Cadence lock: the wrist jumps up onto the step rate.
        recent.append((t, x))
        recent.removeAll { t - $0.t > 10 }
        if lockSince == nil, r.source == .wrist, let c = cadence, c >= 130, abs(x - c) <= Self.lockWithinBpm,
           let low = recent.map(\.x).min(), x - low >= Self.lockJumpBpm, let g = lastGood, t - g.t <= 15 {
            lockSince = t
            locks += 1
            note = "wrist jumped to \(Int(x)), your step rate (\(Int(c))/min): cadence lock, holding \(Int(g.bpm))"
        }
        if let ls = lockSince {
            let stillLocked = r.source == .wrist && cadence.map { abs(x - $0) <= Self.lockWithinBpm + 3 } == true
            if !stillLocked {
                lockSince = nil
            } else if t - ls < Self.lockHoldS, let hv = h {
                lockS += dt
                return (Out(bpm: hv, quality: 0.3, source: r.source), note)
            } else {
                quality = 0.5
            }
        }

        // Spikes: faster than a heart moves, and not (yet) a new level.
        if let a = accepted, abs(x - a.x) > Self.jumpBpm + Self.riseBpmPerS * (t - a.t) {
            pending.append((t, x))
            pending.removeAll { t - $0.t > Self.holdS + 2 }
            let xs = pending.map(\.x)
            let held = pending.count >= 2 && t - pending[0].t >= Self.holdS && (xs.max()! - xs.min()!) <= Self.holdSpreadBpm
            if !held, let hv = h {
                if !inSpike { spikes += 1; inSpike = true }
                return (Out(bpm: hv, quality: 0.4, source: r.source), note)
            }
            pending = []
        } else {
            pending = []
        }
        inSpike = false
        accepted = (x, t)

        if let hv = h {
            p += Self.q * dt
            let rNoise = (r.source == .band ? Self.bandR : Self.wristR) / (quality * quality)
            let k = p / (p + rNoise)
            h = hv + k * (x - hv)
            p *= 1 - k
        } else {
            h = x
            p = r.source == .band ? Self.bandR : Self.wristR
        }
        if quality >= 0.6 { lastGood = (h!, t) }
        if quality >= 0.7 { goodS += dt }
        return (Out(bpm: h!, quality: quality, source: r.source), note)
    }
}

public enum HrClean {
    /// A stored heart-rate trace (any grid), cleaned: spikes replaced by the local median, cadence-locked
    /// stretches dropped (wrist only).
    public static func series(_ hr: [Int?], cadence: [Int?]? = nil, wrist: Bool = true, quality: [Int?]? = nil) -> [Int?] {
        guard hr.count >= 3 else { return hr }
        var out = hr
        // Hampel: ±3 samples, 3 scaled MADs, never tighter than 15 bpm; a sample whose neighbours agree
        // with the median and it does not is a spike.
        for i in hr.indices {
            guard let x = hr[i] else { continue }
            let lo = max(0, i - 3), hi = min(hr.count - 1, i + 3)
            let w = (lo...hi).filter { $0 != i }.compactMap { hr[$0] }.map(Double.init)
            guard w.count >= 3, let m = median(w) else { continue }
            let mad = (median(w.map { abs($0 - m) }) ?? 0) * 1.4826
            let thr = max(15, 3 * mad)
            if abs(Double(x) - m) > thr {
                let nb = [i - 1, i + 1].filter { hr.indices.contains($0) }.compactMap { hr[$0] }
                if nb.allSatisfy({ abs(Double($0) - m) <= thr }) { out[i] = Int(m.rounded()) }
            }
        }
        // Cadence lock (wrist): sitting on the step rate after a jump.
        if wrist, let cad = cadence, cad.count == hr.count {
            var i = 2
            while i < out.count {
                if let x = out[i], let c = cad[i], c >= 130, abs(x - c) <= 4,
                   let before = [out[i - 1], out[i - 2]].compactMap({ $0 }).min(), x - before >= 15 {
                    var j = i
                    while j < out.count, j - i < 12, let y = out[j], let cj = cad[j], abs(y - cj) <= 7 { out[j] = nil; j += 1 }
                    i = j
                } else {
                    i += 1
                }
            }
        }
        // Seconds the watch itself flagged as held (quality ≤ 40) stay as recorded: they already are the held value.
        _ = quality
        return out
    }
}

extension CompactSession {
    /// Heart rate for analysis: `HrClean.series` over the stored trace (wrist unless the armband led).
    public var cleanHr: [Int?] {
        HrClean.series(hr, cadence: cad, wrist: (stats.hrBandPct ?? 0) < 50, quality: hrq)
    }

    /// The same session with `hr` cleaned, for analysis.
    public func cleaned() -> CompactSession { var c = self; c.hr = cleanHr; return c }

    /// Share of heart-rate samples that were good (the watch's own quality from 0.15 on; coverage before that).
    public var hrGoodPct: Int {
        if let g = stats.hrGoodPct { return g }
        if stats.hrCoveragePct > 0 { return stats.hrCoveragePct }
        return hr.isEmpty ? 0 : Int((100 * Double(hr.compactMap { $0 }.count) / Double(hr.count)).rounded())
    }
}

public enum RRClean {
    public struct Result: Equatable, Sendable {
        public let rr: [Double]
        public let ectopic: Int
        public let missed: Int
        public let extra: Int
        public let longShort: Int
        /// Beats corrected, percent of the input.
        public var artifactPct: Double { pct }
        let pct: Double
    }

    static let alpha = 5.2, c1 = 0.13, c2 = 0.17, width = 91, medOrder = 11

    /// Quartile deviation of |x| over a centred window, × alpha.
    static func threshold(_ x: [Double]) -> [Double] {
        let a = x.map(abs), half = width / 2
        return a.indices.map { i in
            let w = Array(a[max(0, i - half)...min(a.count - 1, i + half)]).sorted()
            let q1 = quantile(w, 0.25), q3 = quantile(w, 0.75)
            return max(alpha * (q3 - q1) / 2, 1e-6)
        }
    }

    static func quantile(_ s: [Double], _ q: Double) -> Double {
        guard !s.isEmpty else { return 0 }
        let pos = q * Double(s.count - 1), lo = Int(pos), hi = min(lo + 1, s.count - 1)
        return s[lo] + (s[hi] - s[lo]) * (pos - Double(lo))
    }

    static func medfilt(_ x: [Double]) -> [Double] {
        let half = medOrder / 2
        return x.indices.map { i in median(Array(x[max(0, i - half)...min(x.count - 1, i + half)])) ?? x[i] }
    }

    public static func correct(_ input: [Double]) -> Result {
        // Out-of-range values are replaced first (a dropped packet, a 0).
        let rr0 = input
        guard rr0.count >= 12 else { return Result(rr: rr0, ectopic: 0, missed: 0, extra: 0, longShort: 0, pct: 0) }
        let rr = rr0

        let n = rr.count
        var drr = [0.0] + (1..<n).map { rr[$0] - rr[$0 - 1] }
        drr[0] = drr.dropFirst().reduce(0, +) / Double(n - 1)
        let th1 = threshold(drr)
        let drrs = drr.indices.map { drr[$0] / th1[$0] }
        let medrr = medfilt(rr)
        var mrr = rr.indices.map { rr[$0] - medrr[$0] }
        for i in mrr.indices where mrr[i] < 0 { mrr[i] *= 2 }
        let th2 = threshold(mrr)
        let mrrs = mrr.indices.map { mrr[$0] / th2[$0] }

        // Reflect-padded neighbours.
        func d(_ k: Int) -> Double {
            if k < 0 { return drrs[-k] }
            if k >= n { return drrs[2 * (n - 1) - k] }
            return drrs[k]
        }
        func s12(_ i: Int) -> Double { drrs[i] > 0 ? max(d(i - 1), d(i + 1)) : drrs[i] < 0 ? min(d(i - 1), d(i + 1)) : 0 }
        func s22(_ i: Int) -> Double { drrs[i] >= 0 ? min(d(i + 1), d(i + 2)) : max(d(i + 1), d(i + 2)) }

        var ectopic = Set<Int>(), missed = Set<Int>(), extra = Set<Int>(), longShort = Set<Int>()
        var i = 0
        while i < n - 2 {
            defer { i += 1 }
            if abs(drrs[i]) <= 1 && abs(mrrs[i]) <= 3 { continue }
            let s = s12(i)
            if (drrs[i] > 1 && s < -c1 * drrs[i] - c2) || (drrs[i] < -1 && s > -c1 * drrs[i] + c2) {
                ectopic.insert(i); continue
            }
            var candidates = [i]
            if abs(drrs[i + 1]) < abs(drrs[i + 2]) { candidates.append(i + 1) }
            for j in candidates where j < n - 1 {
                let eq3 = drrs[j] > 1 && s22(j) < -1
                let eq4 = abs(mrrs[j]) > 3
                let eq5 = drrs[j] < -1 && s22(j) > 1
                guard eq3 || eq4 || eq5 else { continue }
                let eq6 = abs(rr[j] / 2 - medrr[j]) < th2[j]
                let eq7 = abs(rr[j] + rr[j + 1] - medrr[j]) < th2[j]
                if eq5 && eq7 { extra.insert(j) }
                else if eq3 && eq6 { missed.insert(j) }
                else { longShort.insert(j) }
            }
        }

        // The second half of an extra beat is merged into the first, not fixed on its own.
        for j in extra { ectopic.remove(j + 1); longShort.remove(j + 1); missed.remove(j + 1); extra.remove(j + 1) }
        // Fix from the end so indices hold.
        var out = rr
        for j in (0..<n).reversed() {
            if extra.contains(j), j + 1 < out.count { out[j] = out[j] + out[j + 1]; out.remove(at: j + 1) }
            else if missed.contains(j) { let half = out[j] / 2; out[j] = half; out.insert(half, at: j + 1) }
            else if ectopic.contains(j) || longShort.contains(j) { out[j] = medrr[j] }
        }
        // Anything still outside what a heart can do (a dropped packet, a 0) takes the local median.
        var bounds = 0
        let medOut = medfilt(out)
        for i in out.indices where out[i] < 250 || out[i] > 2000 { out[i] = medOut[i]; bounds += 1 }
        let fixed = ectopic.count + missed.count + extra.count + longShort.count + bounds
        return Result(rr: out, ectopic: ectopic.count, missed: missed.count, extra: extra.count,
                      longShort: longShort.count, pct: 100 * Double(fixed) / Double(n))
    }
}
