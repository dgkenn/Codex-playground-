// A plan for any runner, from a few answers: the goal (start running, 5K, 10K, half, marathon), when,
// what they can do now, which days they have, and how hard they want to push. The rules follow the
// engine (engine/marathon_engine/plan.py): run/walk until 30 minutes is continuous; then phases of
// base, build, peak and taper; weekly volume grows no faster than the chosen rate with a lighter
// week every fourth; the long run stays under about 30% of the week; at most two hard days, never
// back to back or the day before the long run; easy running capped at Zone 2 heart rate; time
// trials recalibrate the paces. Everything after generation is adaptive (ladder, readiness, niggles,
// load), and the athlete can move, swap and skip sessions.

import Foundation

public enum RaceGoal: String, Codable, CaseIterable, Sendable {
    case startRunning, fiveK, tenK, half, marathon

    public var label: String {
        switch self {
        case .startRunning: return "Run 30 minutes non-stop"
        case .fiveK: return "5K"
        case .tenK: return "10K"
        case .half: return "Half marathon"
        case .marathon: return "Marathon"
        }
    }

    public var distanceM: Double? {
        switch self {
        case .startRunning: return nil
        case .fiveK: return 5000
        case .tenK: return 10000
        case .half: return 21097.5
        case .marathon: return 42195
        }
    }

    /// Weeks after the run/walk foundation when no date is given, and the fewest that make sense.
    var defaultWeeks: Int { [.startRunning: 4, .fiveK: 8, .tenK: 10, .half: 12, .marathon: 16][self]! }
    var minimumWeeks: Int { [.startRunning: 2, .fiveK: 5, .tenK: 6, .half: 8, .marathon: 12][self]! }
    var taperWeeks: Int { [.startRunning: 0, .fiveK: 1, .tenK: 1, .half: 2, .marathon: 3][self]! }
    /// Peak weekly km on five running days, balanced ambition.
    var peakKm: Double { [.startRunning: 18, .fiveK: 30, .tenK: 38, .half: 48, .marathon: 62][self]! }
    var longRunCapKm: Double { [.startRunning: 6, .fiveK: 10, .tenK: 14, .half: 19, .marathon: 32][self]! }
}

public enum PlanStyle: String, Codable, CaseIterable, Sendable {
    /// Easy running by heart rate (Zone 2), workouts by pace with heart rate as a guard.
    case heartRate
    /// Everything by pace.
    case pace
}

public enum PlanAmbition: String, Codable, CaseIterable, Sendable {
    case gentle, balanced, ambitious

    public var label: String { rawValue.capitalized }
    var weeklyGrowth: Double { [.gentle: 0.06, .balanced: 0.08, .ambitious: 0.10][self]! }
    var peakFactor: Double { [.gentle: 0.85, .balanced: 1.0, .ambitious: 1.15][self]! }
}

public struct RecentRace: Codable, Equatable, Sendable {
    public var distanceM: Double
    public var seconds: Double
    public init(distanceM: Double, seconds: Double) { self.distanceM = distanceM; self.seconds = seconds }
}

/// Everything a runner can tune beyond the basics. All optional: an empty set of options gives the
/// standard plan, and plans saved before an option existed read back unchanged.
public struct PlanOptions: Codable, Equatable, Sendable {
    /// Plan length after the run/walk foundation when there is no race date (weeks).
    public var weeks: Int?
    /// A finish time to train for (seconds); race-pace sessions use it instead of the prediction.
    public var goalTimeS: Double?
    /// Hard sessions a week (0–2) instead of the plan's choice.
    public var qualityPerWeek: Int?
    /// Session types to leave out: "hills", "intervals", "threshold", "race_pace", "time_trial", "strides".
    public var avoid: [String]
    /// The longest a long run may take (minutes).
    public var longRunMaxMinutes: Double?
    /// Most minutes available on a weekday (Monday = 0), for any run that day.
    public var dayMaxMinutes: [Int: Double]
    /// Days for easy cross-training (bike, swim, elliptical) instead of nothing.
    public var crossTrainDays: [Int]
    /// Run/walk inside easy and long runs, as long as you like (the Galloway way).
    public var walkBreaks: Bool
    public var walkBreakRunMin: Double
    public var walkBreakWalkMin: Double
    /// Your own top of Zone 2 (bpm), e.g. from a lab test or your talk test.
    public var easyHrCap: Double?
    /// Include 5K time trials that recalibrate paces.
    public var timeTrials: Bool
    /// A lighter week every N weeks (3, 4 or 5; 0 for none).
    public var cutbackEvery: Int
    /// Taper length (weeks) instead of the race's default.
    public var taperWeeks: Int?

    public init(weeks: Int? = nil, goalTimeS: Double? = nil, qualityPerWeek: Int? = nil, avoid: [String] = [],
                longRunMaxMinutes: Double? = nil, dayMaxMinutes: [Int: Double] = [:], crossTrainDays: [Int] = [],
                walkBreaks: Bool = false, walkBreakRunMin: Double = 4, walkBreakWalkMin: Double = 1, easyHrCap: Double? = nil,
                timeTrials: Bool = true, cutbackEvery: Int = 4, taperWeeks: Int? = nil) {
        self.weeks = weeks; self.goalTimeS = goalTimeS; self.qualityPerWeek = qualityPerWeek; self.avoid = avoid
        self.longRunMaxMinutes = longRunMaxMinutes; self.dayMaxMinutes = dayMaxMinutes; self.crossTrainDays = crossTrainDays
        self.walkBreaks = walkBreaks; self.walkBreakRunMin = walkBreakRunMin; self.walkBreakWalkMin = walkBreakWalkMin
        self.easyHrCap = easyHrCap; self.timeTrials = timeTrials; self.cutbackEvery = cutbackEvery; self.taperWeeks = taperWeeks
    }

