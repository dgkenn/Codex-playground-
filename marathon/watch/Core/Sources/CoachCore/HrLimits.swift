// The heart-rate ceiling and floor, estimated for one person instead of read off a formula.
//
// Ceiling: the top of truly easy running, the first ventilatory threshold (VT1, the aerobic threshold).
//   1. A prior from the profile: maximum heart rate (Tanaka; Gulati for women; raised by any higher
//      maximum actually seen), resting heart rate, and where VT1 usually sits in the heart-rate reserve
//      for this running ability (lower for new runners, higher for trained ones). Wide: ±9 bpm, ±18 on
//      heart-rate-muting medication.
//   2. Evidence, each with its own noise: talk tests (the last comfortable-speech point ≈ VT1), drift
//      on steady runs (under ~3.5% pace-per-beat fade ⇒ at or below VT1, over 5% ⇒ above), and DFA-α1
//      from beat-to-beat intervals (α1 = 0.75 ≈ VT1) when a chest strap sends them. Older evidence
//      counts less (its variance grows with age).
//   3. Precision-weighted together (a one-dimensional Kalman update), giving VT1 ± uncertainty.
//   4. Ceiling = VT1 − ½ × uncertainty: cautious while little is known, rising toward the real
//      threshold as evidence comes in. Never above 87% of maximum, never below 45% of reserve.
// Floor: tuned, not estimated. It starts one block's typical heart-rate rise below the ceiling, then
//   moves ±2 bpm at most once a week from how walks and blocks behave (walks that stall ⇒ higher;
//   short walks followed by blocks cut at the ceiling ⇒ lower), always ≥ 15 bpm under the ceiling.
// Daily: readiness suppressed ⇒ ceiling −4 that day; luteal phase (opt-in cycle tracking) ⇒ +2, because
//   the same effort runs a few beats higher then.

import Foundation

public enum Sex: String, Codable, CaseIterable, Sendable {
    case female, male, unspecified
    public var label: String { self == .unspecified ? "Prefer not to say" : rawValue.capitalized }
}

public struct LimitObservation: Codable, Equatable, Sendable, Identifiable {
    public var id: String { "\(kind)|\(at.timeIntervalSince1970)" }
    /// "talk", "drift", "dfa"
    public let kind: String
    public let at: Date
    /// VT1 as this evidence puts it.
    public let bpm: Double
    public let sd: Double
    public let note: String
}

public struct HrLimitsEstimate: Codable, Equatable, Sendable {
    public let hrMax: Double
    public let hrMaxSource: String
    public let restingHr: Double
    public let priorVt1: Double
    public let vt1: Double
    public let vt1Sd: Double
    public let ceiling: Double
    public let observations: [LimitObservation]
    public let reasons: [String]
    public let computedAt: Date

    public enum Confidence: String, Codable, Sendable { case low, medium, high }
    public var confidence: Confidence { vt1Sd < 4 ? .high : vt1Sd < 7 ? .medium : .low }
}

public enum HrLimits {
    // MARK: maximum heart rate

    /// Age-predicted maximum: Tanaka (208 − 0.7 × age); Gulati for women (206 − 0.88 × age); the mean
    /// of the two when unspecified. A higher maximum seen in a real effort wins.
    public static func hrMax(age: Double, sex: Sex, observed: Double?) -> (bpm: Double, source: String) {
        let tanaka = 208 - 0.7 * age, gulati = 206 - 0.88 * age
        let formula: Double, name: String
        switch sex {
        case .female: formula = gulati; name = "age (Gulati, for women)"
        case .male: formula = tanaka; name = "age (Tanaka)"
        case .unspecified: formula = (tanaka + gulati) / 2; name = "age"
        }
        if let o = observed, o > formula + 1 { return (o.rounded(), "the highest you've reached in a hard effort") }
        return (formula.rounded(), name)
    }

