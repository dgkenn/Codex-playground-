// The ladder and the rules for moving along it: a port of marathon/tools/progression.js
// (judgeHrSession, hasHeadroom, stepLadder, talkTestOffset) and the plan's run/walk ladder
// (engine/marathon_engine/app_plan.py run_walk_ladder, plus the web app's two bridge steps).
// The JS carries the full reasoning and evidence behind every number; this keeps the rules.
//
// What is not ported, because the phone does not have the inputs: hill blocks set aside (the watch
// has no terrain verdict yet), the recovery-time baseline, morning readiness and the pain log. With
// no evidence against, the web app's light is green; here a "hard" talk test or an effort of 9+ in
// the last week makes it amber.

import Foundation

public struct Rung: Codable, Equatable, Sendable {
    public let reps: Int
    public let runMin: Double
    public let walkMin: Double

    public init(reps: Int, runMin: Double, walkMin: Double) {
        self.reps = reps
        self.runMin = runMin
        self.walkMin = walkMin
    }

    public var totalRunMin: Double { runMin * Double(reps) }
    public var label: String {
        reps == 1 && walkMin == 0 ? "\(RunPlan.minutesText(runMin)) min continuous"
                                  : "\(reps) × \(RunPlan.minutesText(runMin)) min"
    }
}

public enum Ladder {
    public static let rungs: [Rung] = [
        Rung(reps: 8, runMin: 1, walkMin: 2), Rung(reps: 7, runMin: 2, walkMin: 2), Rung(reps: 6, runMin: 3, walkMin: 2),
        Rung(reps: 5, runMin: 4, walkMin: 2), Rung(reps: 4, runMin: 5, walkMin: 2), Rung(reps: 4, runMin: 6, walkMin: 1.5),
        Rung(reps: 3, runMin: 8, walkMin: 1.5), Rung(reps: 3, runMin: 10, walkMin: 1.5), Rung(reps: 2, runMin: 15, walkMin: 1),
        Rung(reps: 1, runMin: 30, walkMin: 0),
        // The bridge from the plan's thirty minutes to the 5K goal (coach-template.html BRIDGE_RUNGS).
        Rung(reps: 1, runMin: 35, walkMin: 0), Rung(reps: 1, runMin: 40, walkMin: 0),
    ]

    /// The rung a plan describes, by what it is (blocks and minutes), not by position.
    public static func index(of plan: RunPlan) -> Int? {
        rungs.firstIndex { $0.reps == plan.reps && $0.runMin == plan.runMin }
    }
}

public enum Verdict: String, Codable, Sendable {
    case advance, `repeat`, easeBack = "ease_back"
}

public struct Judgement: Codable, Equatable, Sendable {
    public let verdict: Verdict
    public let reason: String
    public let next: String
}

/// The talk test answer after a session whose heart rate ended blocks: could you still talk then?
public enum TalkAnswer: String, Codable, CaseIterable, Sendable {
    case easy, just, hard
    public var stepBpm: Double { self == .easy ? 3 : self == .just ? 0 : -5 }
}

public enum Progression {
    public static let hrDoneFraction = 0.85
    public static let hrDoseFraction = 0.95
    public static let abandonedFraction = 0.6
    public static let skipMarginBpm = 10.0
    public static let skipEveryDays = 7.0
    public static let spikeMax = 1.3
    public static let talkLimitBpm = 10.0
    public static let talkUpLimitBpm = 5.0

    /// progression.js judgeHrSession, for a watch session's block summary.
    public static func judge(_ s: SessionHrBlocks?) -> Judgement? {
        guard let s, s.governedBy == "hr", let planned = s.blocksPlanned, planned > 0 else { return nil }
        let full = s.blocksFull, started = s.runBlocks, cut = s.blocksCut
        let fraction = Double(full) / Double(planned)
        let of = "\(full) of \(planned) blocks ran their full length" + (cut > 0 ? " (\(cut) cut short by the heart-rate ceiling)" : "")
        if s.endedBy == "stall" && Double(started) < Double(planned) * abandonedFraction {
            return Judgement(verdict: .easeBack, reason: "The body stopped clearing the load after \(started) of \(planned) blocks: two walks in a row never came back down to the floor.",
                             next: "Repeat this session one rung easier.")
        }
        if s.endedBy == "stall" {
            return Judgement(verdict: .repeat, reason: "\(of), and then two walks in a row never came back down to the floor.",
                             next: "Repeat this rung. The body ended the running; let it get comfortable here first.")
        }
        if fraction >= hrDoneFraction {
            return Judgement(verdict: .advance, reason: "\(of). Done as prescribed, so the next one can ask for more.",
                             next: "Move up a rung: longer run blocks.")
        }
        if let target = s.runningTargetS, target > 0, Double(s.runningS) / Double(target) >= hrDoseFraction {
            return Judgement(verdict: .advance, reason: "\(of), and the extra blocks made up the rest: \(s.runningS / 60) of the \(target / 60) min of running done.",
                             next: "Move up a rung: longer run blocks.")
        }
        return Judgement(verdict: .repeat, reason: "\(of). A block the heart rate cuts is the heart saying today was enough, not a miss, but the rung is not comfortable yet.",
                         next: "Repeat this same rung before moving up.")
    }

    /// progression.js hasHeadroom: every block full, none cut, in-block peak 10+ under the ceiling.
    public static func hasHeadroom(_ s: SessionHrBlocks?) -> Bool {
        guard let s, s.governedBy == "hr", s.ceilingBpm > 0, let planned = s.blocksPlanned, planned > 0 else { return false }
        guard s.blocksFull >= planned, s.blocksCut == 0, let peak = s.peakRunHr else { return false }
        return Double(peak) <= Double(s.ceilingBpm) - skipMarginBpm
    }

