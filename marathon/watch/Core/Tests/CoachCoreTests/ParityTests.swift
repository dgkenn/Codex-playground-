import Foundation
import XCTest
@testable import CoachCore

/// The web app's rules brought to the phone: readiness, niggles, the plan, import and backup.
final class ParityTests: XCTestCase {
    private func days(_ n: Int, from start: String = "2026-10-01") -> [String] {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "UTC"); f.dateFormat = "yyyy-MM-dd"
        let d0 = f.date(from: start)!
        return (0..<n).map { f.string(from: d0.addingTimeInterval(Double($0) * 86_400)) }
    }

    func testReadinessNeedsABaselineThenFollowsTheRules() {
        // Under 14 nights: unknown.
        let few = days(5).map { ReadinessNight(day: $0, hrvMs: 50, restingHr: 60, sleepMin: 450) }
        XCTAssertEqual(ReadinessCalc.daily(few).band, .unknown)
        // 30 steady nights around 50 ms: normal.
        var nights = days(30).enumerated().map { i, d in
            ReadinessNight(day: d, hrvMs: 50 + Double(i % 5) - 2, restingHr: 60 + Double(i % 3) - 1, sleepMin: 450) }
        XCTAssertEqual(ReadinessCalc.daily(nights).band, .normal)
        // Short sleep tonight: suppressed. Illness: strained.
        nights[29].sleepMin = 300
        XCTAssertEqual(ReadinessCalc.daily(nights).band, .suppressed)
        nights[29].sleepMin = 450
        nights[29].illness = true
        XCTAssertEqual(ReadinessCalc.daily(nights).band, .strained)
        nights[29].illness = false
        // A week of HRV well below: suppressed, then strained after two such days.
        for i in 23..<30 { nights[i].hrvMs = 30 }
        XCTAssertEqual(ReadinessCalc.daily(nights).band, .strained)
        // Soreness 7/7 is a flag, not a band by itself (medium severity).
        var calm = days(30).map { ReadinessNight(day: $0, hrvMs: 50, restingHr: 60, sleepMin: 450) }
        calm[29].soreness = 7
        XCTAssertTrue(ReadinessCalc.daily(calm).reasons.contains { $0.contains("soreness 7/7") })
    }

    func testNigglesHoldAndStop() {
        let mild = PainEntry(day: "2026-12-01", site: "left shin", level: 2, timing: .afterRun, focal: false, worsensDuringRun: false)
        XCTAssertEqual(Niggles.trend([mild]).first?.verdict, .watch)
        XCTAssertNil(Niggles.hold(Niggles.trend([mild])))
        var morning = mild; morning.timing = .nextMorning
        XCTAssertEqual(Niggles.hold(Niggles.trend([morning]))?.stop, false)
        var focal = mild; focal.focal = true
        XCTAssertEqual(Niggles.hold(Niggles.trend([focal]))?.stop, true)
        var bad = mild; bad.level = 6
        XCTAssertEqual(Niggles.trend([bad]).first?.verdict, .stopAndAssess)
        // Three entries in the fortnight: a pattern.
        let three = ["2026-12-01", "2026-12-04", "2026-12-08"].map {
            PainEntry(day: $0, site: "right knee", level: 1, timing: .afterRun, focal: false, worsensDuringRun: false) }
        XCTAssertEqual(Niggles.trend(three).first?.verdict, .holdVolume)
        // Outside the 14-day window it no longer counts.
        XCTAssertNil(Niggles.hold(Niggles.trend(three, asOf: "2026-12-30")))
    }

    func testRedLightHoldsTheLadder() {
        let s = Progression.step(LadderState(rung: 3), verdict: .advance, light: .red, headroom: true, longestRecentS: 1200)
        XCTAssertFalse(s.moved)
        XCTAssertEqual(s.why, "holding: the body says not now")
        let book = CoachBook()
        book.log(pain: PainEntry(day: CoachBook.day(Date()), site: "left shin", level: 3, timing: .nextMorning,
                                 focal: false, worsensDuringRun: false))
        XCTAssertEqual(book.light(), .red)
    }

    func testPlanDecodesAndFindsToday() throws {
        let json = """
        {"phases":[{"phase":"foundation","label":"Foundation","gate_note":"30 min","weeks":[
          {"week":1,"focus":"f","sessions":[{"day":0,"title":"Strength","type":"strength","minutes":45},
            {"day":2,"title":"Run-walk","type":"run_walk","minutes":38,"hr_ceiling_bpm":150}]}]}],
         "run_days":[2,5,6],"strength_days":[0,3]}
        """
        let plan = try TrainingPlan.decode(Data(json.utf8))
        XCTAssertEqual(plan.week("foundation", 5)?.sessions.count, 2, "clamped to the phase")
        XCTAssertTrue(plan.week("foundation", 1)!.sessions[1].isRunWalk)
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
        let friday = Date(timeIntervalSince1970: 1_765_454_400)       // 2025-12-11 is a Thursday; +1 day
        XCTAssertEqual(TrainingPlan.dayIndex(friday, calendar: cal), 3)
        XCTAssertEqual(TrainingPlan.dayIndex(friday.addingTimeInterval(86_400 * 4), calendar: cal), 0, "Monday is 0")
        XCTAssertNotNil(GoalEstimate.dates(fromRung: 4))
        XCTAssertNil(GoalEstimate.dates(fromRung: 9))
        XCTAssertEqual(CoachProfile().suggestedFloorBpm, 133, "71% of 187, as the web app")
    }

    func testWebSessionAndBackupImport() throws {
        // A web-app session: no plan, decimals in places, extra stats keys.
        let web = """
        {"schema_version":2,"started_at":"2026-12-09T12:48:45.062Z","title":"Run-walk: 5 blocks of up to 4 min",
         "mode":"intervals","stats":{"durationS":2442,"distanceM":4395.4,"avgHr":130,"hrCoveragePct":70,"tones":1,
         "hrBlocks":{"runBlocks":5,"blocksPlanned":5,"blocksFull":3,"blocksCut":0,"runningTargetS":1200,
         "runBlockTargetS":240,"runningS":1200,"longestRunBlockS":240,"walkS":259,"peakRunHr":157,"ceilingBpm":165,
         "endedBy":"reps","governedBy":"hr","comfortPaceSecKm":465.7}},
         "step_s":5,"t0":1,"n_full":10,"t":[0,5,10],"hr":[88,null,105],"spd":[null,null,31],"grd":[null,null,null],
         "acc":[null,null,null],"labels":[[0,""]],"route":[[42.3,-71.05]],"log":[{"t":0,"msg":"go","n":2}]}
        """
        let s = try CompactSession.decode(Data(web.utf8))
        XCTAssertEqual(s.plan.reps, 5); XCTAssertEqual(s.plan.runMin, 4); XCTAssertEqual(s.plan.ceilingBpm, 165)
        XCTAssertEqual(s.stats.distanceM, 4395)
        XCTAssertEqual(s.stats.source, "web")
        XCTAssertEqual(Progression.judge(s.stats.hrBlocks)?.verdict, .advance)
        XCTAssertEqual(s.hr, [88, nil, 105])

        // A web backup holding that session, the step, a niggle and a talk answer.
        let escaped = String(data: try JSONSerialization.data(withJSONObject: [web]), encoding: .utf8)!
            .dropFirst().dropLast()
        let backup = """
        {"format":"band-backup","version":1,"at":"2026-12-10T00:00:00Z","keys":{
          "band.session.20261209T124845062Z":\(escaped),
          "band.session.index":"[]",
          "band.rung":"{\\"rung\\":4,\\"run_min\\":5,\\"reps\\":4}",
          "band.pain":"[{\\"day\\":\\"2026-12-01\\",\\"site\\":\\"left shin\\",\\"level\\":2,\\"timing\\":\\"after_run\\",\\"focal\\":false,\\"worsensDuringRun\\":false}]",
          "band.talk":"[{\\"answer\\":\\"hard\\",\\"at\\":\\"2026-11-01T10:00:00.000Z\\"}]"}}
        """
        let w = try XCTUnwrap(WebImport.read(Data(backup.utf8)))
        XCTAssertEqual(w.runs.count, 1)
        XCTAssertEqual(w.rung, 4)
        XCTAssertEqual(w.pain.count, 1)
        XCTAssertEqual(w.talk.first?.answer, .hard)
        let book = CoachBook()
        book.merge(w)
        XCTAssertNil(book.apply(w.runs[0]), "web runs are not judged again")
        XCTAssertEqual(book.state.pain.count, 1)

        // This app's own backup round-trips.
        let mine = PaceCoachBackup(book: book.state, runs: w.runs)
        let back = try XCTUnwrap(PaceCoachBackup.decode(mine.data()))
        XCTAssertEqual(back.book, book.state)
        XCTAssertEqual(back.runs.first?.startedAt, s.startedAt)
        XCTAssertNil(PaceCoachBackup.decode(Data(backup.utf8)), "a web backup is not ours")
    }
}