    /// Highest heart rate held for 15 s in any run (a single spike from a strap glitch does not count).
    public static func observedMax(_ sessions: [CompactSession]) -> Double? {
        var best: Double?
        for s in sessions where s.stats.hrCoveragePct >= 80 {
            let hr = s.cleanHr
            guard hr.count >= 3 else { continue }
            for i in 2..<hr.count {
                guard let a = hr[i - 2], let b = hr[i - 1], let c = hr[i], max(a, b, c) - min(a, b, c) <= 6 else { continue }
                let m = Double(a + b + c) / 3
                if m < 220 { best = max(best ?? 0, m) }
            }
        }
        return best
    }

    // MARK: the prior

    /// Where VT1 usually sits in the heart-rate reserve, by running ability. Starting values to be
    /// checked against lab tests in the beta, not settled science.
    public static func priorReserveFraction(vdot: Double?, continuousMinutes: Double) -> Double {
        if let v = vdot {
            switch v {
            case ..<30: return 0.62
            case ..<38: return 0.66
            case ..<46: return 0.70
            case ..<55: return 0.75
            default: return 0.80
            }
        }
        switch continuousMinutes {
        case ..<10: return 0.58
        case ..<30: return 0.62
        default: return 0.66
        }
    }

    // MARK: evidence

    /// Talk tests: "just" ≈ VT1 at the heart rate the run reached; "easily" ⇒ VT1 a little above it;
    /// "no" ⇒ below it. Anchored to the peak run heart rate of the run the answer followed.
    public static func talkObservations(_ talk: [TalkEntry], sessions: [CompactSession], fallbackAnchor: Double) -> [LimitObservation] {
        talk.map { t in
            let s = sessions.min { a, b in
                abs((DateParse.iso(a.startedAt) ?? .distantPast).timeIntervalSince(t.at)) < abs((DateParse.iso(b.startedAt) ?? .distantPast).timeIntervalSince(t.at))
            }
            let near = s.flatMap { DateParse.iso($0.startedAt) }.map { abs($0.timeIntervalSince(t.at)) < 12 * 3600 } ?? false
            let anchor = near ? Double(s?.stats.hrBlocks?.peakRunHr ?? Int(s?.plan.ceilingBpm ?? fallbackAnchor)) : fallbackAnchor
            switch t.answer {
            case .easy: return LimitObservation(kind: "talk", at: t.at, bpm: anchor + 4, sd: 5, note: "talked easily at \(Int(anchor))")
            case .just: return LimitObservation(kind: "talk", at: t.at, bpm: anchor, sd: 4, note: "could just talk at \(Int(anchor))")
            case .hard: return LimitObservation(kind: "talk", at: t.at, bpm: anchor - 6, sd: 5, note: "couldn't talk at \(Int(anchor))")
            }
        }
    }

    /// Drift on a steady run segment of 20 minutes or more: little fade ⇒ that heart rate is at or under VT1.
    public static func driftObservations(_ sessions: [CompactSession]) -> [LimitObservation] {
        var out: [LimitObservation] = []
        for s in sessions {
            guard let at = DateParse.iso(s.startedAt) else { continue }
            let labels = RunMetrics.labelSeries(s)
            let cleanHr = s.cleanHr
            // Heart rate that was often held or guessed says less about drift.
            let quality = Double(s.hrGoodPct) / 100
            guard quality >= 0.6 else { continue }
            var seg: [(hr: Double, v: Double)] = [], segStart: Int?
            func flush(_ endT: Int) {
                defer { seg = []; segStart = nil }
                guard let st = segStart, endT - st >= 1200, seg.count >= 120 else { return }
                let speeds = seg.map(\.v), mean = speeds.reduce(0, +) / Double(speeds.count)
                let cv = (speeds.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(speeds.count)).squareRoot() / mean
                guard cv < 0.15 else { return }
                let half = seg.count / 2
                func ef(_ xs: ArraySlice<(hr: Double, v: Double)>) -> Double { xs.reduce(0) { $0 + $1.v } / xs.reduce(0) { $0 + $1.hr } }
                let a = ef(seg[..<half]), b = ef(seg[half...])
                let drift = (a - b) / a * 100
                let hr = seg.reduce(0) { $0 + $1.hr } / Double(seg.count)
                let (bpm, sd0, word): (Double, Double, String) = drift < 3.5 ? (hr + 3, 6, "held steady") : drift > 5 ? (hr - 4, 6, "drifted") : (hr, 5, "drifted a little")
                let sd = sd0 / max(0.6, quality)
                out.append(LimitObservation(kind: "drift", at: at, bpm: bpm, sd: sd,
                                            note: String(format: "%@ at %d bpm for %d min (%.1f%%)", word, Int(hr), (endT - st) / 60, drift)))
            }
            for i in 0..<s.t.count {
                let running = labels[i] == "run" || (s.fromHealth && labels[i] == "run")
                if running, let h = cleanHr[i], h > 60, let v = s.spd[i], v >= 15 {
                    if segStart == nil { segStart = s.t[i] }
                    seg.append((Double(h), Double(v) / 10))
                } else if segStart != nil, !running {
                    flush(s.t[i])
                }
            }
            if let last = s.t.last { flush(last) }
        }
        return out
    }