    enum CodingKeys: String, CodingKey {
        case weeks, goalTimeS, qualityPerWeek, avoid, longRunMaxMinutes, dayMaxMinutes, crossTrainDays, walkBreaks
        case walkBreakRunMin, walkBreakWalkMin, easyHrCap, timeTrials, cutbackEvery, taperWeeks
    }

    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        let o = PlanOptions()
        weeks = try c.decodeIfPresent(Int.self, forKey: .weeks)
        goalTimeS = try c.decodeIfPresent(Double.self, forKey: .goalTimeS)
        qualityPerWeek = try c.decodeIfPresent(Int.self, forKey: .qualityPerWeek)
        avoid = try c.decodeIfPresent([String].self, forKey: .avoid) ?? o.avoid
        longRunMaxMinutes = try c.decodeIfPresent(Double.self, forKey: .longRunMaxMinutes)
        dayMaxMinutes = try c.decodeIfPresent([Int: Double].self, forKey: .dayMaxMinutes) ?? o.dayMaxMinutes
        crossTrainDays = try c.decodeIfPresent([Int].self, forKey: .crossTrainDays) ?? o.crossTrainDays
        walkBreaks = try c.decodeIfPresent(Bool.self, forKey: .walkBreaks) ?? o.walkBreaks
        walkBreakRunMin = try c.decodeIfPresent(Double.self, forKey: .walkBreakRunMin) ?? o.walkBreakRunMin
        walkBreakWalkMin = try c.decodeIfPresent(Double.self, forKey: .walkBreakWalkMin) ?? o.walkBreakWalkMin
        easyHrCap = try c.decodeIfPresent(Double.self, forKey: .easyHrCap)
        timeTrials = try c.decodeIfPresent(Bool.self, forKey: .timeTrials) ?? o.timeTrials
        cutbackEvery = try c.decodeIfPresent(Int.self, forKey: .cutbackEvery) ?? o.cutbackEvery
        taperWeeks = try c.decodeIfPresent(Int.self, forKey: .taperWeeks)
    }

    /// The quality types a runner can leave out, with words.
    public static let avoidable: [(type: String, label: String)] = [
        ("strides", "Strides"), ("hills", "Hill repeats"), ("threshold", "Tempo runs"),
        ("intervals", "Intervals"), ("race_pace", "Race-pace sessions"), ("time_trial", "Time trials"),
    ]
}

public struct PlanRequest: Codable, Equatable, Sendable {
    public var goal: RaceGoal
    public var raceDate: Date?
    public var startDate: Date
    /// How long they can run without stopping today (minutes).
    public var continuousMinutes: Double
    public var recentRace: RecentRace?
    public var weeklyKm: Double?
    /// Monday = 0.
    public var runDays: [Int]
    public var longRunDay: Int
    public var strengthDays: [Int]
    public var style: PlanStyle
    public var ambition: PlanAmbition
    public var age: Double
    public var restingHr: Double
    public var maxHr: Double?
    /// The fine-tuning (nil in plans built before 0.9: the standard plan).
    public var options: PlanOptions?
    /// The personal aerobic-threshold ceiling (HrLimits) when known: easy runs stay under it.
    public var vt1Bpm: Double?

    public var opts: PlanOptions { options ?? PlanOptions() }

    public init(goal: RaceGoal, raceDate: Date? = nil, startDate: Date, continuousMinutes: Double, recentRace: RecentRace? = nil,
                weeklyKm: Double? = nil, runDays: [Int], longRunDay: Int, strengthDays: [Int] = [], style: PlanStyle = .heartRate,
                ambition: PlanAmbition = .balanced, age: Double, restingHr: Double, maxHr: Double? = nil,
                options: PlanOptions? = nil, vt1: Double? = nil) {
        self.goal = goal; self.raceDate = raceDate; self.startDate = startDate; self.continuousMinutes = continuousMinutes
        self.recentRace = recentRace; self.weeklyKm = weeklyKm; self.runDays = runDays; self.longRunDay = longRunDay
        self.strengthDays = strengthDays; self.style = style; self.ambition = ambition; self.age = age
        self.restingHr = restingHr; self.maxHr = maxHr; self.options = options; self.vt1Bpm = vt1
    }

    public var hrMax: Double { maxHr ?? (208 - 0.7 * age).rounded() }
}

public struct PlanMeta: Codable, Equatable, Sendable {
    public var request: PlanRequest
    /// Monday of week 1.
    public var startDate: Date
    public var raceDate: Date
    public var paces: TrainingPaces?
    /// The ladder step the run/walk foundation starts at, when there is one.
    public var startRung: Int?
    public var createdAt: Date
    /// Things the athlete should know (a race too soon, a big jump in volume).
    public var warnings: [String]
}

public struct WeekReview: Equatable, Sendable {
    public let done: Int
    public let planned: Int
    public let hold: Bool
    public let text: String
}

public enum PlanBuilder {
    /// A new runner with no race to go on: about a 33-minute 5K (paces are refined by the first time trial).
    public static let defaultVdot = 30.0

