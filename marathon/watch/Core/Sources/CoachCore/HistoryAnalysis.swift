// What a runner's history says about them, so setting up takes a confirmation instead of a quiz.
// Runs from any app that writes to Apple Health (Strava, Nike Run Club, Runna, Garmin, Apple's
// Workout app…) and Zone Two's own runs are read for the last eight weeks:
//
// - volume: km a week (the last four weeks, so a holiday month long ago doesn't count), runs a week,
//   longest run;
// - continuous running: the longest stretch at running speed (≥ 1.95 m/s, gaps under 15 s ignored);
// - fitness: the best Daniels VDOT of any run of 3 km / 15 min or more. Training runs are slower than
//   races, so this is a floor, never an overestimate: paces start safe and the first time trial
//   corrects them. With no runs, Apple's VO2 max (× 0.85, its usual gap to VDOT) stands in;
// - habit: the weekdays they usually run, and the day of the week's longest run;
// - heart: the highest heart rate seen (robust peak, `HrLimits.observedMax`).
//
// From these: a suggested next goal and every onboarding answer, with sentences saying why.

import Foundation

public struct HistoryInsight: Equatable, Sendable {
    public var runs: Int
    public var weeksSeen: Int
    public var sources: [String]
    public var weeklyKm: Double
    public var runsPerWeek: Double
    public var longestKm: Double
    public var longestMin: Double
    public var continuousMinutes: Double
    /// The best effort as a race-equivalent (a floor on fitness).
    public var effort: RecentRace?
    public var vdot: Double?
    public var vdotFromVo2max: Bool
    /// Monday = 0.
    public var runDays: [Int]
    public var longRunDay: Int?
    public var observedMaxHr: Double?
    public var suggestedGoal: RaceGoal
    public var lines: [String]
}

public enum HistoryAnalysis {
    public static let windowDays = 56
    static let runMps = 1.95

    /// The longest stretch at running speed, in minutes (gaps under 15 s don't break it).
    public static func continuousMinutes(_ s: CompactSession) -> Double {
        let speeds = s.spd
        guard speeds.contains(where: { $0 != nil }) else {
            // No speed series: a run averaging running pace counts whole.
            let d = Double(s.stats.durationS), m = Double(s.stats.distanceM)
            return d > 0 && m / d >= runMps ? d / 60 : 0
        }
        var best = 0.0, start: Int?, lastRun: Int?
        for (i, v) in speeds.enumerated() {
            let t = s.t[i]
            if let v, Double(v) / 10 >= runMps {
                if start == nil || (lastRun.map { t - $0 > 15 } ?? true) { start = t }
                lastRun = t
                best = max(best, Double(t - start!))
            }
        }
        return best / 60
    }