    /// progression.js talkTestOffset: the ceiling moves by the athlete's answers, bounded.
    public static func talkOffset(_ answers: [TalkAnswer]) -> Double {
        var off = 0.0
        for a in answers { off = max(-talkLimitBpm, min(talkLimitBpm, off + a.stepBpm)) }
        return min(off, talkUpLimitBpm)
    }
}

/// Where the athlete is on the ladder, and the history the step rules need.
public struct LadderState: Codable, Equatable, Sendable {
    public var rung: Int
    public var qualifying: Int = 0
    public var changedAt: Date?
    public var loadSteps: [Date] = []
    public var skips: [Date] = []

    public init(rung: Int, qualifying: Int = 0, changedAt: Date? = nil) {
        self.rung = rung
        self.qualifying = qualifying
        self.changedAt = changedAt
    }
}

public enum Light: String, Codable, Sendable { case green, amber, red }

public struct Step: Equatable, Sendable {
    public let state: LadderState
    public let moved: Bool
    public let from: Int
    public let to: Int
    public let skipped: Bool
    public let why: String
}

extension Progression {
    struct Track { let qualifying: Int; let minDays: Double; let loadMinDays: Double; let loadStepsPerWeek: Int }
    static func track(_ light: Light) -> Track {
        light == .green ? Track(qualifying: 1, minDays: 2, loadMinDays: 3, loadStepsPerWeek: 2)
                        : Track(qualifying: 2, minDays: 6, loadMinDays: 6, loadStepsPerWeek: 1)
    }

    /// progression.js stepLadder (without the pain hold and catch-up inputs).
    /// `longestRecentS`: the most running in one session in the last 30 days.
    public static func step(_ state: LadderState, verdict: Verdict, light: Light, headroom: Bool,
                            longestRecentS: Double?, now: Date = Date()) -> Step {
        let n = Ladder.rungs.count
        let from = max(0, min(state.rung, n - 1))
        var base = state
        base.rung = from
        let days = state.changedAt.map { now.timeIntervalSince($0) / 86_400 } ?? .infinity

        switch verdict {
        case .easeBack:
            let to = max(0, from - 1)
            var s = base
            s.rung = to; s.qualifying = 0
            if to != from { s.changedAt = now }
            return Step(state: s, moved: to != from, from: from, to: to, skipped: false, why: "stepping back one rung")
        case .repeat:
            var s = base
            s.qualifying = 0
            return Step(state: s, moved: false, from: from, to: from, skipped: false,
                        why: "repeat this rung; good runs move it up")
        case .advance:
            break
        }
        let qualifying = base.qualifying + 1
        var held = base
        held.qualifying = qualifying
        if from >= n - 1 {
            return Step(state: held, moved: false, from: from, to: from, skipped: false, why: "top of the ladder")
        }
        if light == .red {
            return Step(state: held, moved: false, from: from, to: from, skipped: false, why: "holding: the body says not now")
        }
        let tr = track(light)
        if qualifying < tr.qualifying {
            return Step(state: held, moved: false, from: from, to: from, skipped: false,
                        why: "\(qualifying) of \(tr.qualifying) good runs on this rung")
        }
        func gate(_ to: Int) -> (isLoad: Bool, hold: String?) {
            let isLoad = Ladder.rungs[to].totalRunMin > Ladder.rungs[from].totalRunMin
            let need = isLoad ? tr.loadMinDays : tr.minDays
            if days < need {
                return (isLoad, "earned, but the last step up was \(Int(days)) day\(Int(days) == 1 ? "" : "s") ago")
            }
            if isLoad {
                let week = base.loadSteps.filter { now.timeIntervalSince($0) < 7 * 86_400 }
                if week.count >= tr.loadStepsPerWeek {
                    return (isLoad, "earned, but \(week.count) step\(week.count == 1 ? "" : "s") that added running already this week")
                }
                if let longest = longestRecentS, longest > 0, Ladder.rungs[to].totalRunMin * 60 > spikeMax * longest {
                    return (isLoad, "the next step is \(Int(Ladder.rungs[to].totalRunMin)) min of running and your longest session in 30 days is \(Int(longest / 60)); run this step's full time first")
                }
            }
            return (isLoad, nil)
        }
        func move(_ to: Int, _ isLoad: Bool, _ skipped: Bool) -> Step {
            var s = base
            s.rung = to; s.qualifying = 0; s.changedAt = now
            if isLoad { s.loadSteps = Array((s.loadSteps + [now]).suffix(10)) }
            if skipped { s.skips = Array((s.skips + [now]).suffix(5)) }
            return Step(state: s, moved: true, from: from, to: to, skipped: skipped,
                        why: skipped ? "every block ran full with heart rate well under the ceiling: skipping a step"
                                     : "\(qualifying) good run\(qualifying == 1 ? "" : "s") in a row on this rung")
        }
        let recentSkip = base.skips.contains { now.timeIntervalSince($0) < skipEveryDays * 86_400 }
        if headroom && light == .green && from + 2 <= n - 1 && !recentSkip {
            let g2 = gate(from + 2)
            if g2.hold == nil { return move(from + 2, g2.isLoad, true) }
        }
        let g = gate(from + 1)
        if let why = g.hold { return Step(state: held, moved: false, from: from, to: from, skipped: false, why: why) }
        return move(from + 1, g.isLoad, false)
    }
}
