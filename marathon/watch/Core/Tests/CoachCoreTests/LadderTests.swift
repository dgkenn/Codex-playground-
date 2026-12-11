import Foundation
import XCTest
@testable import CoachCore

/// The progression rules, checked against the cases progression-test.mjs and the athlete's own runs
/// pinned down.
final class LadderTests: XCTestCase {
    private func hb(planned: Int = 5, started: Int? = nil, full: Int = 5, cut: Int = 0, runningS: Int = 1200, targetS: Int = 1200,
                    peak: Int? = 157, ceiling: Int = 165, endedBy: String = "reps") -> SessionHrBlocks {
        SessionHrBlocks(runBlocks: started ?? planned, blocksPlanned: planned, blocksFull: full, blocksCut: cut,
                        runningTargetS: targetS, runBlockTargetS: targetS / planned, runningS: runningS,
                        longestRunBlockS: targetS / planned, walkS: 300, peakRunHr: peak, ceilingBpm: ceiling,
                        floorBpm: 133, endedBy: endedBy, governedBy: "hr", warmupSkippedAtS: nil)
    }

    func testLadderMatchesThePlan() {
        XCTAssertEqual(Ladder.rungs.count, 12)
        XCTAssertEqual(Ladder.rungs[3].label, "5 × 4 min")
        XCTAssertEqual(Ladder.rungs[9].label, "30 min continuous")
        XCTAssertEqual(Ladder.index(of: RunPlan.standard), 3)
    }

    func testJudge() {
        XCTAssertEqual(Progression.judge(hb())?.verdict, .advance)                      // 5 of 5 full
        // 9 December: 3 of 5 full (two blocks ran on the clock with heart rate missing), all running done.
        XCTAssertEqual(Progression.judge(hb(full: 3))?.verdict, .advance, "the dose path")
        XCTAssertEqual(Progression.judge(hb(full: 2, cut: 3, runningS: 800))?.verdict, .repeat)
        XCTAssertEqual(Progression.judge(hb(started: 2, full: 1, cut: 1, runningS: 300, endedBy: "stall"))?.verdict, .easeBack)
        XCTAssertEqual(Progression.judge(hb(full: 4, cut: 1, runningS: 1100, endedBy: "stall"))?.verdict, .repeat)
    }

    func testHeadroom() {
        XCTAssertTrue(Progression.hasHeadroom(hb(peak: 155)))
        XCTAssertFalse(Progression.hasHeadroom(hb(peak: 156)), "10 under the ceiling, inside every block")
        XCTAssertFalse(Progression.hasHeadroom(hb(full: 4, cut: 1, peak: 140)))
    }

    func testStepRulesFastAndSteadyTracks() {
        let now = Date(timeIntervalSince1970: 1_765_400_000)
        let old = now.addingTimeInterval(-10 * 86_400)
        // Green: one good run moves a step.
        var s = Progression.step(LadderState(rung: 3, changedAt: old), verdict: .advance, light: .green,
                                 headroom: false, longestRecentS: 1200, now: now)
        XCTAssertTrue(s.moved); XCTAssertEqual(s.to, 4)
        // Amber: two in a row.
        s = Progression.step(LadderState(rung: 3, changedAt: old), verdict: .advance, light: .amber,
                             headroom: false, longestRecentS: 1200, now: now)
        XCTAssertFalse(s.moved); XCTAssertEqual(s.state.qualifying, 1)
        s = Progression.step(s.state, verdict: .advance, light: .amber, headroom: false, longestRecentS: 1200, now: now)
        XCTAssertTrue(s.moved)
        // Too soon after the last step: held, the run still counts.
        s = Progression.step(LadderState(rung: 3, changedAt: now.addingTimeInterval(-86_400)), verdict: .advance,
                             light: .green, headroom: false, longestRecentS: 1200, now: now)
        XCTAssertFalse(s.moved); XCTAssertTrue(s.why.hasPrefix("earned"))
        // Headroom on green skips a step (5x4 -> 4x6), once a week.
        s = Progression.step(LadderState(rung: 3, changedAt: old), verdict: .advance, light: .green,
                             headroom: true, longestRecentS: 1200, now: now)
        XCTAssertEqual(s.to, 5); XCTAssertTrue(s.skipped)
        // ...and not again within the week: the next headroom run moves one step.
        let again = Progression.step(s.state, verdict: .advance, light: .green, headroom: true,
                                     longestRecentS: 1440, now: now.addingTimeInterval(3 * 86_400))
        XCTAssertEqual(again.to, 6); XCTAssertFalse(again.skipped)
        // A step that adds running past 1.3x the longest session is held (4x6=24 min after 15 min runs).
        s = Progression.step(LadderState(rung: 4, changedAt: old), verdict: .advance, light: .green,
                             headroom: false, longestRecentS: 900, now: now)
        XCTAssertFalse(s.moved); XCTAssertTrue(s.why.contains("longest session"))
        // Ease back is immediate; repeat resets the count.
        XCTAssertEqual(Progression.step(LadderState(rung: 3), verdict: .easeBack, light: .green, headroom: false,
                                        longestRecentS: nil, now: now).to, 2)
        XCTAssertEqual(Progression.step(LadderState(rung: 3, qualifying: 1), verdict: .repeat, light: .amber,
                                        headroom: false, longestRecentS: nil, now: now).state.qualifying, 0)
    }

