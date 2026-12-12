// The training plan the engine generated (engine/marathon_engine/app_plan.py, embedded in the web
// app as PLAN; bundled in the iPhone app as plan.json): phases of weeks of daily sessions, day 0 =
// Monday. Run/walk days run the athlete's ladder step, not the week's text -- the ladder moves on
// evidence, the text was written in advance (as the web app's effectiveRunWalk).

import Foundation

public struct PlanSession: Codable, Equatable, Sendable {
    public var day: Int
    public var title: String
    public var type: String
    public var minutes: Double?
    public var km: Double?
    public var structure: String?
    public var coachable: Bool?
    public var hrCeilingBpm: Double?
    public var hrFloorBpm: Double?
    /// The steps, with targets (generated plans).
    public var workout: StructuredWorkout?

    enum CodingKeys: String, CodingKey {
        case day, title, type, minutes, km, structure, coachable, workout
        case hrCeilingBpm = "hr_ceiling_bpm", hrFloorBpm = "hr_floor_bpm"
    }

    public init(day: Int, title: String, type: String, minutes: Double? = nil, km: Double? = nil, structure: String? = nil,
                workout: StructuredWorkout? = nil, hrCeilingBpm: Double? = nil) {
        self.day = day; self.title = title; self.type = type; self.minutes = minutes; self.km = km
        self.structure = structure; self.workout = workout; self.hrCeilingBpm = hrCeilingBpm
        coachable = type == "run_walk"; hrFloorBpm = nil
    }

    /// Runs on the watch: the run/walk ladder sessions (others are planned here, run as you like).
    public var isRunWalk: Bool { type == "run_walk" }
    public var isRun: Bool {
        ["run_walk", "easy", "long", "strides", "hills", "threshold", "intervals", "race_pace", "time_trial", "race"].contains(type)
    }
    /// Harder than easy: the sessions that need fresh legs.
    public var isQuality: Bool { ["hills", "threshold", "intervals", "race_pace", "time_trial", "race"].contains(type) }

    public var symbol: String {
        switch type {
        case "run_walk": return "figure.run"
        case "easy", "long": return "figure.run.circle"
        case "strides", "threshold", "intervals", "race_pace": return "hare"
        case "hills": return "mountain.2"
        case "time_trial", "race": return "stopwatch"
        case "strength": return "dumbbell"
        default: return "bed.double"
        }
    }

    public var shortName: String {
        switch type {
        case "run_walk": return "run/walk"
        case "strength": return "lift"
        case "time_trial": return "trial"
        case "race_pace": return "race pace"
        case "threshold": return "tempo"
        default: return type
        }
    }
}

public struct PlanWeek: Codable, Equatable, Sendable {
    public var week: Int?
    public var cutback: Bool?
    public var focus: String?
    public var notes: [String]?
    public var sessions: [PlanSession]
    /// Planned running, km (generated plans).
    public var km: Double?

    public init(week: Int, cutback: Bool, focus: String, notes: [String] = [], sessions: [PlanSession], km: Double? = nil) {
        self.week = week; self.cutback = cutback; self.focus = focus; self.notes = notes; self.sessions = sessions; self.km = km
    }
}

public struct PlanPhase: Codable, Equatable, Sendable {
    public var phase: String
    public var label: String
    public var gateNote: String?
    public var weeks: [PlanWeek]

    enum CodingKeys: String, CodingKey { case phase, label, weeks, gateNote = "gate_note" }

    public init(phase: String, label: String, gateNote: String?, weeks: [PlanWeek]) {
        self.phase = phase; self.label = label; self.gateNote = gateNote; self.weeks = weeks
    }
}

public struct TrainingPlan: Codable, Equatable, Sendable {
    public var phases: [PlanPhase]
    public var runDays: [Int]?
    public var strengthDays: [Int]?
    /// What the plan was built from, and when it starts (generated plans; nil for the engine's).
    public var meta: PlanMeta?

    enum CodingKeys: String, CodingKey { case phases, runDays = "run_days", strengthDays = "strength_days", meta }

    public init(phases: [PlanPhase], runDays: [Int], strengthDays: [Int], meta: PlanMeta?) {
        self.phases = phases; self.runDays = runDays; self.strengthDays = strengthDays; self.meta = meta
    }

    public static func decode(_ data: Data) throws -> TrainingPlan { try JSONDecoder.plan.decode(TrainingPlan.self, from: data) }
    public func encoded() -> Data { (try? JSONEncoder.plan.encode(self)) ?? Data() }

