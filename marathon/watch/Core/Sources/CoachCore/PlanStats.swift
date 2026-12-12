// The shape of the plan and of the running: weekly volume across the whole plan, and how much of
// it is easy. Most good training is about 80% easy and 20% hard by time; the planned split comes from
// session types (a quality session counts half its time as hard, for its warm-up and recoveries), the
// actual split from heart-rate zones (Zone 2 and below easy, Zone 3 and up hard).

import Foundation

public struct PlanWeekStat: Equatable, Sendable, Identifiable {
    public var id: Int { index }
    public let index: Int
    public let phase: String
    public let km: Double
    public let easyMin: Double
    public let hardMin: Double
    public let cutback: Bool
}

public enum PlanStats {
    static func minutes(_ s: PlanSession) -> Double {
        if let m = s.minutes { return m }
        if let k = s.km { return k * 6.5 }
        return 0
    }

    public static func weeks(_ plan: TrainingPlan) -> [PlanWeekStat] {
        var out: [PlanWeekStat] = [], i = 0
        for ph in plan.phases {
            for w in ph.weeks {
                i += 1
                var easy = 0.0, hard = 0.0
                for s in w.sessions where s.isRun {
                    let m = minutes(s)
                    if s.isQuality { hard += m * 0.5; easy += m * 0.5 } else { easy += m }
                }
                let km = w.km ?? w.sessions.compactMap(\.km).reduce(0, +)
                out.append(PlanWeekStat(index: i, phase: ph.label, km: km, easyMin: easy, hardMin: hard, cutback: w.cutback == true))
            }
        }
        return out
    }

    /// Share of planned running time that is easy, percent.
    public static func plannedEasyPct(_ plan: TrainingPlan) -> Int? {
        let w = weeks(plan)
        let e = w.reduce(0) { $0 + $1.easyMin }, h = w.reduce(0) { $0 + $1.hardMin }
        return e + h > 0 ? Int((e / (e + h) * 100).rounded()) : nil
    }

    /// Share of actual running time in Zone 2 or below over the last `days`, percent.
    public static func actualEasyPct(_ metrics: [RunMetrics], days: Double = 28, now: Date = Date()) -> Int? {
        let recent = metrics.filter { $0.date >= now.addingTimeInterval(-days * 86_400) }
        let easy = recent.reduce(0) { $0 + $1.zoneS[0] + $1.zoneS[1] + $1.zoneS[2] }
        let all = recent.reduce(0) { $0 + $1.zoneS.reduce(0, +) }
        return all > 0 ? Int((Double(easy) / Double(all) * 100).rounded()) : nil
    }
}