    public static func build(_ r: PlanRequest, calendar: Calendar = .mondayFirst, now: Date = Date()) -> TrainingPlan {
        var warnings: [String] = []
        let o = r.opts
        let start = monday(r.startDate, calendar)
        let runDays = Array(Set(r.runDays + [r.longRunDay])).sorted()
        let zones = HrZones(rest: r.restingHr, max: r.hrMax)
        let vdot = r.recentRace.map { Daniels.vdot(distanceM: $0.distanceM, seconds: $0.seconds) } ?? defaultVdot
        let paces = TrainingPaces(vdot: min(85, max(20, vdot)))

        // Run/walk first, until 30 minutes is continuous (the ladder moves on evidence, about a step a week).
        var startRung: Int?
        var foundationWeeks = 0
        if r.continuousMinutes < 30 {
            let rung = Ladder.rungs.lastIndex { $0.runMin <= max(1, r.continuousMinutes) } ?? 0
            startRung = rung
            foundationWeeks = max(2, GoalEstimate.goalRung - rung + 1)
        }

        // How many weeks after the foundation.
        var mainWeeks = max(r.goal.minimumWeeks, o.weeks ?? r.goal.defaultWeeks)
        var raceDate = calendar.date(byAdding: .day, value: 7 * (foundationWeeks + mainWeeks) - 1, to: start)!
        if let rd = r.raceDate, r.goal != .startRunning {
            let weeks = (calendar.dateComponents([.day], from: start, to: monday(rd, calendar)).day ?? 0) / 7 + 1
            mainWeeks = weeks - foundationWeeks
            raceDate = rd
            if mainWeeks < r.goal.minimumWeeks {
                warnings.append("The race is close for where you are starting: \(max(mainWeeks, 0)) weeks after the run/walk start, against at least \(r.goal.minimumWeeks) for a \(r.goal.label). The plan is compressed; a later race would be kinder.")
                mainWeeks = max(mainWeeks, r.goal.minimumWeeks)
            }
        }

        var phases: [PlanPhase] = []
        var weekNo = 0
        func nextWeek() -> Int { weekNo += 1; return weekNo }

        if foundationWeeks > 0 {
            var weeks: [PlanWeek] = []
            for i in 0..<foundationWeeks {
                var sessions: [PlanSession] = []
                for d in runDays {
                    sessions.append(PlanSession(day: d, title: "Run-walk", type: "run_walk", minutes: 35,
                                                structure: "Your ladder step: run blocks end at your ceiling, walks until heart rate settles. Run on the Zone Two watch app."))
                }
                sessions += strength(r.strengthDays, avoiding: runDays)
                weeks.append(PlanWeek(week: nextWeek(), cutback: false, focus: i == 0 ? "Start where you are" : "Climb the ladder", sessions: sessions.sorted { $0.day < $1.day }))
            }
            phases.append(PlanPhase(phase: "foundation", label: "Foundation", gateNote: "Thirty minutes of continuous running (ladder step 10).", weeks: weeks))
        }

        // Volume: from today's (or what the foundation ends at) to the goal's peak.
        let daysFactor = min(1.2, max(0.6, Double(runDays.count) / 5))
        let peak = r.goal.peakKm * daysFactor * r.ambition.peakFactor
        let startKm: Double = {
            if let k = r.weeklyKm, k > 0, foundationWeeks == 0 { return k }
            // About 30 easy minutes on each run day.
            return Double(runDays.count) * 30 * 60 / paces.easy
        }()
        if let k = r.weeklyKm, k > peak * 1.1 { warnings.append("You already run \(Int(k)) km a week, more than this plan's peak (\(Int(peak))). Choose Ambitious, or a longer race.") }

        // Phase lengths for the main block.
        let taper = min(max(0, o.taperWeeks ?? r.goal.taperWeeks), max(0, mainWeeks - 2))
        let rest = max(1, mainWeeks - taper)
        let base = r.goal == .startRunning ? rest : max(1, Int((Double(rest) * 0.4).rounded()))
        let build = r.goal == .startRunning ? 0 : max(1, Int((Double(rest) * 0.35).rounded()))
        let peakW = max(0, rest - base - build)
        let plan: [(id: String, label: String, n: Int, gate: String)] = [
            ("base", "Base", base, "Easy miles and strides: the engine everything else is built on."),
            ("build", "Build", build, "Tempo and intervals added; the long run grows."),
            ("peak", "Peak", peakW, "Race-specific sessions at goal pace."),
            ("taper", "Taper", taper, "Less volume, same sharpness: arrive fresh."),
        ].filter { $0.n > 0 }

        var km = startKm
        var mainIndex = 0
        let totalMain = plan.reduce(0) { $0 + $1.n }
        // The long run has its own climb: from about 30% of today's week to the goal's peak long run
        // (capped by distance, and by half the peak week — a marathon's long run is most of a week).
        let share = runDays.count <= 3 ? 0.36 : 0.3
        let longShareMax = r.goal == .marathon ? 0.5 : 0.45
        var peakLong = r.goal == .startRunning ? 30 * 60 / paces.easy : min(r.goal.longRunCapKm, peak * longShareMax)
        if let cap = o.longRunMaxMinutes ?? o.dayMaxMinutes[r.longRunDay] { peakLong = min(peakLong, cap * 60 / paces.easy) }
        var long = max(4, min(peakLong, startKm * share))
        let climbWeeks = max(1, (1...max(1, totalMain - taper)).filter { $0 % 4 != 0 }.count - 1)
        let longStep = max(0, peakLong - long) / Double(climbWeeks)
        var maxKm = km, maxLong = long
        for ph in plan {
            var weeks: [PlanWeek] = []
            for i in 0..<ph.n {
                mainIndex += 1
                let isRaceWeek = mainIndex == totalMain && r.goal != .startRunning
                var weekKm: Double
                var cutback = false
                var weekLong: Double
                if ph.id == "taper" {
                    let left = totalMain - mainIndex                  // 0 in race week
                    weekKm = maxKm * [0.45, 0.65, 0.8][min(left, 2)]
                    weekLong = maxLong * [0.4, 0.6, 0.75][min(left, 2)]
                } else if o.cutbackEvery > 1, mainIndex % o.cutbackEvery == 0 {
                    cutback = true
                    weekKm = km * 0.8
                    weekLong = long * 0.8
                } else {
                    if mainIndex > 1 {
                        km = min(peak, km * (1 + r.ambition.weeklyGrowth))
                        // Never more than half the week, and never more than 2 km longer than last time.
                        long = min(peakLong, long + min(longStep, 2), km * longShareMax)
                    }
                    weekKm = km
                    weekLong = long
                    maxKm = max(maxKm, km)
                    maxLong = max(maxLong, long)
                }
                let trials = o.timeTrials && !o.avoid.contains("time_trial")
                let firstTrial = trials && r.recentRace == nil && r.goal != .startRunning && ph.id == "base" && i == min(1, ph.n - 1)
                let endTrial = trials && ph.id == "build" && i == ph.n - 1 && !isRaceWeek
                let sessions = weekSessions(phase: ph.id, weekInPhase: i, phaseWeeks: ph.n, km: weekKm, longKm: weekLong, r: r, runDays: runDays,
                                            paces: paces, zones: zones, cutback: cutback, timeTrial: firstTrial || endTrial,
                                            raceWeek: isRaceWeek)
                let focus = isRaceWeek ? "Race week" : cutback ? "Lighter week: absorb the training" : focusText(ph.id, i)
                let actual = sessions.reduce(0) { $0 + ($1.km ?? 0) }
                weeks.append(PlanWeek(week: nextWeek(), cutback: cutback, focus: focus,
                                      sessions: sessions + strength(r.strengthDays, avoiding: sessions.map(\.day)),
                                      km: (actual * 10).rounded() / 10))
            }
            phases.append(PlanPhase(phase: ph.id, label: ph.label, gateNote: ph.gate, weeks: weeks.map { w in
                var w = w; w.sessions.sort { $0.day < $1.day }; return w
            }))
        }

        // Honest about what the time allows: a race needs a long run near its own demands.
        let neededLong: Double? = [.tenK: 10, .half: 15, .marathon: 28][r.goal]
        if let need = neededLong, maxLong < need - 0.5 {
            warnings.append("Before race day the long run only reaches \(Int(maxLong.rounded())) km; a \(r.goal.label.lowercased()) wants about \(Int(need)). A later race, more running days, or a shorter race first would be safer.")
        }
        if let g = o.goalTimeS, let d = r.goal.distanceM {
            let predicted = Daniels.raceSeconds(vdot: paces.vdot, distanceM: d)
            if g < predicted * 0.95 {
                warnings.append("Your goal (\(TrainingPaces.clock(g))) is faster than today's fitness predicts (\(TrainingPaces.clock(predicted))). Race-pace sessions train at goal pace; easy days stay easy. The time trials will tell you whether it is on.")
            }
        }
        let meta = PlanMeta(request: r, startDate: start, raceDate: raceDate, paces: paces, startRung: startRung,
                            createdAt: now, warnings: warnings)
        return TrainingPlan(phases: phases, runDays: runDays, strengthDays: r.strengthDays, meta: meta)
    }