    /// DFA-α1 windows ([t, hr, α1]) from runs with beat-to-beat data: the heart rate where α1 crosses 0.75.
    public static func dfaObservation(_ sessions: [CompactSession]) -> LimitObservation? {
        let recent = sessions.filter { ($0.dfa?.count ?? 0) > 0 }.sorted { $0.startedAt > $1.startedAt }.prefix(6)
        let all: [[Double]] = recent.flatMap { $0.dfa ?? [] }
        // [t, hr, α1] or, from 0.15, [t, hr, α1, artefact %, optical 0/1]: windows with more than 5%
        // corrected beats are left out; an optical armband's pulse intervals (Verity Sense, OH1) are not
        // validated for DFA-α1 the way a chest strap's ECG beats are, so they count for less.
        let pts: [[Double]] = all.filter { $0.count >= 3 && $0[2] > 0.3 && $0[2] < 1.5 && $0[1] > 80 && ($0.count < 4 || $0[3] <= 5) }
        let optical = pts.filter { $0.count >= 5 && $0[4] > 0 }.count * 2 > pts.count
        guard pts.count >= 10, let newest = recent.first.flatMap({ DateParse.iso($0.startedAt) }) else { return nil }
        let xs: [Double] = pts.map { $0[1] }, ys: [Double] = pts.map { $0[2] }
        let mx: Double = xs.reduce(0, +) / Double(xs.count), my: Double = ys.reduce(0, +) / Double(ys.count)
        var sxy = 0.0, sxx = 0.0, syy = 0.0
        for (x, y) in zip(xs, ys) {
            let dx: Double = x - mx, dy: Double = y - my
            sxy += dx * dy; sxx += dx * dx; syy += dy * dy
        }
        guard sxx > 0, syy > 0 else { return nil }
        let b = sxy / sxx, a = my - b * mx
        guard b < -0.004 else { return nil }                          // α1 must fall as heart rate rises
        let hr = (0.75 - a) / b
        let r2 = sxy * sxy / (sxx * syy)
        let spans = ys.min()! < 0.85 && ys.max()! > 0.65
        guard hr > xs.min()! - 10, hr < xs.max()! + 10 else { return nil }
        let sd: Double = (spans && r2 >= 0.5 ? 3 : 6) * (optical ? 1.7 : 1)
        return LimitObservation(kind: "dfa", at: newest, bpm: hr, sd: sd,
                                note: String(format: "heart-rate variability (DFA-α1) crossed 0.75 at %d bpm%@", Int(hr.rounded()),
                                             optical ? " (optical armband: weighed lightly)" : ""))
    }

    // MARK: the estimate

