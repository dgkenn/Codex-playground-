// Progress: what each run says about fitness, and how the weeks add up. Everything is worked out from
// the session's own 5-second series (heart rate, speed, block labels), so watch runs and imported web
// runs are measured the same way.
//
// Per run (RunMetrics)
//   beatsPerMile   heartbeats spent per mile inside the run blocks. Falls as the heart gets stronger:
//                  the same running costs fewer beats. The headline fitness number.
//   runPaceSecMi   pace inside the run blocks.
//   hrr60          how far heart rate falls in the first minute of each walk (median). Rises with fitness.
//   toFloorS       seconds from the start of a walk until heart rate is back at the floor (median).
//   driftPct       cardiac drift: how much less running each beat buys in the second half of the run
//                  blocks than in the first. Under 5% is a well-paced aerobic session.
//   fullBlocksPct  share of blocks that ran their full time instead of being cut by the ceiling.
//   trimp          Banister training impulse (heart-rate-reserve weighted minutes): the run's load.
//   zoneS          seconds below Z1, then Z1–Z5 (heart-rate reserve 50/60/70/80/90%).
//   fastestMileS   the quickest mile split.
//
// Across runs (ProgressReport)
//   weeks          per Monday-week: runs, running minutes, time out, distance, load, zones.
//   load ratio     last 7 days' load against the 28-day weekly average (0.8–1.3 is steady building).
//   streak         weeks in a row with at least two runs.
//   records        longest block, most running, longest run, fastest mile, best beats per mile, best recovery.
//   trends         the last three runs against the ones before.

import Foundation

public struct RunMetrics: Equatable, Sendable, Identifiable {
    public var id: String { startedAt }
    public let startedAt: String
    public let date: Date
    public let fromWatch: Bool
    public let durationS: Int
    public let distanceM: Int
    public let runningS: Int
    public let longestBlockS: Int
    /// Ladder step (index) the run was planned at, if it matches one.
    public let rung: Int?
    public let hrCoveragePct: Int
    public let beatsPerMile: Double?
    public let runPaceSecMi: Double?
    public let hrr60: Double?
    public let toFloorS: Double?
    public let driftPct: Double?
    public let fullBlocksPct: Double?
    public let trimp: Double
    /// Below Z1, Z1, Z2, Z3, Z4, Z5.
    public let zoneS: [Int]
    public let fastestMileS: Int?
    public let peakRunHr: Int?
    public let ceilingBpm: Int?
    public let rpe: Int?
    /// Steps per minute in the run blocks (watch runs).
    public let cadence: Double?
    /// Watts of running power per heartbeat-per-minute in the run blocks: like beats per mile, but
    /// unaffected by hills, wind or GPS (watch runs with power).
    public let wattsPerBeat: Double?

    public static let zoneNames = ["Below Z1", "Z1", "Z2", "Z3", "Z4", "Z5"]
    /// Heart-rate-reserve fractions where Z1…Z5 start.
    public static let zoneEdges = [0.5, 0.6, 0.7, 0.8, 0.9]

    /// Too short to say anything (a false start, a 2-second save).
    public static let minimumS = 300