    static func focusText(_ phase: String, _ i: Int) -> String {
        switch phase {
        case "base": return i == 0 ? "Easy running, often" : "Aerobic base"
        case "build": return "Add some speed"
        case "peak": return "Race-specific"
        default: return "Taper"
        }
    }

    static func monday(_ d: Date, _ cal: Calendar) -> Date {
        cal.dateInterval(of: .weekOfYear, for: d)?.start ?? cal.startOfDay(for: d)
    }

    static func strength(_ days: [Int], avoiding: [Int]) -> [PlanSession] {
        days.filter { !avoiding.contains($0) }.map {
            PlanSession(day: $0, title: "Strength", type: "strength", minutes: 30,
                        structure: "Squats, lunges, calf raises, single-leg balance, planks: two or three rounds. Strong legs and hips are the cheapest injury insurance there is.")
        }
    }

    /// Hard days: as far from the long run and each other as the run days allow, never the day before it.
    static func qualityDays(_ runDays: [Int], long: Int, count: Int) -> [Int] {
        func gap(_ a: Int, _ b: Int) -> Int { let d = abs(a - b); return min(d, 7 - d) }
        var picked: [Int] = []
        let options = runDays.filter { $0 != long && $0 != (long + 6) % 7 }
        for _ in 0..<count {
            let best = options.filter { d in !picked.contains(d) && picked.allSatisfy { gap($0, d) >= 2 } }
                .max { a, b in
                    let ga = ([long] + picked).map { gap($0, a) }.min()!, gb = ([long] + picked).map { gap($0, b) }.min()!
                    return ga == gb ? a > b : ga < gb
                }
            if let b = best { picked.append(b) }
        }
        return picked.sorted()
    }

