import Foundation
import XCTest
@testable import CoachCore

/// The plan bends to the runner: options, swaps, re-planning, readiness, fitness and fatigue.
final class CustomizationTests: XCTestCase {
    private var cal: Calendar = { var c = Calendar.mondayFirst; c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    private let monday = DateParse.iso("2027-01-04T00:00:00Z")!

    private func request(_ o: PlanOptions? = nil, goal: RaceGoal = .half, days: [Int] = [1, 3, 4, 6]) -> PlanRequest {
        PlanRequest(goal: goal, raceDate: DateParse.iso("2027-04-11T08:00:00Z")!, startDate: monday, continuousMinutes: 60,
                    recentRace: RecentRace(distanceM: 10000, seconds: 50 * 60), weeklyKm: 25, runDays: days, longRunDay: 6,
                    age: 30, restingHr: 67, options: o)
    }
    private func sessions(_ p: TrainingPlan) -> [PlanSession] { p.phases.flatMap(\.weeks).flatMap(\.sessions) }

    func testLeftOutSessionsNeverAppear() {
        let p = PlanBuilder.build(request(PlanOptions(avoid: ["intervals", "hills", "time_trial"])), calendar: cal)
        let types = Set(sessions(p).map(\.type))
        XCTAssertFalse(types.contains("intervals")); XCTAssertFalse(types.contains("hills")); XCTAssertFalse(types.contains("time_trial"))
        XCTAssertTrue(types.contains("threshold"), "intervals become tempo")
        let none = PlanBuilder.build(request(PlanOptions(qualityPerWeek: 0)), calendar: cal)
        XCTAssertFalse(sessions(none).contains { $0.isQuality && $0.type != "race" }, "no hard days at all when asked")
    }

    func testTimeLimitsCrossTrainingAndWalkBreaks() throws {
        let o = PlanOptions(longRunMaxMinutes: 75, dayMaxMinutes: [1: 30, 3: 45], crossTrainDays: [2], walkBreaks: true,
                            walkBreakRunMin: 5, walkBreakWalkMin: 1)
        let p = PlanBuilder.build(request(o), calendar: cal)
        for s in sessions(p) {
            if s.day == 1, s.isRun { XCTAssertLessThanOrEqual(s.minutes ?? 0, 33, "Tuesday fits 30 minutes: \(s.title)") }
            if s.type == "long" { XCTAssertLessThanOrEqual(s.minutes ?? 0, 75 * 1.12, "long run under the cap") }
        }
        XCTAssertTrue(sessions(p).contains { $0.day == 2 && $0.type == "cross" })
        let easy = try XCTUnwrap(sessions(p).first { $0.type == "easy" }?.workout)
        XCTAssertEqual(easy.blocks.first?.steps.map(\.kind), [.work, .recovery], "run/walk inside the easy run")
        XCTAssertEqual(easy.blocks.first?.steps.first?.seconds, 300)
    }

    func testGoalTimeCutbacksAndHrCap() throws {
        let o = PlanOptions(goalTimeS: 95 * 60, easyHrCap: 145, cutbackEvery: 3, taperWeeks: 1)
        let p = PlanBuilder.build(request(o), calendar: cal)
        XCTAssertTrue(p.meta!.warnings.contains { $0.contains("faster than today's fitness predicts") })
        XCTAssertEqual(p.phases.last?.weeks.count, 1)
        let weeks = p.phases.flatMap(\.weeks)
        XCTAssertEqual(weeks.prefix(9).filter { $0.cutback == true }.count, 3, "every third week lighter")
        XCTAssertEqual(sessions(p).first { $0.type == "easy" }?.hrCeilingBpm, 145)
        let rp = try XCTUnwrap(sessions(p).first { $0.type == "race_pace" }?.workout?.blocks[1].steps[0].target)
        XCTAssertEqual(((rp.paceFast ?? 0) + (rp.paceSlow ?? 0)) / 2, 95 * 60 / 21.0975, accuracy: 1, "race pace is the goal pace")
    }

    func testSwapResizeAndEasierToday() throws {
        var p = PlanBuilder.build(request(), calendar: cal)
        let lib = try XCTUnwrap(Workouts(meta: p.meta!))
        let week = p.phases[0].weeks[0]
        let easy = try XCTUnwrap(week.sessions.first { $0.type == "easy" })
        let alts = lib.alternatives(for: easy, day: easy.day)
        XCTAssertTrue(alts.contains { $0.type == "easy" && ($0.km ?? 0) < (easy.km ?? 0) }, "a shorter one")
        XCTAssertTrue(alts.contains { $0.type == "cross" })
        XCTAssertTrue(alts.contains { $0.type == "rest" })
        let tempo = try XCTUnwrap(alts.first { $0.type == "threshold" })
        p.replace(phase: p.phases[0].phase, week: 1, day: easy.day, with: tempo)
        XCTAssertEqual(p.phases[0].weeks[0].sessions.first { $0.day == easy.day }?.type, "threshold")
        p.replace(phase: p.phases[0].phase, week: 1, day: easy.day, with: lib.rest(day: easy.day))
        XCTAssertNil(p.phases[0].weeks[0].sessions.first { $0.day == easy.day }, "rest clears the day")
        // Add a run on an empty day.
        p.replace(phase: p.phases[0].phase, week: 1, day: 0, with: lib.easy(day: 0, km: 4))
        XCTAssertEqual(p.phases[0].weeks[0].sessions.first?.day, 0)

        XCTAssertEqual(lib.easier(tempo, band: .suppressed)?.session.type, "easy")
        XCTAssertEqual(lib.easier(tempo, band: .strained)?.session.type, "rest")
        XCTAssertNil(lib.easier(tempo, band: .normal))
    }

    func testReplanAndWeekReview() {
        let p = PlanBuilder.build(request(), calendar: cal)
        let w = p.phases[0].weeks[2]
        let runDays = w.sessions.filter(\.isRun).map(\.day)
        XCTAssertNotNil(PlanBuilder.review(planned: w, doneDays: [runDays[0]], skippedDays: []))
        XCTAssertNil(PlanBuilder.review(planned: w, doneDays: runDays, skippedDays: []))
        let later = monday.addingTimeInterval(3 * 7 * 86_400)
        let again = PlanBuilder.replan(p.meta!.request, from: later, recentWeeklyKm: 15, calendar: cal)
        XCTAssertEqual(again.meta?.startDate, later)
        XCTAssertEqual(again.meta?.raceDate, p.meta?.raceDate, "same race")
        XCTAssertLessThan(again.phases[0].weeks[0].km ?? 99, p.phases[0].weeks[3].km ?? 0, "rebuilt from what was run")
    }

    func testOldPlansWithoutOptionsStillRead() throws {
        let p = PlanBuilder.build(request(), calendar: cal)
        var json = String(decoding: p.encoded(), as: UTF8.self)
        json = json.replacingOccurrences(of: "\"options\":null,", with: "")
        let back = try TrainingPlan.decode(Data(json.utf8))
        XCTAssertEqual(back.meta?.request.opts, PlanOptions())
        let partial = try JSONDecoder().decode(PlanOptions.self, from: Data(#"{"walkBreaks":true}"#.utf8))
        XCTAssertTrue(partial.walkBreaks); XCTAssertEqual(partial.cutbackEvery, 4)
    }

    func testFitnessFatigueForm() {
        // Three weeks of runs every other day, then a week off: fatigue drops faster than fitness.
        var sessions: [CompactSession] = []
        let base = Date(timeIntervalSince1970: 1_800_000_000)
        for i in stride(from: 0, to: 21, by: 2) {
            let c = RunCoach(plan: RunPlan(ceilingBpm: 165, floorBpm: 133, runMin: 5, reps: 4, walkMin: 1, warmupMin: 0),
                             startedAt: base.addingTimeInterval(Double(i) * 86_400))
            for t in 0...1800 { _ = c.tick(t: Double(t), hr: 150, distanceM: Double(t) * 2.4) }
            sessions.append(c.finish(t: 1800))
        }
        let mid = ProgressReport(sessions: sessions, restingHr: 67, hrMax: 187, now: base.addingTimeInterval(21 * 86_400))
        let after = ProgressReport(sessions: sessions, restingHr: 67, hrMax: 187, now: base.addingTimeInterval(28 * 86_400))
        let a = mid.fitnessSeries().last!, b = after.fitnessSeries().last!
        XCTAssertLessThan(a.form, 0, "tired while training")
        XCTAssertGreaterThan(b.form, a.form, "fresher after the rest")
        XCTAssertGreaterThan(b.fitness, 0)
    }

    func testNotFeeling100AndHoliday() throws {
        let p = PlanBuilder.build(request(), calendar: cal)
        let lib = try XCTUnwrap(Workouts(meta: p.meta!))
        let week = p.phases[1].weeks[0]
        let hard = try XCTUnwrap(week.sessions.first(where: \.isQuality))
        XCTAssertLessThanOrEqual(lib.adjust(hard, for: .shortOnTime(minutes: 30))?.minutes ?? 99, 31)
        XCTAssertEqual(lib.adjust(hard, for: .tired)?.type, "easy")
        XCTAssertNil(lib.adjust(hard, for: .ill))
        let hot = try XCTUnwrap(lib.adjust(hard, for: .hot))
        XCTAssertNil(hot.workout?.blocks.first?.steps.first?.target?.paceFast, "no pace targets on a hot day")
        XCTAssertNotNil(hot.workout?.blocks.first?.steps.first?.target?.hrHigh)
        let h = lib.holiday(week)
        XCTAssertTrue(h.allSatisfy { $0.type == "easy" })
        XCTAssertLessThan(h.count, week.sessions.filter(\.isRun).count)
    }
}
