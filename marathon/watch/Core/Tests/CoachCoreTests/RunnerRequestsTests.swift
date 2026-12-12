import Foundation
import XCTest
#if canImport(FoundationXML)
import FoundationXML
#endif
@testable import CoachCore

/// Fuel, heat, flexible weeks, shoes, exports, treadmill and plan stats: what runners asked for.
final class RunnerRequestsTests: XCTestCase {
    private func longRun(fuel: Bool = true) -> (CompactSession, [Cue]) {
        var plan = RunPlan(ceilingBpm: 165, floorBpm: 133, runMin: 10, reps: 8, walkMin: 2, warmupMin: 5)
        var fs = FuelSettings(); fs.on = fuel; fs.carbsPerHour = 50; fs.gramsPerServing = 25
        plan = fs.apply(to: plan, expectedMinutes: plan.expectedMinutes)
        let c = RunCoach(plan: plan, startedAt: Date(timeIntervalSince1970: 1_797_060_600))
        var cues: [Cue] = [], hr = 120.0
        for t in 0...6000 {
            hr = c.phase == .run ? min(158, hr + 0.2) : max(125, hr - 0.6)
            cues += c.tick(t: Double(t), hr: hr, distanceM: Double(t) * 2.4)
            if c.phase == .cooldown { break }
        }
        return (c.finish(t: 6000), cues)
    }

    func testFuelRemindersComeOnScheduleOnLongRunsOnly() {
        var fs = FuelSettings(); fs.on = true; fs.carbsPerHour = 50; fs.gramsPerServing = 25
        XCTAssertEqual(fs.everyMin, 30)
        XCTAssertEqual(fs.servings(forMinutes: 120), 3, "40, 70, 100 min")
        XCTAssertNil(fs.apply(to: .standard, expectedMinutes: 40).fuelEveryMin, "a 40-minute run needs no gels")
        let (s, cues) = longRun()
        let fuels = cues.compactMap { if case let .fuel(n, g) = $0 { return (n, g) } else { return nil } }
        XCTAssertGreaterThanOrEqual(fuels.count, 2)
        XCTAssertEqual(fuels.first?.0, 1); XCTAssertEqual(fuels.first?.1, 25)
        XCTAssertTrue(s.log.contains { $0.msg.contains("Fuel") && abs($0.t - 2400) <= 1 }, "first at 40 min")
        XCTAssertEqual(Cue.fuel(n: 2, grams: 25).spoken, "Time to fuel. Gel 2.")
        XCTAssertTrue(longRun(fuel: false).1.allSatisfy { if case .fuel = $0 { return false } else { return true } })
    }

    func testHeatCostAndCoolestWindow() {
        XCTAssertEqual(Heat.slowdownPct(index: 95), 0)
        XCTAssertEqual(Heat.slowdownPct(index: 135), 2.5, accuracy: 0.01)
        XCTAssertEqual(Heat.slowdownPct(index: 190), 10)
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
        let day = Date(timeIntervalSince1970: 1_784_160_000)   // midnight UTC, a summer day
        let forecast = (0..<24).map { h -> HeatHour in
            let temp = 22 + 9 * sin((Double(h) - 9) / 24 * 2 * .pi)    // coolest early morning, hottest mid-afternoon
            return HeatHour(time: day.addingTimeInterval(Double(h) * 3600), tempC: temp, dewPointC: 18)
        }
        let best = Heat.bestWindow(forecast, now: day.addingTimeInterval(4 * 3600), calendar: cal)
        XCTAssertEqual(best.map { cal.component(.hour, from: $0[0].time) }, 5, "the earliest allowed hour is coolest")
        let advice = Heat.advice(forecast, now: day.addingTimeInterval(15 * 3600), miles: true, calendar: cal) ?? ""
        XCTAssertTrue(advice.contains("slower at the same heart rate"), advice)
        XCTAssertTrue(advice.contains("Coolest today: around 9 pm") || advice.contains("Coolest today"), advice)
    }

    private func week() -> [PlanSession] {
        [PlanSession(day: 1, title: "Easy run", type: "easy", minutes: 40),
         PlanSession(day: 3, title: "Intervals", type: "intervals", minutes: 50),
         PlanSession(day: 5, title: "Easy run", type: "easy", minutes: 30),
         PlanSession(day: 6, title: "Long run", type: "long", minutes: 90)]
    }

    func testMissedRunsMoveWithoutStackingHardDays() {
        let w = week()
        let missed = Flex.missed(w, today: 4, done: [1], skipped: [])
        XCTAssertEqual(missed.map(\.day), [3], "Tuesday's easy run was done; Thursday's intervals were missed")
        // Today is Friday (4): Saturday is the long run, Sunday too close: let it go.
        if case .move = Flex.suggest(missed[0], sessions: w, today: 4) { XCTFail("must not stack intervals next to the long run") }
        // A missed easy run moves to the first free day.
        XCTAssertEqual(Flex.suggest(w[0], sessions: w, today: 2), .move(to: 2))
    }