    static func weekSessions(phase: String, weekInPhase i: Int, phaseWeeks: Int, km: Double, longKm: Double, r: PlanRequest, runDays: [Int],
                             paces p: TrainingPaces, zones z: HrZones, cutback: Bool, timeTrial: Bool, raceWeek: Bool) -> [PlanSession] {
        let o = r.opts
        let w = Workouts(p: p, z: z, style: r.style, goal: r.goal, options: o, vt1: r.vt1Bpm)
        let long = r.longRunDay
        var out: [PlanSession] = []
        var used = 0.0

        // The race itself, on its day of race week.
        if raceWeek, let d = r.goal.distanceM {
            out.append(w.race(day: long, meters: d))
            used += d / 1000
        }

        // Hard days.
        var qCount: Int = {
            if r.goal == .startRunning { return phase == "base" && i > 0 ? 1 : 0 }
            switch phase {
            case "base": return 1                                  // strides or hills: gentle quality
            case "build", "peak": return runDays.count >= 4 && !cutback ? 2 : 1
            default: return 1
            }
        }()
        if let q = o.qualityPerWeek { qCount = min(max(0, q), phase == "taper" || raceWeek ? 1 : 2, max(0, runDays.count - 1)) }
        let qDays = qualityDays(runDays, long: long, count: qCount)
        for (k, d) in qDays.enumerated() {
            let s: PlanSession
            if timeTrial && k == 0 { s = w.timeTrial(day: d) }
            else if raceWeek { s = w.sharpener(day: d) }
            else {
                switch phase {
                case "base": s = i % 2 == 0 || r.goal == .startRunning ? w.strides(day: d, km: max(4, km * 0.15)) : w.hills(day: d, reps: min(10, 6 + i))
                case "build": s = k == 0 ? w.tempo(day: d, minutes: min(30, 15 + 3 * Double(i))) : w.intervals(day: d, step: i)
                case "peak": s = k == 0 ? w.racePace(day: d, step: i) : w.tempo(day: d, minutes: 25)
                default: s = w.sharpener(day: d)
                }
            }
            let fitted = w.substitute(s, day: d, km: km, step: i)
            if let f = fitted {
                out.append(f)
                used += f.km ?? 0
            }
        }

        // The long run (unless the race is on that day).
        if !raceWeek {
            let longKm = max(4, longKm)
            let marathonFinish = r.goal == .marathon && phase == "peak" && !cutback
            out.append(w.long(day: long, km: (longKm * 2).rounded() / 2, finishAtMarathonPace: marathonFinish))
            used += longKm
        }

        // Easy runs fill the rest, at least 20 minutes each.
        let easyDays = runDays.filter { d in !out.contains { $0.day == d } }
        let left = max(0, km - used)
        for d in easyDays {
            let k = max(20 * 60 / p.easy, left / Double(max(1, easyDays.count)))
            out.append(w.easy(day: d, km: min(k, 16)))
        }
        // Fit each day's time limit.
        out = out.map { s in
            guard let cap = o.dayMaxMinutes[s.day], let m = s.minutes, m > cap + 1 else { return s }
            return w.fit(s, minutes: cap)
        }
        // Cross-training on chosen non-running days.
        for d in o.crossTrainDays where !out.contains(where: { $0.day == d }) {
            out.append(w.cross(day: d, minutes: min(45, o.dayMaxMinutes[d] ?? 40)))
        }
        return out
    }

    /// Start again from this week with new settings (days, goal, options…) or from where the runner
    /// really is: `recentWeeklyKm` from their last weeks, `continuousMinutes` from the ladder. The race
    /// date stays unless the request changes it.
    public static func replan(_ request: PlanRequest, from date: Date = Date(), recentWeeklyKm: Double? = nil,
                              continuousMinutes: Double? = nil, calendar: Calendar = .mondayFirst) -> TrainingPlan {
        var r = request
        r.startDate = date
        if let k = recentWeeklyKm, k > 0 { r.weeklyKm = k }
        if let c = continuousMinutes { r.continuousMinutes = max(r.continuousMinutes, c) }
        return build(r, calendar: calendar, now: date)
    }

    /// Looking back at last week: when most of it did not happen, hold rather than climb.
    public static func review(planned: PlanWeek, doneDays: [Int], skippedDays: [Int]) -> WeekReview? {
        let runs = planned.sessions.filter(\.isRun)
        guard runs.count >= 2 else { return nil }
        let done = runs.filter { doneDays.contains($0.day) }.count
        let share = Double(done) / Double(runs.count)
        if share < 0.6 {
            return WeekReview(done: done, planned: runs.count, hold: true,
                              text: "Last week: \(done) of \(runs.count) runs. Rather than climb on a week that did not happen, rebuild the plan from where you are: same race, volume from what you actually ran.")
        }
        return nil
    }

    /// Paces changed (a time trial, a race): every session from `fromWeek` on takes the new targets.
    public static func recalibrate(_ plan: TrainingPlan, vdot: Double, fromWeek: Int) -> TrainingPlan {
        guard var meta = plan.meta else { return plan }
        var r = meta.request
        r.recentRace = RecentRace(distanceM: 5000, seconds: Daniels.raceSeconds(vdot: vdot, distanceM: 5000))
        r.startDate = meta.startDate
        let fresh = build(r, now: meta.createdAt)
        var out = plan
        var n = 0
        for pi in out.phases.indices {
            for wi in out.phases[pi].weeks.indices {
                n += 1
                guard n >= fromWeek, let fp = fresh.phases.first(where: { $0.phase == out.phases[pi].phase }),
                      wi < fp.weeks.count else { continue }
                for si in out.phases[pi].weeks[wi].sessions.indices {
                    let s = out.phases[pi].weeks[wi].sessions[si]
                    if let match = fp.weeks[wi].sessions.first(where: { $0.type == s.type }) {
                        out.phases[pi].weeks[wi].sessions[si].workout = match.workout
                        out.phases[pi].weeks[wi].sessions[si].structure = match.structure
                    }
                }
            }
        }
        meta.paces = TrainingPaces(vdot: vdot)
        out.meta = meta
        return out
    }
}

/// The session library: each returns a plan session with its steps and targets.
public struct Workouts {
    let p: TrainingPaces
    let z: HrZones
    let style: PlanStyle
    let goal: RaceGoal
    var options = PlanOptions()

    var vt1: Double?

    public init(p: TrainingPaces, z: HrZones, style: PlanStyle, goal: RaceGoal, options: PlanOptions = PlanOptions(), vt1: Double? = nil) {
        self.p = p; self.z = z; self.style = style; self.goal = goal; self.options = options; self.vt1 = vt1
    }

    /// The library for a built plan.
    public init?(meta: PlanMeta) {
        guard let paces = meta.paces else { return nil }
        let r = meta.request
        self.init(p: paces, z: HrZones(rest: r.restingHr, max: r.hrMax), style: r.style, goal: r.goal, options: r.opts, vt1: r.vt1Bpm)
    }

    private var easyTop: Double { options.easyHrCap ?? vt1 ?? z.zoneTwoTop }