    func testTalkTestMovesTheCeilingBounded() {
        XCTAssertEqual(Progression.talkOffset([.hard]), -5)
        XCTAssertEqual(Progression.talkOffset([.hard, .hard, .hard]), -10)
        XCTAssertEqual(Progression.talkOffset([.easy, .easy, .easy]), 5, "up by at most 5")
    }

    func testCoachBookJudgesEachRunOnceAndMovesThePlan() throws {
        let book = CoachBook()
        book.setRung(3, now: Date(timeIntervalSince1970: 1_764_000_000))
        XCTAssertEqual(book.plan.summary, "5 × 4 min · 165 / 133")
        // A real 5 x 4 run from the coach, all blocks full.
        let coach = RunCoach(plan: book.plan, startedAt: Date(timeIntervalSince1970: 1_765_000_000))
        var hr = 105.0, dist = 0.0
        for s in 0...2000 {
            let run = coach.phase == .run
            hr = run ? min(150, 128 + coach.phaseElapsed / 10) : max(118, hr - 0.6)
            dist += run ? 2.2 : 1.5
            _ = coach.tick(t: Double(s), hr: hr, distanceM: dist, altitudeM: 5 + sin(dist / 200) * 3)
        }
        var session = coach.finish(t: 2000)
        session.effort = Effort(rpe: 6, talk: nil)
        let rec = try XCTUnwrap(book.apply(session, now: Date(timeIntervalSince1970: 1_765_003_000)))
        XCTAssertEqual(rec.verdict, .advance)
        XCTAssertGreaterThan(book.state.ladder.rung, 3, rec.stepWhy)
        XCTAssertNil(book.apply(session), "once per run")
        XCTAssertEqual(book.plan.reps, Ladder.rungs[book.state.ladder.rung].reps)
        // Grade and climb came through to the file.
        XCTAssertNotNil(session.grd.compactMap { $0 }.first)
        XCTAssertGreaterThan(session.stats.ascentM ?? 0, 0)
        XCTAssertEqual(session.stats.splits?.first?.n, 1)
        // The book round-trips.
        XCTAssertEqual(CoachBook.decoded(book.encoded()).state, book.state)
    }

    func testHardTalkTestLowersTheCeilingAndTurnsTheLightAmber() {
        let book = CoachBook()
        let coach = RunCoach(plan: book.plan, startedAt: Date())
        _ = coach.tick(t: 0, hr: 100, distanceM: 0)
        var s = coach.finish(t: 1)
        s.effort = Effort(rpe: 9, talk: .hard)
        book.apply(s)
        XCTAssertEqual(book.ceilingBpm, 160)
        XCTAssertEqual(book.light(), .amber)
    }

    func testAltitudeGradeAndHillCues() {
        let g = AltitudeGrade()
        for d in stride(from: 0.0, through: 100, by: 5) { g.add(distanceM: d, altitudeM: d * 0.06) }
        XCTAssertEqual(g.grade ?? 0, 0.06, accuracy: 0.001)
        XCTAssertEqual(g.ascentM, 6, accuracy: 1)
        let cues = HillCues()
        XCTAssertEqual(cues.update(0.06, running: true), .uphill)
        XCTAssertNil(cues.update(0.05, running: true), "once per climb")
        XCTAssertNil(cues.update(0.0, running: true))
        XCTAssertEqual(cues.update(-0.07, running: true), .downhill)
    }
}