    public static func estimate(age: Double, sex: Sex, restingHr: Double, heartMeds: Bool, vdot: Double?, continuousMinutes: Double,
                                observedMax: Double?, observations: [LimitObservation], now: Date = Date()) -> HrLimitsEstimate {
        let (mx, mxSource) = hrMax(age: age, sex: sex, observed: observedMax)
        let reserve = max(20, mx - restingHr)
        let f = priorReserveFraction(vdot: vdot, continuousMinutes: continuousMinutes)
        let prior = restingHr + f * reserve
        let priorSd: Double = heartMeds ? 18 : 9
        var mean = prior, variance = priorSd * priorSd
        var reasons = ["Starting estimate \(Int(prior.rounded())): maximum \(Int(mx)) from \(mxSource), resting \(Int(restingHr)), and \(Int(f * 100))% of the reserve for your running so far."]
        if heartMeds { reasons.append("Heart-rate-muting medication: the number is uncertain, so talk tests lead.") }
        let used = observations.filter { now.timeIntervalSince($0.at) < 150 * 86_400 }.sorted { $0.at < $1.at }
        for o in used {
            let ageDays = max(0, now.timeIntervalSince(o.at) / 86_400)
            let v = o.sd * o.sd * (1 + ageDays / 45)                     // older evidence counts less
            let k = variance / (variance + v)
            mean += k * (o.bpm - mean)
            variance *= (1 - k)
        }
        let kinds = Dictionary(grouping: used, by: \.kind)
        for (k, list) in kinds.sorted(by: { $0.key < $1.key }) {
            let name = ["talk": "talk test", "drift": "steady-run drift check", "dfa": "beat-to-beat (DFA-α1) estimate"][k] ?? k
            reasons.append("\(list.count) \(name)\(list.count == 1 ? "" : "s"): latest \(list.last!.note).")
        }
        let sd = variance.squareRoot()
        var ceiling = (mean - 0.5 * sd).rounded()
        let top = (0.87 * mx).rounded(), bottom = (restingHr + 0.45 * reserve).rounded()
        if ceiling > top { ceiling = top; reasons.append("Held at 87% of your maximum (\(Int(top))): easy running stays easy.") }
        ceiling = max(bottom, min(195, ceiling))
        reasons.append("Ceiling \(Int(ceiling)) = estimate \(Int(mean.rounded())) less half its ±\(Int(sd.rounded())) uncertainty; it rises as the evidence firms up.")
        return HrLimitsEstimate(hrMax: mx, hrMaxSource: mxSource, restingHr: restingHr, priorVt1: prior.rounded(), vt1: mean, vt1Sd: sd,
                                ceiling: ceiling, observations: used, reasons: reasons, computedAt: now)
    }

    // MARK: the floor

    /// One block's typical heart-rate rise (bpm): longer blocks climb further.
    public static func blockRise(runMin: Double) -> Double { min(32, max(18, 16 + 2.5 * runMin)) }

    public static func floor(ceiling: Double, runMin: Double, tune: Double, restingHr: Double, hrMax: Double) -> Double {
        let f = ceiling - blockRise(runMin: runMin) + tune
        let lowest = restingHr + 0.4 * (hrMax - restingHr)
        return min(ceiling - 15, max(lowest, f)).rounded()
    }

    /// From the last runs' walks and blocks: +2 (walks stall), −2 (short walks then cut blocks), or nil.
    public static func floorTune(_ sessions: [CompactSession]) -> (delta: Double, why: String)? {
        let recent = sessions.filter { $0.stats.hrBlocks?.governedBy == "hr" && !$0.log.isEmpty }
            .sorted { $0.startedAt > $1.startedAt }.prefix(4)
        guard recent.count >= 2 else { return nil }
        var recovered = 0, stalled = 0, full = 0, cut = 0
        var walkS: [Double] = []
        for s in recent {
            for l in s.log where l.msg.hasPrefix("Run — ") {
                if l.msg.hasSuffix("(recovered)") { recovered += 1 }
                if l.msg.hasSuffix("(going again)") || l.msg.contains("not recovering") { stalled += 1 }
            }
            full += s.stats.hrBlocks?.blocksFull ?? 0
            cut += s.stats.hrBlocks?.blocksCut ?? 0
            for (k, lab) in s.labels.enumerated() where lab.label == "walk" && k + 1 < s.labels.count && s.labels[k + 1].label == "run" {
                walkS.append(Double(s.labels[k + 1].t - lab.t))
            }
        }
        let walks = recovered + stalled
        guard walks >= 4 else { return nil }
        let medWalk = median(walkS) ?? 90
        let cutShare = full + cut > 0 ? Double(cut) / Double(full + cut) : 0
        if Double(stalled) / Double(walks) >= 0.3 {
            return (2, "\(stalled) of \(walks) walks never got down to the floor: raised 2 bpm so walks end on time.")
        }
        if medWalk > 150 {
            return (2, "walks have been taking \(Int(medWalk)) s: raised 2 bpm so you don't cool down between blocks.")
        }
        if medWalk < 50, cutShare >= 0.5 {
            return (-2, "walks are short (\(Int(medWalk)) s) and blocks keep hitting the ceiling: lowered 2 bpm so each block starts with room.")
        }
        return nil
    }