    public var totalWeeks: Int { phases.reduce(0) { $0 + $1.weeks.count } }

    /// The phase and week (1-based) a date falls in, for a plan with a start date.
    public func position(on date: Date, calendar: Calendar = .current) -> (phase: String, week: Int)? {
        guard let start = meta?.startDate, !phases.isEmpty else { return nil }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: start), to: calendar.startOfDay(for: date)).day ?? 0
        var idx = max(0, min(totalWeeks - 1, days >= 0 ? days / 7 : 0))
        for p in phases {
            if idx < p.weeks.count { return (p.phase, idx + 1) }
            idx -= p.weeks.count
        }
        return nil
    }

    /// The Monday a week starts on.
    public func weekStart(_ phaseId: String, _ week: Int, calendar: Calendar = .current) -> Date? {
        guard let start = meta?.startDate else { return nil }
        var idx = 0
        for p in phases {
            if p.phase == phaseId { idx += week - 1; break }
            idx += p.weeks.count
        }
        return calendar.date(byAdding: .day, value: 7 * idx, to: calendar.startOfDay(for: start))
    }

    /// Put a session on a day of a week (replacing what was there); a "rest" session clears the day.
    public mutating func replace(phase phaseId: String, week: Int, day: Int, with session: PlanSession?) {
        guard let pi = phases.firstIndex(where: { $0.phase == phaseId }), week >= 1, week <= phases[pi].weeks.count else { return }
        var w = phases[pi].weeks[week - 1]
        w.sessions.removeAll { $0.day == day }
        if var s = session, s.type != "rest" { s.day = day; w.sessions.append(s) }
        w.sessions.sort { $0.day < $1.day }
        w.km = (w.sessions.filter(\.isRun).reduce(0) { $0 + ($1.km ?? 0) } * 10).rounded() / 10
        phases[pi].weeks[week - 1] = w
    }

    /// Move a session to another day of the same week; whatever was there takes its old day.
    public mutating func move(phase phaseId: String, week: Int, from: Int, to: Int) {
        guard let pi = phases.firstIndex(where: { $0.phase == phaseId }), week >= 1, week <= phases[pi].weeks.count,
              from != to, (0...6).contains(to) else { return }
        var w = phases[pi].weeks[week - 1]
        for i in w.sessions.indices {
            if w.sessions[i].day == from { w.sessions[i].day = to } else if w.sessions[i].day == to { w.sessions[i].day = from }
        }
        w.sessions.sort { $0.day < $1.day }
        phases[pi].weeks[week - 1] = w
    }

    public func phase(_ id: String) -> PlanPhase? { phases.first { $0.phase == id } }

    /// The week (1-based) of a phase, clamped to the phase's length.
    public func week(_ phaseId: String, _ n: Int) -> PlanWeek? {
        guard let p = phase(phaseId), !p.weeks.isEmpty else { return nil }
        return p.weeks[max(0, min(n - 1, p.weeks.count - 1))]
    }

    /// Monday = 0 ... Sunday = 6, in the given calendar.
    public static func dayIndex(_ date: Date, calendar: Calendar = .current) -> Int {
        (calendar.component(.weekday, from: date) + 5) % 7
    }
}

/// Where the athlete is in the plan, and what has been marked done.
public struct PlanPosition: Codable, Equatable, Sendable {
    public var phase: String = "foundation"
    public var week: Int = 1
    /// "phase|week|day" keys.
    public var done: [String] = []
    /// "phase|week|day" keys the athlete chose to skip.
    public var skipped: [String]?
    public init() {}

    public static func key(_ phase: String, _ week: Int, _ day: Int) -> String { "\(phase)|\(week)|\(day)" }
}

/// When the goal (30 minutes continuous, step 10) can happen at the ladder's two speeds.
public enum GoalEstimate {
    public static let goalRung = 9
    /// Fast track: a step needs one good run and 2-3 days; three runs a week makes that about every
    /// 2.5 days. Steady track: two good runs in a row and six days -- a step a week.
    public static func dates(fromRung rung: Int, now: Date = Date()) -> (fast: Date, steady: Date)? {
        let left = goalRung - rung
        guard left > 0 else { return nil }
        return (now.addingTimeInterval(Double(left) * 2.5 * 86_400), now.addingTimeInterval(Double(left) * 7 * 86_400))
    }
}

extension JSONDecoder {
    static var plan: JSONDecoder { JSONDecoder() }
}

extension JSONEncoder {
    static var plan: JSONEncoder { let e = JSONEncoder(); e.outputFormatting = [.sortedKeys]; return e }
}