    func testRearrangeAroundUnavailableDays() {
        let (s, dropped) = Flex.rearrange(week(), unavailable: [5, 6], today: 0)
        XCTAssertEqual(s.first { $0.type == "long" }?.day, 4, "the long run comes forward, away from the intervals")
        for a in s { for b in s where b.day == a.day + 1 {
            XCTAssertFalse(Flex.hard(a) && Flex.hard(b), "no back-to-back hard days: \(a.day), \(b.day)")
        } }
        XCTAssertTrue(s.allSatisfy { ![5, 6].contains($0.day) })
        XCTAssertEqual(s.count + dropped.count, 4)
        XCTAssertEqual(Flex.easeBack(daysOff: 5), 1)
        let eased = Flex.eased(week(), daysOff: 30)
        XCTAssertEqual(eased.first { $0.day == 6 }?.minutes, 55)
        XCTAssertEqual(eased.first { $0.day == 3 }?.type, "easy", "after three weeks off, no intervals")
    }

    func testShoesCountMileageAndWarn() {
        let (run, _) = longRun()
        var book = ShoeBook()
        book.shoes = [Shoe(id: "a", name: "Pegasus", startKm: 640, retireKm: 700, defaultFor: ["long"]),
                      Shoe(id: "b", name: "Racer", defaultFor: ["intervals"])]
        XCTAssertEqual(book.assignDefaults([run], type: { _ in "long" }), 1)
        XCTAssertEqual(book.worn[run.startedAt], ["a"])
        XCTAssertEqual(book.km(book.shoes[0], runs: [run]), 640 + Double(run.stats.distanceM) / 1000, accuracy: 0.01)
        XCTAssertEqual(book.wearing(runs: [run]).map(\.shoe.id), ["a"])
    }

    func testExportsAndTreadmillCalibration() throws {
        let (s, _) = longRun()
        let csv = RunExport.csv(s).split(separator: "\n")
        XCTAssertEqual(csv.count, s.t.count + 1)
        XCTAssertTrue(RunExport.summaryCSV([s]).contains(s.startedAt))
        let gpx = RunExport.gpx(s)
        XCTAssertTrue(XMLParser(data: Data(gpx.utf8)).parse())
        let fixed = try XCTUnwrap(Treadmill.calibrated(s, actualM: Double(s.stats.distanceM) * 1.05))
        XCTAssertEqual(Double(fixed.stats.distanceM), Double(s.stats.distanceM) * 1.05, accuracy: 1)
        XCTAssertEqual(fixed.stats.avgPaceSecKm ?? 0, (s.stats.avgPaceSecKm ?? 0) / 1.05, accuracy: 0.5)
        XCTAssertEqual(Treadmill.factor([1.04, 1.06, 3.0]) ?? 0, 1.05, accuracy: 0.001)
        var tp = RunPlan.standard; tp.treadmill = true
        XCTAssertEqual(RunCoach(plan: tp, startedAt: Date()).finish(t: 10).surface, "treadmill")
    }

    func testPlanStatsKeepMostRunningEasy() throws {
        let plan = PlanBuilder.build(PlanRequest(goal: .half, raceDate: Date().addingTimeInterval(16 * 7 * 86_400), startDate: Date(),
                                                 continuousMinutes: 45, weeklyKm: 25, runDays: [1, 3, 5, 6], longRunDay: 6,
                                                 age: 30, restingHr: 60))
        let w = PlanStats.weeks(plan)
        XCTAssertEqual(w.count, plan.totalWeeks)
        let easy = try XCTUnwrap(PlanStats.plannedEasyPct(plan))
        XCTAssertGreaterThanOrEqual(easy, 75, "a sound plan is mostly easy")
    }
}

final class FuelWorkoutTests: XCTestCase {
    func testLongRunSplitsAtFuelTimes() {
        var fs = FuelSettings(); fs.on = true; fs.carbsPerHour = 50; fs.gramsPerServing = 25   // every 30 min from 40
        let w = StructuredWorkout(name: "Long run", blocks: [
            WorkoutBlock(1, [WorkoutStep(.warmup, seconds: 600)]),
            WorkoutBlock(1, [WorkoutStep(.steady, seconds: 100 * 60, label: "Easy")]),
            WorkoutBlock(1, [WorkoutStep(.cooldown, seconds: 300)])], purpose: "Time on feet.")
        let f = w.fuelled(fs, paceSecKm: 360)
        let steady = f.mainBlocks.flatMap(\.steps)
        XCTAssertEqual(steady.map { Int($0.seconds! / 60) }, [30, 30, 30, 10], "first gel at 40 min including the warm-up")
        XCTAssertEqual(steady.reduce(0) { $0 + $1.seconds! }, 6000, accuracy: 0.5)
        XCTAssertEqual(steady[1].label, "Fuel now: gel 1")
        XCTAssertNotNil(f.warmup); XCTAssertNotNil(f.cooldown)
        fs.on = false
        XCTAssertEqual(w.fuelled(fs, paceSecKm: 360), w)
    }
}
