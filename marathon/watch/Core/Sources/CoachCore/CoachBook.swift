// The coach's memory on the iPhone: where the athlete is on the ladder, the ceiling and floor, the
// talk-test answers that move the ceiling, and what each run decided. Each finished watch run is
// judged once (progression rules in Ladder.swift) and may move the rung; the plan the watch runs next
// is read from here.

import Foundation

public struct CoachProfile: Codable, Equatable, Sendable {
    /// The ceiling the athlete chose (165 since 24 October); talk-test answers after `ceilingSetAt` move it.
    public var ceilingBaseBpm: Double = 165
    public var ceilingSetAt: Date = Date(timeIntervalSince1970: 1_761_332_400)   // 2026-10-24T19:00Z, as the web app
    /// Walks end here (heart-rate-reserve floor for resting 67, as the web app computes it).
    public var floorBpm: Double = 133
    public var warmupMin: Double = 5
    public init() {}
}

public struct TalkEntry: Codable, Equatable, Sendable {
    public let answer: TalkAnswer
    public let at: Date
}

/// What one run decided.
public struct CoachRecord: Codable, Equatable, Sendable {
    public let startedAt: String
    public let at: Date
    public let rungLabel: String
    public let verdict: Verdict
    public let reason: String
    public let stepWhy: String
    public let from: Int
    public let to: Int
    public let skipped: Bool
    public let runningS: Int
    public let peakRunHr: Int?
    public let rpe: Int?
    public let talk: TalkAnswer?
}

public struct CoachBookState: Codable, Equatable, Sendable {
    /// 4 x 5 min: where the web app's ladder stood after the 9 December run.
    public var ladder = LadderState(rung: 4)
    public var profile = CoachProfile()
    public var talk: [TalkEntry] = []
    public var records: [CoachRecord] = []
    public init() {}
}

public final class CoachBook {
    public private(set) var state: CoachBookState

    public init(state: CoachBookState = CoachBookState()) { self.state = state }

    public var rung: Rung { Ladder.rungs[max(0, min(state.ladder.rung, Ladder.rungs.count - 1))] }

    /// The athlete's ceiling moved by talk-test answers given since it was set, bounded.
    public var ceilingBpm: Double {
        let answers = state.talk.filter { $0.at > state.profile.ceilingSetAt }.map(\.answer)
        return state.profile.ceilingBaseBpm + Progression.talkOffset(answers)
    }

    /// The session the watch runs next.
    public var plan: RunPlan {
        let r = rung
        return RunPlan(ceilingBpm: ceilingBpm, floorBpm: state.profile.floorBpm, runMin: r.runMin, reps: r.reps,
                       walkMin: max(r.walkMin, 0.5), warmupMin: state.profile.warmupMin).clamped()
    }

    /// Green unless something said wait this week: a "hard" talk test, or a run rated 9 or 10.
    public func light(now: Date = Date()) -> Light {
        let week = now.addingTimeInterval(-7 * 86_400)
        if state.talk.contains(where: { $0.at > week && $0.answer == .hard }) { return .amber }
        if state.records.contains(where: { $0.at > week && ($0.rpe ?? 0) >= 9 }) { return .amber }
        return .green
    }

    public func longestRecentRunningS(now: Date = Date()) -> Double? {
        let since = now.addingTimeInterval(-30 * 86_400)
        let xs = state.records.filter { $0.at > since }.map { Double($0.runningS) }
        return xs.max()
    }

    /// Judge a finished run once and move along the ladder. Nil if already judged, or not evidence
    /// (no heart-rate governance). Only a run of the CURRENT rung moves it: a run of another plan is
    /// recorded but leaves the step alone.
    @discardableResult
    public func apply(_ s: CompactSession, now: Date = Date()) -> CoachRecord? {
        if state.records.contains(where: { $0.startedAt == s.startedAt }) { return nil }
        if let talk = s.effort?.talk { state.talk.append(TalkEntry(answer: talk, at: now)) }
        guard let hb = s.stats.hrBlocks, let j = Progression.judge(hb) else { return nil }
        let onRung = Ladder.index(of: s.plan) == state.ladder.rung
        let step: Step
        if onRung {
            step = Progression.step(state.ladder, verdict: j.verdict, light: light(now: now),
                                    headroom: Progression.hasHeadroom(hb), longestRecentS: longestRecentRunningS(now: now), now: now)
            state.ladder = step.state
        } else {
            step = Step(state: state.ladder, moved: false, from: state.ladder.rung, to: state.ladder.rung, skipped: false,
                        why: "this run was not the current step (\(rung.label)), so the step stays")
        }
        let rec = CoachRecord(startedAt: s.startedAt, at: now, rungLabel: s.plan.title, verdict: j.verdict, reason: j.reason,
                              stepWhy: step.why, from: step.from, to: step.to, skipped: step.skipped,
                              runningS: hb.runningS, peakRunHr: hb.peakRunHr, rpe: s.effort?.rpe, talk: s.effort?.talk)
        state.records.append(rec)
        if state.records.count > 200 { state.records.removeFirst(state.records.count - 200) }
        return rec
    }

    /// The athlete moves the step by hand (to match the web app, or after time off).
    public func setRung(_ i: Int, now: Date = Date()) {
        state.ladder = LadderState(rung: max(0, min(i, Ladder.rungs.count - 1)), qualifying: 0, changedAt: now)
    }

    public func setProfile(_ p: CoachProfile) { state.profile = p }

    public func setCeiling(_ bpm: Double, now: Date = Date()) {
        state.profile.ceilingBaseBpm = bpm
        state.profile.ceilingSetAt = now
    }

    public func encoded() -> Data { (try? JSONEncoder().encode(state)) ?? Data() }

    public static func decoded(_ data: Data?) -> CoachBook {
        guard let data, let s = try? JSONDecoder().decode(CoachBookState.self, from: data) else { return CoachBook() }
        return CoachBook(state: s)
    }
}

extension Progression {
    /// progression.js talkTestApplies: ask only when heart rate actually ended two or more blocks.
    public static func talkTestApplies(_ s: SessionHrBlocks?) -> Bool {
        guard let s, s.governedBy == "hr" else { return false }
        return s.blocksCut >= 2
    }
}