    private func easyTarget() -> StepTarget {
        style == .heartRate ? StepTarget(paceFast: nil, paceSlow: nil, hrLow: min(z.zone(2).lo, easyTop - 10), hrHigh: easyTop, effort: "conversational")
                            : StepTarget(paceFast: p.easyFast, paceSlow: p.easySlow, effort: "conversational")
    }
    private func pace(_ s: Double, spread: Double = 6, effort: String? = nil) -> StepTarget {
        StepTarget(paceFast: s - spread, paceSlow: s + spread, effort: effort)
    }
    private func wu(_ km: Double = 2) -> WorkoutBlock { WorkoutBlock(1, [WorkoutStep(.warmup, meters: km * 1000, target: easyTarget(), label: "Warm up")]) }
    private func cd(_ km: Double = 1.5) -> WorkoutBlock { WorkoutBlock(1, [WorkoutStep(.cooldown, meters: km * 1000, target: easyTarget(), label: "Cool down")]) }

    private func session(_ day: Int, _ type: String, _ title: String, _ wk: StructuredWorkout) -> PlanSession {
        let secs = wk.estSeconds(easyPace: p.easy), m = wk.estMeters(easyPace: p.easy)
        return PlanSession(day: day, title: title, type: type, minutes: (secs / 60).rounded(), km: (m / 100).rounded() / 10,
                           structure: wk.purpose, workout: wk, hrCeilingBpm: style == .heartRate && ["easy", "long"].contains(type) ? easyTop : nil)
    }

    /// Easy running for `km`: one steady step, or run/walk repeats when the runner wants walk breaks.
    private func easyBlocks(_ km: Double, label: String) -> [WorkoutBlock] {
        guard options.walkBreaks else { return [WorkoutBlock(1, [WorkoutStep(.steady, meters: km * 1000, target: easyTarget(), label: label)])] }
        let run = options.walkBreakRunMin * 60, walk = options.walkBreakWalkMin * 60
        let total = km * p.easy * 1.08                               // walk breaks slow the average a little
        let reps = max(1, Int((total / (run + walk)).rounded()))
        return [WorkoutBlock(reps, [WorkoutStep(.work, seconds: run, target: easyTarget(), label: "Run"),
                                    WorkoutStep(.recovery, seconds: walk, target: StepTarget(effort: "brisk walk"), label: "Walk")])]
    }

    public func easy(day: Int, km: Double) -> PlanSession {
        let k = (km * 2).rounded() / 2
        return session(day, "easy", "Easy run", StructuredWorkout(name: "Easy \(fmt(k)) km" + (options.walkBreaks ? " (run/walk)" : ""),
            blocks: easyBlocks(k, label: "Easy"),
            purpose: "Zone 2: easy enough to talk in full sentences. Most of your running lives here; it builds the heart, the legs and the habit."))
    }

    public func long(day: Int, km: Double, finishAtMarathonPace: Bool = false) -> PlanSession {
        if finishAtMarathonPace, km >= 16 {
            let mp = goalPace(42195)
            return session(day, "long", "Long run", StructuredWorkout(name: "Long \(fmt(km)) km, marathon-pace finish",
                blocks: [WorkoutBlock(1, [WorkoutStep(.steady, meters: (km - 6) * 1000, target: easyTarget(), label: "Easy")]),
                         WorkoutBlock(1, [WorkoutStep(.work, meters: 6000, target: pace(mp, spread: 5), label: "Marathon pace")])],
                purpose: "The long run with its last 6 km at goal pace: practise the pace, the fuelling and the focus on tired legs."))
        }
        return session(day, "long", "Long run", StructuredWorkout(name: "Long \(fmt(km)) km" + (options.walkBreaks ? " (run/walk)" : ""),
            blocks: easyBlocks(km, label: "Long and easy"),
            purpose: "The week's most important run: time on your feet at an easy effort. Slower than you think, and take water if it is over an hour."))
    }

    public func strides(day: Int, km: Double) -> PlanSession {
        let k = max(2.5, (km * 2).rounded(.down) / 2)
        return session(day, "strides", "Easy + strides", StructuredWorkout(name: "Easy \(fmt(k)) km + 6 strides",
            blocks: [WorkoutBlock(1, [WorkoutStep(.steady, meters: k * 1000, target: easyTarget(), label: "Easy")]),
                     WorkoutBlock(6, [WorkoutStep(.work, seconds: 20, target: StepTarget(paceFast: nil, paceSlow: nil, effort: "fast and relaxed, not a sprint"), label: "Stride"),
                                      WorkoutStep(.recovery, seconds: 60, target: StepTarget(effort: "walk or jog"), label: "Recover")])],
            purpose: "Short, quick, relaxed bursts after an easy run: they teach good form and speed without fatigue."))
    }

    public func hills(day: Int, reps: Int) -> PlanSession {
        session(day, "hills", "Hill repeats", StructuredWorkout(name: "\(reps) × 60 s uphill",
            blocks: [wu(), WorkoutBlock(reps, [WorkoutStep(.work, seconds: 60, target: StepTarget(effort: "strong uphill, tall posture, quick arms"), label: "Uphill"),
                                               WorkoutStep(.recovery, seconds: 90, target: StepTarget(effort: "jog or walk back down"), label: "Down")]), cd()],
            purpose: "Strength in disguise: hills build power and resilience with less pounding than speed on the flat."))
    }

    public func tempo(day: Int, minutes: Double) -> PlanSession {
        let m = (minutes / 5).rounded() * 5
        let blocks: [WorkoutBlock] = m >= 24
            ? [wu(), WorkoutBlock(Int(m / 10), [WorkoutStep(.work, seconds: 600, target: pace(p.threshold, effort: "comfortably hard"), label: "Tempo"),
                                                WorkoutStep(.recovery, seconds: 90, target: StepTarget(effort: "easy jog"), label: "Jog")]), cd()]
            : [wu(), WorkoutBlock(1, [WorkoutStep(.work, seconds: m * 60, target: pace(p.threshold, effort: "comfortably hard"), label: "Tempo")]), cd()]
        return session(day, "threshold", "Tempo", StructuredWorkout(name: "Tempo \(Int(m)) min",
            blocks: blocks, purpose: "Threshold pace: you could speak a few words, not sentences. It raises the speed you can hold for a long time."))
    }