    public static func of(_ raw: CompactSession, restingHr: Double, hrMax: Double) -> RunMetrics? {
        let s = raw.cleaned()
        guard let date = DateParse.iso(s.startedAt), s.t.count >= 2 else { return nil }
        let lastT = s.t.last ?? 0
        let duration = s.stats.durationS > 0 ? s.stats.durationS : lastT
        guard duration >= minimumS else { return nil }

        // Seconds each sample stands for (gaps over 10 s are pauses, not running).
        let n = s.t.count
        var dt = [Double](repeating: 0, count: n)
        for i in 0..<n {
            let next = i + 1 < n ? s.t[i + 1] : s.t[i] + s.stepS
            dt[i] = Double(min(max(next - s.t[i], 0), 10))
        }
        let labels = labelSeries(s)

        // Load and zones over the whole session.
        let reserve = max(hrMax - restingHr, 1)
        var trimp = 0.0, zones = [Int](repeating: 0, count: 6), zoneAcc = [Double](repeating: 0, count: 6)
        for i in 0..<n {
            guard let h = s.hr[i], h > 30 else { continue }
            let r = min(max((Double(h) - restingHr) / reserve, 0), 1)
            trimp += dt[i] / 60 * r * 0.64 * exp(1.92 * r)
            let z = zoneEdges.lastIndex(where: { r >= $0 }).map { $0 + 1 } ?? 0
            zoneAcc[z] += dt[i]
        }
        for z in 0..<6 { zones[z] = Int(zoneAcc[z].rounded()) }

        // Run-block samples with both heart rate and speed.
        var pairs: [(t: Int, hr: Double, v: Double)] = []
        var runSecs = 0.0
        for i in 0..<n where labels[i] == "run" {
            runSecs += dt[i]
            guard let h = s.hr[i], h > 30, let v = s.spd[i], v >= 10 else { continue }
            pairs.append((s.t[i], Double(h), Double(v) / 10))
        }
        var cads: [Double] = [], wpb: [Double] = []
        for i in 0..<n where labels[i] == "run" {
            if let c = s.cad?[i], c > 100 { cads.append(Double(c)) }
            if let w = s.pwr?[i], w > 50, let h = s.hr[i], h > 60 { wpb.append(Double(w) / Double(h)) }
        }
        var bpm: Double?, pace: Double?, drift: Double?
        if pairs.count >= 12 {
            let beats = pairs.reduce(0) { $0 + $1.hr / 60 }, metres = pairs.reduce(0) { $0 + $1.v }
            bpm = beats / metres * 1609.344
            pace = 1609.344 / (metres / Double(pairs.count))
            let half = pairs.count / 2
            func ef(_ xs: ArraySlice<(t: Int, hr: Double, v: Double)>) -> Double {
                xs.reduce(0) { $0 + $1.v } / xs.reduce(0) { $0 + $1.hr }
            }
            let a = ef(pairs[..<half]), b = ef(pairs[half...])
            if a > 0 { drift = (a - b) / a * 100 }
        }

        // Recovery inside each walk that follows a run block.
        var drops: [Double] = [], floors: [Double] = []
        let floor = s.stats.hrBlocks.flatMap { $0.floorBpm > 0 ? Double($0.floorBpm) : nil } ?? s.plan.floorBpm
        for (k, l) in s.labels.enumerated() where l.label == "walk" && k > 0 && s.labels[k - 1].label == "run" {
            let start = l.t
            let end = k + 1 < s.labels.count ? s.labels[k + 1].t : lastT
            guard end - start >= 60 || k + 1 == s.labels.count else { continue }
            if let peak = maxHr(s, from: start - 5, to: start + 20), let later = hrNear(s, start + 60) {
                drops.append(peak - later)
            }
            if k + 1 < s.labels.count {
                for i in 0..<n where s.t[i] >= start && s.t[i] <= end {
                    if let h = s.hr[i], h > 30, Double(h) <= floor { floors.append(Double(s.t[i] - start)); break }
                }
            }
        }

        let hb = s.stats.hrBlocks
        let full = hb.map { $0.blocksFull + $0.blocksCut > 0 ? Double($0.blocksFull) / Double($0.blocksFull + $0.blocksCut) * 100 : nil } ?? nil
        let running = hb?.runningS ?? s.stats.runningS ?? Int(runSecs.rounded())
        let distance = s.stats.distanceM > 0 ? s.stats.distanceM : Int(zip(s.spd, dt).reduce(0.0) { $0 + Double($1.0 ?? 0) / 10 * $1.1 })
        let hrSamples = s.hr.filter { ($0 ?? 0) > 30 }.count
        let coverage = s.stats.hrCoveragePct > 0 ? s.stats.hrCoveragePct : Int((Double(hrSamples) / Double(n) * 100).rounded())
        let rung = s.fromHealth ? nil : Ladder.rungs.firstIndex { $0.reps == s.plan.reps && abs($0.runMin - s.plan.runMin) < 0.01 }
        let mile = s.stats.splits?.filter { $0.tookS > 240 }.map(\.tookS).min()

        return RunMetrics(startedAt: s.startedAt, date: date, fromWatch: s.fromWatch, durationS: duration, distanceM: distance,
                          runningS: running, longestBlockS: hb?.longestRunBlockS ?? 0, rung: rung, hrCoveragePct: coverage,
                          beatsPerMile: bpm, runPaceSecMi: pace, hrr60: median(drops), toFloorS: median(floors),
                          driftPct: drift, fullBlocksPct: full, trimp: trimp, zoneS: zones, fastestMileS: mile,
                          peakRunHr: hb?.peakRunHr, ceilingBpm: hb.map(\.ceilingBpm).flatMap { $0 > 0 ? $0 : nil },
                          rpe: s.effort?.rpe,
                          cadence: cads.count >= 12 ? cads.reduce(0, +) / Double(cads.count) : nil,
                          wattsPerBeat: wpb.count >= 12 ? wpb.reduce(0, +) / Double(wpb.count) : nil)
    }

