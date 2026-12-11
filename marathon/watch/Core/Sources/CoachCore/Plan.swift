// The training plan the engine generated (engine/marathon_engine/app_plan.py, embedded in the web
// app as PLAN; bundled in the iPhone app as plan.json): phases of weeks of daily sessions, day 0 =
// Monday. Run/walk days run the athlete's ladder step, not the week's text -- the ladder moves on
// evidence, the text was written in advance (as the web app's effectiveRunWalk).

import Foundation

public struct PlanSession: Codable, Equatable, Sendable {
    public let day: Int
    public let title: String
    public let type: String
    public let minutes: Double?
    public let km: Double?
    public let structure: String?
    public let coachable: Bool?
    public let hrCeilingBpm: Double?
    public let hrFloorBpm: Double?

    enum CodingKeys: String, CodingKey {
        case day, title, type, minutes, km, structure, coachable
        case hrCeilingBpm = "hr_ceiling_bpm", hrFloorBpm = "hr_floor_bpm"
    }

    /// Runs on the watch: the run/walk ladder sessions (others are planned here, run as you like).
    public var isRunWalk: Bool { type == "run_walk" }
    public var isRun: Bool { ["run_walk", "easy", "long", "strides", "threshold", "time_trial", "race"].contains(type) }

    public var symbol: String {
        switch type {
        case "run_walk": return "figure.run"
        case "easy", "long": return "figure.run.circle"
        case "strides", "threshold": return "hare"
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
        default: return type
        }
    }
}

public struct PlanWeek: Codable, Equatable, Sendable {
    public let week: Int?
    public let cutback: Bool?
    public let focus: String?
    public let notes: [String]?
    public let sessions: [PlanSession]
}

public struct PlanPhase: Codable, Equatable, Sendable {
    public let phase: String
    public let label: String
    public let gateNote: String?
    public let weeks: [PlanWeek]

    enum CodingKeys: String, CodingKey { case phase, label, weeks, gateNote = "gate_note" }
}

public struct TrainingPlan: Codable, Equatable, Sendable {
    public let phases: [PlanPhase]
    public let runDays: [Int]?
    public let strengthDays: [Int]?

    enum CodingKeys: String, CodingKey { case phases, runDays = "run_days", strengthDays = "strength_days" }

    public static func decode(_ data: Data) throws -> TrainingPlan { try JSONDecoder().decode(TrainingPlan.self, from: data) }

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