    public func intervals(day: Int, step: Int) -> PlanSession {
        guard p.intervalsAllowed else { return tempo(day: day, minutes: 20) }
        let short = goal == .fiveK || goal == .tenK
        let meters = short ? 800.0 : 1000.0
        let reps = short ? min(8, 4 + step) : min(6, 3 + step)
        return session(day, "intervals", "Intervals", StructuredWorkout(name: "\(reps) × \(Int(meters)) m",
            blocks: [wu(), WorkoutBlock(reps, [WorkoutStep(.work, meters: meters, target: pace(p.interval, spread: 4, effort: "hard but even"), label: "Fast"),
                                               WorkoutStep(.recovery, seconds: short ? 120 : 150, target: StepTarget(effort: "easy jog"), label: "Jog")]), cd()],
            purpose: "VO₂ max work: hard repeats with full jog recoveries. Even pacing beats a fast first rep."))
    }

    /// Race pace (s/km): the runner's goal time when they set one, else today's prediction.
    func goalPace(_ d: Double) -> Double { options.goalTimeS.map { $0 / (d / 1000) } ?? p.race(d) }

    public func racePace(day: Int, step: Int) -> PlanSession {
        guard let d = goal.distanceM else { return tempo(day: day, minutes: 20) }
        let rp = goalPace(d)
        let (reps, meters): (Int, Double) = {
            switch goal {
            case .fiveK: return (min(6, 4 + step), 1000)
            case .tenK: return (min(5, 3 + step), 2000)
            case .half: return (3, min(5000, 3000 + 1000 * Double(step)))
            default: return (2, min(8000, 5000 + 1500 * Double(step)))
            }
        }()
        return session(day, "race_pace", "Race pace", StructuredWorkout(name: "\(reps) × \(fmt(meters / 1000)) km at \(goal.label) pace",
            blocks: [wu(), WorkoutBlock(reps, [WorkoutStep(.work, meters: meters, target: pace(rp, spread: 4, effort: "goal pace, smooth"), label: "Race pace"),
                                               WorkoutStep(.recovery, seconds: 120, target: StepTarget(effort: "easy jog"), label: "Jog")]), cd()],
            purpose: "Rehearse the race: the pace you will hold on the day, until it feels familiar."))
    }

    public func timeTrial(day: Int) -> PlanSession {
        session(day, "time_trial", "5K time trial", StructuredWorkout(name: "5K time trial",
            blocks: [wu(), WorkoutBlock(4, [WorkoutStep(.work, seconds: 20, target: StepTarget(effort: "stride"), label: "Stride"),
                                            WorkoutStep(.recovery, seconds: 40, label: "Walk")]),
                     WorkoutBlock(1, [WorkoutStep(.work, meters: 5000, target: StepTarget(effort: "your best even effort"), label: "Time trial")]), cd()],
            purpose: "A check-up, not a race: run 5 km as evenly as you can. Your time resets every pace in the plan."))
    }

    func sharpener(day: Int) -> PlanSession {
        session(day, "strides", "Easy + strides", StructuredWorkout(name: "Easy 4 km + 4 strides",
            blocks: [WorkoutBlock(1, [WorkoutStep(.steady, meters: 4000, target: easyTarget(), label: "Easy")]),
                     WorkoutBlock(4, [WorkoutStep(.work, seconds: 20, target: StepTarget(effort: "quick and relaxed"), label: "Stride"),
                                      WorkoutStep(.recovery, seconds: 60, label: "Walk")])],
            purpose: "Keep the legs awake while they rest up."))
    }

    func race(day: Int, meters: Double) -> PlanSession {
        let rp = goalPace(meters)
        return session(day, "race", "Race day: \(goal.label)", StructuredWorkout(name: goal.label,
            blocks: [WorkoutBlock(1, [WorkoutStep(.work, meters: meters, target: pace(rp, spread: 3, effort: "start a touch slower than this"), label: "Race")])],
            purpose: (options.goalTimeS != nil ? "Goal" : "Predicted") + " \(TrainingPaces.clock(rp * meters / 1000)). Start easier than feels right; the second half is where races are won."))
    }

    public func cross(day: Int, minutes: Double) -> PlanSession {
        PlanSession(day: day, title: "Cross-training", type: "cross", minutes: minutes.rounded(),
                    structure: "Bike, swim, elliptical or a brisk hike at an easy, Zone 2 effort: fitness for the heart without the pounding.",
                    hrCeilingBpm: easyTop)
    }

    public func rest(day: Int) -> PlanSession {
        PlanSession(day: day, title: "Rest", type: "rest", structure: "Rest is when the training turns into fitness. A walk is fine.")
    }

    /// A session the runner asked to leave out becomes the nearest thing they are happy with; nil
    /// when nothing hard is wanted that day (the easy runs then fill it).
    func substitute(_ s: PlanSession, day: Int, km: Double, step: Int) -> PlanSession? {
        var t = s
        var guardCount = 0
        while options.avoid.contains(t.type), guardCount < 6 {
            guardCount += 1
            switch t.type {
            case "hills": t = strides(day: day, km: max(4, km * 0.15))
            case "intervals": t = tempo(day: day, minutes: 20)
            case "race_pace": t = options.avoid.contains("threshold") ? strides(day: day, km: max(4, km * 0.15)) : tempo(day: day, minutes: 25)
            case "threshold": t = options.avoid.contains("hills") ? strides(day: day, km: max(4, km * 0.15)) : hills(day: day, reps: min(10, 6 + step))
            case "time_trial": t = tempo(day: day, minutes: 20)
            default: return nil                                   // strides left out: an easy day
            }
        }
        return options.avoid.contains(t.type) ? nil : t
    }