    /// The block label in force at each sample.
    static func labelSeries(_ s: CompactSession) -> [String] {
        var out = [String](), li = 0, cur = ""
        out.reserveCapacity(s.t.count)
        for t in s.t {
            while li < s.labels.count && s.labels[li].t <= t { cur = s.labels[li].label; li += 1 }
            out.append(cur)
        }
        return out
    }

    static func maxHr(_ s: CompactSession, from a: Int, to b: Int) -> Double? {
        var m: Int?
        for (i, t) in s.t.enumerated() where t >= a && t <= b { if let h = s.hr[i], h > 30 { m = max(m ?? h, h) } }
        return m.map(Double.init)
    }

    static func hrNear(_ s: CompactSession, _ t: Int, within: Int = 6) -> Double? {
        var best: (d: Int, h: Int)?
        for (i, x) in s.t.enumerated() where abs(x - t) <= within {
            if let h = s.hr[i], h > 30, best == nil || abs(x - t) < best!.d { best = (abs(x - t), h) }
        }
        return best.map { Double($0.h) }
    }
}

func median(_ xs: [Double]) -> Double? {
    guard !xs.isEmpty else { return nil }
    let s = xs.sorted()
    return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
}

public struct WeekTotals: Equatable, Sendable, Identifiable {
    public var id: Date { start }
    public let start: Date
    public var runs = 0
    public var runningS = 0
    public var durationS = 0
    public var distanceM = 0
    public var trimp = 0.0
    public var zoneS = [Int](repeating: 0, count: 6)
}

public struct Trend: Equatable, Sendable {
    public let recent: Double
    public let earlier: Double
    /// Fractional change, recent against earlier.
    public var change: Double { earlier == 0 ? 0 : (recent - earlier) / abs(earlier) }
    /// True when the change is in the good direction and big enough to mean something.
    public let improving: Bool?
}

public struct ProgressRecord: Equatable, Sendable, Identifiable {
    public var id: String { title }
    public let title: String
    public let value: String
    public let startedAt: String
}

public struct ProgressReport: Sendable {
    public let runs: [RunMetrics]          // oldest first
    public let weeks: [WeekTotals]         // oldest first, empty weeks included
    public let now: Date

    public init(sessions: [CompactSession], restingHr: Double, hrMax: Double, now: Date = Date(), calendar: Calendar = .mondayFirst) {
        self.now = now
        runs = sessions.compactMap { RunMetrics.of($0, restingHr: restingHr, hrMax: hrMax) }.sorted { $0.date < $1.date }
        weeks = Self.weeks(runs, now: now, calendar: calendar)
    }

    static func weeks(_ runs: [RunMetrics], now: Date, calendar cal: Calendar) -> [WeekTotals] {
        guard let first = runs.first,
              let w0 = cal.dateInterval(of: .weekOfYear, for: first.date)?.start,
              let wN = cal.dateInterval(of: .weekOfYear, for: max(now, runs.last!.date))?.start else { return [] }
        var out: [WeekTotals] = []
        var d = w0
        while d <= wN {
            out.append(WeekTotals(start: d))
            d = cal.date(byAdding: .day, value: 7, to: d)!
        }
        for r in runs {
            guard let ws = cal.dateInterval(of: .weekOfYear, for: r.date)?.start,
                  let i = out.firstIndex(where: { $0.start == ws }) else { continue }
            out[i].runs += 1
            out[i].runningS += r.runningS
            out[i].durationS += r.durationS
            out[i].distanceM += r.distanceM
            out[i].trimp += r.trimp
            for z in 0..<6 { out[i].zoneS[z] += r.zoneS[z] }
        }
        return out
    }

