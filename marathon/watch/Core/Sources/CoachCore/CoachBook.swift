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
    public var age: Double = 30
    public var restingHr: Double = 67
    /// When resting heart rate was last taken from Health (every 14 days); nil while it is the typed-in value.
    public var restingFromHealthAt: Date?
    public init() {}

    /// Tanaka's age-predicted maximum (the web app's hrMaxFor).
    public var hrMax: Double { (208 - 0.7 * age).rounded() }
    /// The web app's floor: 71% of the age-predicted maximum (run/walk rest_pct).
    public var suggestedFloorBpm: Double { (0.71 * hrMax).rounded() }

    enum CodingKeys: String, CodingKey { case ceilingBaseBpm, ceilingSetAt, floorBpm, warmupMin, age, restingHr, restingFromHealthAt }

    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        ceilingBaseBpm = try c.decodeIfPresent(Double.self, forKey: .ceilingBaseBpm) ?? 165
        ceilingSetAt = try c.decodeIfPresent(Date.self, forKey: .ceilingSetAt) ?? Date(timeIntervalSince1970: 1_761_332_400)
        floorBpm = try c.decodeIfPresent(Double.self, forKey: .floorBpm) ?? 133
        warmupMin = try c.decodeIfPresent(Double.self, forKey: .warmupMin) ?? 5
        age = try c.decodeIfPresent(Double.self, forKey: .age) ?? 30
        restingHr = try c.decodeIfPresent(Double.self, forKey: .restingHr) ?? 67
        restingFromHealthAt = try c.decodeIfPresent(Date.self, forKey: .restingFromHealthAt)
    }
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
    public var pain: [PainEntry] = []
    public var nights: [ReadinessNight] = []
    public var position = PlanPosition()
    public init() {}

    enum CodingKeys: String, CodingKey { case ladder, profile, talk, records, pain, nights, position }

    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        ladder = try c.decodeIfPresent(LadderState.self, forKey: .ladder) ?? LadderState(rung: 4)
        profile = try c.decodeIfPresent(CoachProfile.self, forKey: .profile) ?? CoachProfile()
        talk = try c.decodeIfPresent([TalkEntry].self, forKey: .talk) ?? []
        records = try c.decodeIfPresent([CoachRecord].self, forKey: .records) ?? []
        pain = try c.decodeIfPresent([PainEntry].self, forKey: .pain) ?? []
        nights = try c.decodeIfPresent([ReadinessNight].self, forKey: .nights) ?? []
        position = try c.decodeIfPresent(PlanPosition.self, forKey: .position) ?? PlanPosition()
    }
}

public final class CoachBook {
    public internal(set) var state: CoachBookState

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

    /// progression.js trafficLight with this app's signals. Red: a pain pattern, or readiness says
    /// rest. Amber: readiness suppressed, a niggle logged this week, a "hard" talk test, a run rated 9+.
    public func light(now: Date = Date()) -> Light { lightWhy(now: now).light }

    public func lightWhy(now: Date = Date()) -> (light: Light, why: [String]) {
        var red: [String] = [], amber: [String] = []
        let today = Self.day(now)
        if let h = Niggles.hold(Niggles.trend(state.pain, asOf: today)) { red.append("the \(h.site) is a pattern") }
        let r = readiness(now: now)
        if r.band == .strained { red.append("morning readiness says rest") }
        if r.band == .suppressed { amber.append("morning readiness is suppressed") }
        let week = now.addingTimeInterval(-7 * 86_400)
        let weekDay = Self.day(week)
        if state.pain.contains(where: { $0.day >= weekDay && $0.level >= 2 }) { amber.append("a niggle logged this week") }
        if state.talk.contains(where: { $0.at > week && $0.answer == .hard }) { amber.append("the last talk test was hard") }
        if state.records.contains(where: { $0.at > week && ($0.rpe ?? 0) >= 9 }) { amber.append("a run this week rated 9+") }
        if !red.isEmpty { return (.red, red) }
        if !amber.isEmpty { return (.amber, amber) }
        return (.green, [])
    }

    /// Today's readiness from the stored nights (HealthKit plus the morning check-in).
    public func readiness(now: Date = Date()) -> Readiness {
        let today = Self.day(now)
        guard state.nights.contains(where: { $0.day == today }) else {
            return Readiness(band: .unknown, score: 50, hrvStatus: "no_check_today", reasons: [], override: nil)
        }
        return ReadinessCalc.daily(state.nights, asOf: today)
    }

    public static func day(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }

    /// Merge a night (by day): new values win, missing ones keep what was there.
    public func record(night n: ReadinessNight) {
        if let i = state.nights.firstIndex(where: { $0.day == n.day }) {
            var m = state.nights[i]
            m.hrvMs = n.hrvMs ?? m.hrvMs; m.restingHr = n.restingHr ?? m.restingHr; m.sleepMin = n.sleepMin ?? m.sleepMin
            m.soreness = n.soreness ?? m.soreness; m.fatigue = n.fatigue ?? m.fatigue; m.stress = n.stress ?? m.stress
            m.illness = n.illness || m.illness
            state.nights[i] = m
        } else {
            state.nights.append(n)
        }
        state.nights.sort { $0.day < $1.day }
        if state.nights.count > 120 { state.nights.removeFirst(state.nights.count - 120) }
    }

    public func log(pain e: PainEntry) {
        state.pain.append(e)
        if state.pain.count > 300 { state.pain.removeFirst(state.pain.count - 300) }
    }

    public func deletePain(_ e: PainEntry) { state.pain.removeAll { $0 == e } }

    public func setPosition(_ p: PlanPosition) { state.position = p }

    /// Replace everything (restore from a backup).
    public func restore(_ s: CoachBookState) { state = s }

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