    /// The same session, cut to fit `minutes`.
    public func fit(_ s: PlanSession, minutes: Double) -> PlanSession {
        let slow = options.walkBreaks ? 1.08 : 1.0
        // Rounded down to the half kilometre, so the session fits rather than nearly fits.
        func km(_ mins: Double) -> Double { max(1.5, ((mins * 60 / (p.easy * slow)) * 2).rounded(.down) / 2) }
        let warmCool = 3.5 * p.easy / 60                               // the warm-up and cool-down, minutes
        let stridesTime = 8.0
        switch s.type {
        case "easy": return easy(day: s.day, km: km(minutes))
        case "long": return long(day: s.day, km: km(minutes))
        case "threshold" where minutes - warmCool >= 12:
            return tempo(day: s.day, minutes: ((minutes - warmCool - 2) / 5).rounded(.down) * 5)
        default:
            return minutes >= stridesTime + 18 ? strides(day: s.day, km: km(minutes - stridesTime)) : easy(day: s.day, km: km(minutes))
        }
    }

    /// Everything the runner could put on a day instead: shorter, longer, easier, another kind.
    public func alternatives(for s: PlanSession?, day: Int) -> [PlanSession] {
        var out: [PlanSession] = []
        let km = s?.km ?? 5
        if let s, ["easy", "long"].contains(s.type) {
            out.append(s.type == "easy" ? easy(day: day, km: km * 0.75) : long(day: day, km: km * 0.8))
            out.append(s.type == "easy" ? easy(day: day, km: km * 1.25) : long(day: day, km: min(goal.longRunCapKm, km * 1.15)))
        }
        out.append(easy(day: day, km: s?.type == "long" ? km * 0.6 : max(3, km * 0.8)))
        out.append(long(day: day, km: max(km, 8)))
        out.append(strides(day: day, km: 5))
        out.append(hills(day: day, reps: 8))
        out.append(tempo(day: day, minutes: 20))
        if p.intervalsAllowed { out.append(intervals(day: day, step: 1)) }
        if goal.distanceM != nil { out.append(racePace(day: day, step: 1)) }
        out.append(timeTrial(day: day))
        out.append(cross(day: day, minutes: 40))
        out.append(PlanSession(day: day, title: "Strength", type: "strength", minutes: 30,
                               structure: "Squats, lunges, calf raises, single-leg balance, planks: two or three rounds."))
        out.append(rest(day: day))
        // Not the same thing twice, and not what is already there.
        var seen = Set<String>()
        return out.filter { o in
            let key = o.displayName(miles: false)
            guard key != s?.displayName(miles: false), !seen.contains(key) else { return false }
            seen.insert(key); return true
        }
    }

    /// Readiness says go easier: the gentler version of today, with why. Nil when today stands.
    public func easier(_ s: PlanSession, band: ReadinessBand) -> (session: PlanSession, why: String)? {
        switch band {
        case .strained where s.isRun:
            return (cross(day: s.day, minutes: 25).with(title: "Easy walk or rest", type: "rest"),
                    "Readiness is strained: today is for recovering. Walk, or rest; the plan carries on tomorrow.")
        case .suppressed where s.isQuality:
            return (easy(day: s.day, km: max(3, (s.minutes ?? 40) * 60 / p.easy * 0.8)),
                    "Readiness is low: keep the time on your feet, drop the intensity. The hard session can wait.")
        case .suppressed where s.type == "long":
            return (long(day: s.day, km: max(5, (s.km ?? 10) * 0.75)), "Readiness is low: a shorter long run today.")
        default: return nil
        }
    }

    /// "Not feeling 100%": today's session, adjusted for the reason given. Nil means rest.
    public func adjust(_ s: PlanSession, for reason: DayAdjustment) -> PlanSession? {
        switch reason {
        case .shortOnTime(let minutes): return fit(s, minutes: minutes)
        case .tired: return easier(s, band: .suppressed)?.session ?? fit(s, minutes: max(20, (s.minutes ?? 40) * 0.7))
        case .ill: return nil
        case .hot:
            // Heat raises heart rate at any pace: run by heart rate only, a little shorter, no hard pace targets.
            var hot = s.isQuality ? easy(day: s.day, km: max(3, (s.km ?? 6) * 0.8)) : fit(s, minutes: max(20, (s.minutes ?? 40) * 0.85))
            if var w = hot.workout {
                for b in w.blocks.indices { for st in w.blocks[b].steps.indices where w.blocks[b].steps[st].kind != .recovery {
                    w.blocks[b].steps[st].target = StepTarget(hrLow: nil, hrHigh: easyTop, effort: "by heart rate: let the pace go")
                } }
                w.purpose = "Hot day: heart rate rises at any pace, so run by heart rate only, a little shorter, and drink before you are thirsty."
                hot.workout = w
                hot.structure = w.purpose
            }
            hot.hrCeilingBpm = easyTop
            return hot
        }
    }

    /// Holiday or travel: keep the habit, drop the training load. Two or three short easy runs.
    public func holiday(_ week: PlanWeek) -> [PlanSession] {
        let runs = week.sessions.filter(\.isRun).sorted { $0.day < $1.day }
        let keep = runs.enumerated().filter { $0.offset % 2 == 0 }.prefix(3).map(\.element)
        return keep.map { easy(day: $0.day, km: max(3, 30 * 60 / p.easy)) }
    }

    private func fmt(_ km: Double) -> String { km == km.rounded() ? String(Int(km)) : String(format: "%.1f", km) }
}

public enum DayAdjustment: Equatable, Sendable {
    case shortOnTime(minutes: Double)
    case tired
    case ill
    case hot
}

extension PlanSession {
    func with(title: String, type: String) -> PlanSession {
        var s = self; s.title = title; s.type = type; s.workout = nil; return s
    }
}