    // MARK: load

    public func load(days: Int) -> Double {
        let from = now.addingTimeInterval(-Double(days) * 86_400)
        return runs.filter { $0.date > from && $0.date <= now }.reduce(0) { $0 + $1.trimp }
    }

    /// 7-day load over the 28-day weekly average. Nil until there are four weeks of runs.
    public var loadRatio: Double? {
        guard let first = runs.first, now.timeIntervalSince(first.date) >= 21 * 86_400 else { return nil }
        let chronic = load(days: 28) / 4
        return chronic > 0 ? load(days: 7) / chronic : nil
    }

    public static func loadWords(_ r: Double) -> String {
        switch r {
        case ..<0.8: return "lighter than usual — fine for a recovery week"
        case ..<1.3: return "steady building"
        case ..<1.5: return "building fast — keep the next runs easy"
        default: return "a spike — the injury-risk zone; ease off this week"
        }
    }

    // MARK: fitness and fatigue
    //
    // The Banister model TrainingPeaks made familiar: fitness is the 42-day average of daily load,
    // fatigue the 7-day average, form the difference. Form above zero: fresh; well below: tired.

    public struct FitnessDay: Equatable, Sendable, Identifiable {
        public var id: Date { date }
        public let date: Date
        public let fitness: Double
        public let fatigue: Double
        public var form: Double { fitness - fatigue }
    }

    public func fitnessSeries(days: Int = 120, calendar: Calendar = .mondayFirst) -> [FitnessDay] {
        guard let first = runs.first else { return [] }
        var byDay: [Date: Double] = [:]
        for r in runs { byDay[calendar.startOfDay(for: r.date), default: 0] += r.trimp }
        let start = calendar.startOfDay(for: first.date), end = calendar.startOfDay(for: now)
        var ctl = 0.0, atl = 0.0
        var out: [FitnessDay] = []
        var d = start
        let kc = 1 - exp(-1.0 / 42), ka = 1 - exp(-1.0 / 7)
        while d <= end {
            let load = byDay[d] ?? 0
            ctl += (load - ctl) * kc
            atl += (load - atl) * ka
            out.append(FitnessDay(date: d, fitness: ctl, fatigue: atl))
            d = calendar.date(byAdding: .day, value: 1, to: d)!
        }
        return Array(out.suffix(days))
    }

    public static func formWords(_ form: Double) -> String {
        switch form {
        case 5...: return "fresh — a good day to race or test"
        case -10..<5: return "balanced — training is being absorbed"
        case -25 ..< -10: return "carrying fatigue — normal in a building week"
        default: return "very tired — an easy few days would pay off"
        }
    }

    // MARK: consistency

    /// Weeks in a row with at least two runs, counting back from this week (this week counts once it has two).
    public var streakWeeks: Int {
        var n = 0
        for (i, w) in weeks.enumerated().reversed() {
            if w.runs >= 2 { n += 1 } else if i == weeks.count - 1 { continue } else { break }
        }
        return n
    }

    public var runsLast28Days: Int {
        let from = now.addingTimeInterval(-28 * 86_400)
        return runs.filter { $0.date > from }.count
    }

    // MARK: trends

    /// The last three runs against up to five before them. `lowerIsBetter` sets the good direction;
    /// changes under `noise` are called neither.
    public func trend(_ key: (RunMetrics) -> Double?, lowerIsBetter: Bool, noise: Double = 0.02) -> Trend? {
        let xs = runs.compactMap(key)
        guard xs.count >= 4 else { return nil }
        let recent = Array(xs.suffix(3)), earlier = Array(xs.dropLast(3).suffix(5))
        guard let r = median(recent), let e = median(earlier) else { return nil }
        let ch = e == 0 ? 0 : (r - e) / abs(e)
        let improving: Bool? = abs(ch) < noise ? nil : (lowerIsBetter ? ch < 0 : ch > 0)
        return Trend(recent: r, earlier: e, improving: improving)
    }

