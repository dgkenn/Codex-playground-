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

    public init(goal: RaceGoal, raceDate: Date? = nil, startDate: Date, continuousMinutes: Double, recentRace: RecentRace? = nil,
                weeklyKm: Double? = nil, runDays: [Int], longRunDay: Int, strengthDays: [Int] = [], style: PlanStyle = .heartRate,
                ambition: PlanAmbition = .balanced, age: Double, restingHr: Double, maxHr: Double? = nil) {
        self.goal = goal; self.raceDate = raceDate; self.startDate = startDate; self.continuousMinutes = continuousMinutes
        self.recentRace = recentRace; self.weeklyKm = weeklyKm; self.runDays = runDays; self.longRunDay = longRunDay
        self.strengthDays = strengthDays; self.style = style; self.ambition = ambition; self.age = age
        self.restingHr = restingHr; self.maxHr = maxHr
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

public enum PlanBuilder {
    /// A new runner with no race to go on: about a 33-minute 5K (paces are refined by the first time trial).
    public static let defaultVdot = 30.0

    public static func build(_ r: PlanRequest, calendar: Calendar = .mondayFirst, now: Date = Date()) -> TrainingPlan {
        var warnings: [String] = []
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
        var mainWeeks = r.goal.defaultWeeks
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
        let taper = r.goal.taperWeeks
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
        let peakLong = r.goal == .startRunning ? 30 * 60 / paces.easy : min(r.goal.longRunCapKm, peak * longShareMax)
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
                } else if mainIndex % 4 == 0 {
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
                let firstTrial = r.recentRace == nil && r.goal != .startRunning && ph.id == "base" && i == min(1, ph.n - 1)
                let endTrial = ph.id == "build" && i == ph.n - 1 && !isRaceWeek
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
        let w = Workouts(p: p, z: z, style: r.style, goal: r.goal)
        let long = r.longRunDay
        var out: [PlanSession] = []
        var used = 0.0

        // The race itself, on its day of race week.
        if raceWeek, let d = r.goal.distanceM {
            out.append(w.race(day: long, meters: d))
            used += d / 1000
        }

        // Hard days.
        let qCount: Int = {
            if r.goal == .startRunning { return phase == "base" && i > 0 ? 1 : 0 }
            switch phase {
            case "base": return 1                                  // strides or hills: gentle quality
            case "build", "peak": return runDays.count >= 4 && !cutback ? 2 : 1
            default: return 1
            }
        }()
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
            out.append(s)
            used += s.km ?? 0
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
        return out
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
struct Workouts {
    let p: TrainingPaces
    let z: HrZones
    let style: PlanStyle
    let goal: RaceGoal

    private func easyTarget() -> StepTarget {
        style == .heartRate ? StepTarget(paceFast: nil, paceSlow: nil, hrLow: z.zone(2).lo, hrHigh: z.zoneTwoTop, effort: "conversational")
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
                           structure: wk.purpose, workout: wk, hrCeilingBpm: style == .heartRate && ["easy", "long"].contains(type) ? z.zoneTwoTop : nil)
    }

    func easy(day: Int, km: Double) -> PlanSession {
        let k = (km * 2).rounded() / 2
        return session(day, "easy", "Easy run", StructuredWorkout(name: "Easy \(fmt(k)) km",
            blocks: [WorkoutBlock(1, [WorkoutStep(.steady, meters: k * 1000, target: easyTarget(), label: "Easy")])],
            purpose: "Zone 2: easy enough to talk in full sentences. Most of your running lives here; it builds the heart, the legs and the habit."))
    }

    func long(day: Int, km: Double, finishAtMarathonPace: Bool) -> PlanSession {
        if finishAtMarathonPace, km >= 16 {
            let mp = p.race(42195)
            return session(day, "long", "Long run", StructuredWorkout(name: "Long \(fmt(km)) km, marathon-pace finish",
                blocks: [WorkoutBlock(1, [WorkoutStep(.steady, meters: (km - 6) * 1000, target: easyTarget(), label: "Easy")]),
                         WorkoutBlock(1, [WorkoutStep(.work, meters: 6000, target: pace(mp, spread: 5), label: "Marathon pace")])],
                purpose: "The long run with its last 6 km at goal pace: practise the pace, the fuelling and the focus on tired legs."))
        }
        return session(day, "long", "Long run", StructuredWorkout(name: "Long \(fmt(km)) km",
            blocks: [WorkoutBlock(1, [WorkoutStep(.steady, meters: km * 1000, target: easyTarget(), label: "Long and easy")])],
            purpose: "The week's most important run: time on your feet at an easy effort. Slower than you think, and take water if it is over an hour."))
    }

    func strides(day: Int, km: Double) -> PlanSession {
        let k = max(3, (km * 2).rounded() / 2)
        return session(day, "strides", "Easy + strides", StructuredWorkout(name: "Easy \(fmt(k)) km + 6 strides",
            blocks: [WorkoutBlock(1, [WorkoutStep(.steady, meters: k * 1000, target: easyTarget(), label: "Easy")]),
                     WorkoutBlock(6, [WorkoutStep(.work, seconds: 20, target: StepTarget(paceFast: nil, paceSlow: nil, effort: "fast and relaxed, not a sprint"), label: "Stride"),
                                      WorkoutStep(.recovery, seconds: 60, target: StepTarget(effort: "walk or jog"), label: "Recover")])],
            purpose: "Short, quick, relaxed bursts after an easy run: they teach good form and speed without fatigue."))
    }

    func hills(day: Int, reps: Int) -> PlanSession {
        session(day, "hills", "Hill repeats", StructuredWorkout(name: "\(reps) × 60 s uphill",
            blocks: [wu(), WorkoutBlock(reps, [WorkoutStep(.work, seconds: 60, target: StepTarget(effort: "strong uphill, tall posture, quick arms"), label: "Uphill"),
                                               WorkoutStep(.recovery, seconds: 90, target: StepTarget(effort: "jog or walk back down"), label: "Down")]), cd()],
            purpose: "Strength in disguise: hills build power and resilience with less pounding than speed on the flat."))
    }

    func tempo(day: Int, minutes: Double) -> PlanSession {
        let m = (minutes / 5).rounded() * 5
        let blocks: [WorkoutBlock] = m >= 24
            ? [wu(), WorkoutBlock(Int(m / 10), [WorkoutStep(.work, seconds: 600, target: pace(p.threshold, effort: "comfortably hard"), label: "Tempo"),
                                                WorkoutStep(.recovery, seconds: 90, target: StepTarget(effort: "easy jog"), label: "Jog")]), cd()]
            : [wu(), WorkoutBlock(1, [WorkoutStep(.work, seconds: m * 60, target: pace(p.threshold, effort: "comfortably hard"), label: "Tempo")]), cd()]
        return session(day, "threshold", "Tempo", StructuredWorkout(name: "Tempo \(Int(m)) min",
            blocks: blocks, purpose: "Threshold pace: you could speak a few words, not sentences. It raises the speed you can hold for a long time."))
    }

    func intervals(day: Int, step: Int) -> PlanSession {
        guard p.intervalsAllowed else { return tempo(day: day, minutes: 20) }
        let short = goal == .fiveK || goal == .tenK
        let meters = short ? 800.0 : 1000.0
        let reps = short ? min(8, 4 + step) : min(6, 3 + step)
        return session(day, "intervals", "Intervals", StructuredWorkout(name: "\(reps) × \(Int(meters)) m",
            blocks: [wu(), WorkoutBlock(reps, [WorkoutStep(.work, meters: meters, target: pace(p.interval, spread: 4, effort: "hard but even"), label: "Fast"),
                                               WorkoutStep(.recovery, seconds: short ? 120 : 150, target: StepTarget(effort: "easy jog"), label: "Jog")]), cd()],
            purpose: "VO₂ max work: hard repeats with full jog recoveries. Even pacing beats a fast first rep."))
    }

    func racePace(day: Int, step: Int) -> PlanSession {
        guard let d = goal.distanceM else { return tempo(day: day, minutes: 20) }
        let rp = p.race(d)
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

    func timeTrial(day: Int) -> PlanSession {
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
        let rp = p.race(meters)
        return session(day, "race", "Race day: \(goal.label)", StructuredWorkout(name: goal.label,
            blocks: [WorkoutBlock(1, [WorkoutStep(.work, meters: meters, target: pace(rp, spread: 3, effort: "start a touch slower than this"), label: "Race")])],
            purpose: "Predicted \(TrainingPaces.clock(rp * meters / 1000)). Start easier than feels right; the second half is where races are won."))
    }

    private func fmt(_ km: Double) -> String { km == km.rounded() ? String(Int(km)) : String(format: "%.1f", km) }
}