    // MARK: daily

    /// Today's change to the ceiling, with why.
    public static func daily(readiness: ReadinessBand, luteal: Bool) -> (delta: Double, why: String?) {
        var d = 0.0, why: [String] = []
        if readiness == .suppressed { d -= 4; why.append("readiness is low (−4)") }
        if luteal { d += 2; why.append("luteal phase: the same effort runs a little higher (+2)") }
        return (d, why.isEmpty ? nil : why.joined(separator: "; "))
    }

    /// Days 15–28 after a period starts (a typical cycle's luteal phase).
    public static func isLuteal(lastPeriodStart: Date?, now: Date = Date()) -> Bool {
        guard let s = lastPeriodStart else { return false }
        let day = Int(now.timeIntervalSince(s) / 86_400) + 1
        return day >= 15 && day <= 28
    }
}

// MARK: - DFA-α1

/// Detrended fluctuation analysis, short-term exponent (box sizes 4–16 beats) of RR intervals.
/// α1 near 1 at rest and easy effort, falling through 0.75 at the aerobic threshold and toward 0.5 at
/// the second threshold (Rogers et al. 2021). Artifacts above 5% make the window unusable.
public enum Dfa {
    /// RR intervals (ms) corrected with `RRClean` (Lipponen & Tarvainen); nil when more than 5% needed
    /// correcting (α1 shifts with artefacts above that: Rogers et al. 2021).
    public static func clean(_ rr: [Double]) -> [Double]? {
        guard rr.count >= 30 else { return nil }
        let r = RRClean.correct(rr)
        return r.artifactPct <= 5 ? r.rr : nil
    }

    /// Share of beats that needed correcting, percent.
    public static func artifactPct(_ rr: [Double]) -> Double { RRClean.correct(rr).artifactPct }

    public static func alpha1(_ rrRaw: [Double]) -> Double? {
        guard let rr = clean(rrRaw), rr.count >= 64 else { return nil }
        let mean = rr.reduce(0, +) / Double(rr.count)
        var y = [Double](repeating: 0, count: rr.count), acc = 0.0
        for i in rr.indices { acc += rr[i] - mean; y[i] = acc }
        var logs: [(Double, Double)] = []
        for n in 4...16 {
            let boxes = y.count / n
            guard boxes >= 2 else { continue }
            var sum = 0.0
            for b in 0..<boxes {
                let seg = Array(y[(b * n)..<(b * n + n)])
                // Least-squares line through the box.
                let xm = Double(n - 1) / 2, ym = seg.reduce(0, +) / Double(n)
                var sxy = 0.0, sxx = 0.0
                for (k, v) in seg.enumerated() { sxy += (Double(k) - xm) * (v - ym); sxx += (Double(k) - xm) * (Double(k) - xm) }
                let slope = sxy / sxx
                for (k, v) in seg.enumerated() { let r = v - (ym + slope * (Double(k) - xm)); sum += r * r }
            }
            let f = (sum / Double(boxes * n)).squareRoot()
            if f > 0 { logs.append((log(Double(n)), log(f))) }
        }
        guard logs.count >= 5 else { return nil }
        let mx = logs.reduce(0) { $0 + $1.0 } / Double(logs.count), my = logs.reduce(0) { $0 + $1.1 } / Double(logs.count)
        var sxy = 0.0, sxx = 0.0
        for (x, v) in logs { sxy += (x - mx) * (v - my); sxx += (x - mx) * (x - mx) }
        return sxx > 0 ? sxy / sxx : nil
    }
}