    public var beatsPerMileTrend: Trend? { trend(\.beatsPerMile, lowerIsBetter: true) }
    public var recoveryTrend: Trend? { trend(\.hrr60, lowerIsBetter: false, noise: 0.05) }
    public var paceTrend: Trend? { trend(\.runPaceSecMi, lowerIsBetter: true) }
    public var driftTrend: Trend? { trend(\.driftPct, lowerIsBetter: true, noise: 0.15) }
    public var wattsPerBeatTrend: Trend? { trend(\.wattsPerBeat, lowerIsBetter: false) }

    // MARK: records

    public var records: [ProgressRecord] {
        var out: [ProgressRecord] = []
        func best(_ title: String, _ key: (RunMetrics) -> Double?, lowest: Bool = false, _ fmt: (Double) -> String) {
            let xs = runs.compactMap { r in key(r).map { (r, $0) } }
            guard let b = lowest ? xs.min(by: { $0.1 < $1.1 }) : xs.max(by: { $0.1 < $1.1 }) else { return }
            out.append(ProgressRecord(title: title, value: fmt(b.1), startedAt: b.0.startedAt))
        }
        best("Longest run block", { $0.longestBlockS > 0 ? Double($0.longestBlockS) : nil }) { Self.clock($0) }
        best("Most running in a session", { $0.runningS > 0 ? Double($0.runningS) : nil }) { "\(Int(($0 / 60).rounded())) min" }
        best("Longest outing", { Double($0.distanceM) }) { String(format: "%.2f mi", $0 / 1609.344) }
        best("Fastest mile", { $0.fastestMileS.map(Double.init) }, lowest: true) { Self.clock($0) }
        best("Fewest beats per mile", \.beatsPerMile, lowest: true) { "\(Int($0.rounded()))" }
        best("Best one-minute recovery", \.hrr60) { "\(Int($0.rounded())) bpm" }
        return out
    }

    // MARK: words

    /// A few plain sentences on what has changed, best news first.
    public var headlines: [String] {
        var out: [String] = []
        if let t = beatsPerMileTrend, let i = t.improving {
            out.append(i ? "Running costs fewer heartbeats: \(Int(t.recent.rounded())) a mile lately against \(Int(t.earlier.rounded())) before (\(Self.pct(t.change))). That is the heart getting stronger."
                         : "Each mile is costing more heartbeats lately (\(Int(t.recent.rounded())) against \(Int(t.earlier.rounded()))). Heat, hills, poor sleep or a cold do this; it is not lost fitness unless it lasts weeks.")
        }
        if let t = recoveryTrend, let i = t.improving {
            out.append(i ? "Heart rate falls \(Int(t.recent.rounded())) bpm in the first minute of a walk, up from \(Int(t.earlier.rounded())): faster recovery."
                         : "Recovery in the walks is slower lately (\(Int(t.recent.rounded())) bpm in the first minute, against \(Int(t.earlier.rounded()))).")
        }
        if let t = paceTrend, t.improving == true {
            out.append("The run blocks are quicker: \(Self.clock(t.recent))/mi against \(Self.clock(t.earlier))/mi.")
        }
        if let r = loadRatio {
            out.append("This week's load is \(String(format: "%.1f", r))× your usual: \(Self.loadWords(r)).")
        }
        if streakWeeks >= 2 { out.append("\(streakWeeks) weeks in a row with at least two runs.") }
        return out
    }

    public static func clock(_ s: Double) -> String {
        let v = Int(s.rounded())
        return "\(v / 60):" + String(format: "%02d", v % 60)
    }

    static func pct(_ x: Double) -> String { (x >= 0 ? "+" : "−") + "\(Int((abs(x) * 100).rounded()))%" }
}

extension Calendar {
    /// Weeks start on Monday, as the plan's do.
    public static var mondayFirst: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.firstWeekday = 2
        c.minimumDaysInFirstWeek = 4
        return c
    }
}