    public static func analyze(_ all: [CompactSession], vo2max: Double? = nil, now: Date = Date(),
                               calendar: Calendar = .current, miles: Bool = false) -> HistoryInsight? {
        let dist = { (k: Double) -> String in
            miles ? String(format: "%.1f mi", k / 1.609344) : String(format: "%.1f km", k)
        }
        let perWeek = { (k: Double) -> String in
            miles ? String(format: "%.0f mi", k / 1.609344) : String(format: "%.0f km", k)
        }
        let since = now.addingTimeInterval(-Double(windowDays) * 86_400)
        let dated = all.compactMap { s in DateParse.iso(s.startedAt).map { (s, $0) } }
            .filter { $0.1 >= since && $0.1 <= now && $0.0.stats.durationS >= 300 }
        guard !dated.isEmpty || vo2max != nil else { return nil }

        let km = { (s: CompactSession) in Double(s.stats.distanceM) / 1000 }
        // Volume over the last four complete Monday–Sunday weeks (fewer if the history is shorter;
        // this week alone when that is all there is).
        let first = dated.map(\.1).min() ?? now
        let weeksSeen = max(1, Int((now.timeIntervalSince(first) / (7 * 86_400)).rounded(.up)))
        let thisWeek = calendar.dateInterval(of: .weekOfYear, for: now)?.start ?? now
        let fullWeeks = min(4, Int((thisWeek.timeIntervalSince(calendar.dateInterval(of: .weekOfYear, for: first)?.start ?? thisWeek) / (7 * 86_400)).rounded()))
        let recent = fullWeeks > 0
            ? dated.filter { $0.1 < thisWeek && $0.1 >= thisWeek.addingTimeInterval(-Double(fullWeeks) * 7 * 86_400) }
            : dated
        let volumeWeeks = Double(max(1, fullWeeks))
        let weeklyKm = recent.map { km($0.0) }.reduce(0, +) / volumeWeeks
        let runsPerWeek = Double(recent.count) / volumeWeeks
        let longest = dated.max { km($0.0) < km($1.0) }
        let longestKm = longest.map { km($0.0) } ?? 0
        let longestMin = longest.map { Double($0.0.stats.durationS) / 60 } ?? 0
        let continuous = min(120, dated.map { continuousMinutes($0.0) }.max() ?? 0)

        // Fitness floor from the best qualifying run.
        var best: (vdot: Double, race: RecentRace)?
        for (s, _) in dated where s.stats.distanceM >= 3000 && s.stats.durationS >= 900 {
            let v = Daniels.vdot(distanceM: Double(s.stats.distanceM), seconds: Double(s.stats.durationS))
            if v.isFinite, v > (best?.vdot ?? 0) { best = (v, RecentRace(distanceM: Double(s.stats.distanceM), seconds: Double(s.stats.durationS))) }
        }
        var vdot = best?.vdot, fromVo2 = false, effort = best?.race
        if vdot == nil, let v = vo2max, v > 20 {
            vdot = v * 0.85; fromVo2 = true
            effort = RecentRace(distanceM: 5000, seconds: Daniels.raceSeconds(vdot: v * 0.85, distanceM: 5000))
        }

        // Habit: weekdays run in at least a third of the weeks seen.
        let weekday = { (d: Date) in (calendar.component(.weekday, from: d) + 5) % 7 }
        var count = [Int](repeating: 0, count: 7)
        for (_, d) in dated { count[weekday(d)] += 1 }
        let span = Double(min(weeksSeen, windowDays / 7))
        var days = (0..<7).filter { Double(count[$0]) >= max(2, span / 3) }
        if days.count > 6 { days = Array((0..<7).sorted { count[$0] > count[$1] }.prefix(6)).sorted() }
        // Long-run day: the weekday of each week's longest run, most often.
        var longCount = [Int](repeating: 0, count: 7)
        let byWeek = Dictionary(grouping: dated) { calendar.dateInterval(of: .weekOfYear, for: $0.1)?.start ?? $0.1 }
        for (_, runs) in byWeek { if let top = runs.max(by: { km($0.0) < km($1.0) }) { longCount[weekday(top.1)] += 1 } }
        let longDay = longCount.max().flatMap { m in m > 0 ? longCount.firstIndex(of: m) : nil }
        if let l = longDay, days.count >= 2, !days.contains(l) { days = (days + [l]).sorted() }

        let goal = suggestedGoal(weeklyKm: weeklyKm, longestKm: longestKm, continuous: continuous)
        let sources = Array(Set(dated.map { source($0.0) })).sorted()

        var lines: [String] = []
        if !dated.isEmpty {
            lines.append("\(dated.count) run\(dated.count == 1 ? "" : "s") in the last \(min(weeksSeen, windowDays / 7)) weeks" +
                         (sources.isEmpty ? "." : ", from \(list(sources))."))
            lines.append("About \(perWeek(weeklyKm)) a week over \(String(format: "%.1f", runsPerWeek)) runs; the longest was \(dist(longestKm)) (\(Int(longestMin.rounded())) min).")
            if continuous >= 1 { lines.append("Longest stretch running without a walk: \(Int(continuous.rounded())) min.") }
        }
        if let v = vdot {
            lines.append(fromVo2 ? String(format: "No timed runs yet, so fitness comes from Apple's VO₂ max: a starting score of %.0f.", v)
                                 : String(format: "Your best effort gives a fitness score of at least %.0f; a time trial early on will sharpen it.", v))
        }
        if days.count >= 2 {
            let names = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
            lines.append("You usually run on \(list(days.map { names[$0] }))" + (longDay.map { ", longest on \(names[$0])." } ?? "."))
        }
        return HistoryInsight(runs: dated.count, weeksSeen: weeksSeen, sources: sources, weeklyKm: weeklyKm, runsPerWeek: runsPerWeek,
                              longestKm: longestKm, longestMin: longestMin, continuousMinutes: continuous, effort: effort, vdot: vdot,
                              vdotFromVo2max: fromVo2, runDays: days.count >= 2 ? days : [], longRunDay: days.count >= 2 ? longDay : nil,
                              observedMaxHr: HrLimits.observedMax(dated.map(\.0)), suggestedGoal: goal, lines: lines)
    }

    /// The next goal that fits where they are: a step up from what they already do comfortably.
    public static func suggestedGoal(weeklyKm: Double, longestKm: Double, continuous: Double) -> RaceGoal {
        if continuous < 25 || weeklyKm < 6 { return .startRunning }
        if longestKm < 7 || weeklyKm < 15 { return .fiveK }
        if longestKm < 12 || weeklyKm < 28 { return .tenK }
        if longestKm < 22 || weeklyKm < 45 { return .half }
        return .marathon
    }

    /// Weeks to give a goal from where they are: the goal's usual length, or long enough for the long
    /// run to grow about 1 km a week to what the race wants (plus the taper), whichever is longer.
    public static func suggestedWeeks(goal: RaceGoal, insight: HistoryInsight?) -> Int {
        guard goal != .startRunning else { return goal.defaultWeeks }
        let longest = insight?.longestKm ?? 0
        let grow = Int(max(0, goal.longRunCapKm - longest).rounded(.up)) + goal.taperWeeks + 2
        return min(30, max(goal.minimumWeeks, goal.defaultWeeks, grow))
    }

    /// One line on why this goal fits.
    public static func goalReason(_ h: HistoryInsight, miles: Bool = false) -> String {
        let k = miles ? 1.609344 : 1, u = miles ? "mi" : "km"
        return String(format: "Suggested from your running: %.0f %@ a week, longest %.0f %@, %d min non-stop.",
                      h.weeklyKm / k, u, h.longestKm / k, u, Int(h.continuousMinutes.rounded()))
    }

    /// Who recorded a run ("Strava", "Zone Two"…).
    static func source(_ s: CompactSession) -> String {
        if s.fromWatch { return "Zone Two" }
        if s.fromHealth, let r = s.notes.range(of: "recorded by ") {
            return String(s.notes[r.upperBound...]).trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        }
        return s.stats.source == "web" ? "the web app" : "Apple Health"
    }

    static func list(_ xs: [String]) -> String {
        xs.count <= 1 ? xs.joined() : xs.dropLast().joined(separator: ", ") + " and " + xs.last!
    }
}
