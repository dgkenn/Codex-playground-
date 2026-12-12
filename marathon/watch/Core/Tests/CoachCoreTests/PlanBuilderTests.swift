import Foundation
import XCTest
@testable import CoachCore

final class PlanBuilderTests: XCTestCase {
    private var cal: Calendar = { var c = Calendar.mondayFirst; c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    private let monday = DateParse.iso("2027-01-04T00:00:00Z")!     // a Monday

    func testDanielsTableVdot50() {
        XCTAssertEqual(Daniels.vdot(distanceM: 5000, seconds: 19 * 60 + 57), 50, accuracy: 0.2)
        XCTAssertEqual(Daniels.raceSeconds(vdot: 50, distanceM: 5000), 1197, accuracy: 6)          // 19:57
        XCTAssertEqual(Daniels.raceSeconds(vdot: 50, distanceM: 42195), 11449, accuracy: 90)       // 3:10:49
        let p = TrainingPaces(vdot: 50)
        XCTAssertEqual(p.threshold, 255, accuracy: 3)        // 4:15/km, as the engine's tests
        XCTAssertGreaterThan(p.easy, p.marathon, "easy is slower than marathon pace")
        XCTAssertTrue(p.intervalsAllowed)
        XCTAssertFalse(TrainingPaces(vdot: 30).intervalsAllowed)
    }

    func testBeginnerStartsWithRunWalkThenBuilds() {
        let r = PlanRequest(goal: .fiveK, startDate: monday.addingTimeInterval(2 * 86_400), continuousMinutes: 3,
                            runDays: [1, 3, 6], longRunDay: 6, strengthDays: [0, 4], age: 30, restingHr: 67)
        let plan = PlanBuilder.build(r, calendar: cal)
        XCTAssertEqual(plan.phases.first?.phase, "foundation")
        XCTAssertEqual(plan.meta?.startDate, monday, "weeks start on Monday")
        let f = plan.phases[0]
        XCTAssertGreaterThanOrEqual(f.weeks.count, 5)
        XCTAssertTrue(f.weeks[0].sessions.filter(\.isRun).allSatisfy(\.isRunWalk))
        XCTAssertEqual(f.weeks[0].sessions.filter { $0.type == "strength" }.map(\.day), [0, 4])
        XCTAssertEqual(plan.phases.last?.phase, "taper")
        // A new runner: no intervals (VDOT under the floor), a time trial early in base.
        let all = plan.phases.flatMap(\.weeks).flatMap(\.sessions)
        XCTAssertFalse(all.contains { $0.type == "intervals" })
        XCTAssertTrue(plan.phases.first { $0.phase == "base" }!.weeks.flatMap(\.sessions).contains { $0.type == "time_trial" })
        XCTAssertEqual(all.last { $0.type == "race" }?.day, 6, "race on the long-run day")
        // Easy running by heart rate: Zone 2 top for resting 67, max 187 = 151.
        XCTAssertEqual(all.first { $0.type == "easy" }?.hrCeilingBpm, 151)
    }

    func testRampCutbacksSpacingAndRaceDate() throws {
        let race = DateParse.iso("2027-04-11T08:00:00Z")!              // a Sunday, 14 weeks on
        let r = PlanRequest(goal: .half, raceDate: race, startDate: monday, continuousMinutes: 60,
                            recentRace: RecentRace(distanceM: 10000, seconds: 50 * 60), weeklyKm: 25,
                            runDays: [1, 2, 4, 6], longRunDay: 6, age: 30, restingHr: 67)
        let plan = PlanBuilder.build(r, calendar: cal)
        XCTAssertNil(plan.phases.first { $0.phase == "foundation" })
        XCTAssertEqual(plan.totalWeeks, 14)
        XCTAssertEqual(plan.phases.last?.weeks.count, 2, "two-week taper for a half")
        let weeks = plan.phases.flatMap(\.weeks)
        var prev: Double?
        for w in weeks {
            let km = try XCTUnwrap(w.km)
            if let p = prev, w.cutback != true {
                XCTAssertLessThanOrEqual(km, p * 1.2 + 1, "no week jumps (planned growth 8%, sessions round)")
            }
            if w.cutback != true { prev = max(prev ?? 0, km) }
            let long = w.sessions.first { $0.type == "long" }
            if let l = long { XCTAssertLessThanOrEqual(l.km ?? 0, 19.5) }
            let hard = w.sessions.filter(\.isQuality).filter { $0.type != "race" }.map(\.day)
            XCTAssertFalse(hard.contains(5), "never the day before the long run")
            for a in hard { for b in hard where a < b { XCTAssertGreaterThanOrEqual(b - a, 2, "no hard days back to back") } }
        }
        XCTAssertEqual(weeks.filter { $0.cutback == true }.count, 3)
        XCTAssertGreaterThanOrEqual(weeks.compactMap { $0.sessions.first { $0.type == "long" }?.km }.max() ?? 0, 15, "a half needs a 15 km+ long run")
        XCTAssertTrue(plan.meta!.warnings.isEmpty)
        // Paces from the 10K: VDOT about 40, intervals allowed, race on 11 April.
        XCTAssertEqual(try XCTUnwrap(plan.meta?.paces?.vdot), 40, accuracy: 1.5)
        XCTAssertEqual(plan.position(on: race, calendar: cal)?.phase, "taper")
        XCTAssertEqual(plan.position(on: monday.addingTimeInterval(9 * 86_400), calendar: cal)?.week, 2)
        XCTAssertTrue(weeks.flatMap(\.sessions).contains { $0.type == "intervals" })
        let raceSession = try XCTUnwrap(weeks.last?.sessions.first { $0.type == "race" })
        XCTAssertTrue(raceSession.structure?.contains("Predicted") == true)
    }

    func testTooSoonWarnsAndMovingSwapsDays() {
        let r = PlanRequest(goal: .marathon, raceDate: monday.addingTimeInterval(8 * 7 * 86_400), startDate: monday,
                            continuousMinutes: 40, runDays: [0, 2, 4, 6], longRunDay: 6, age: 30, restingHr: 67)
        var plan = PlanBuilder.build(r, calendar: cal)
        XCTAssertFalse(plan.meta!.warnings.isEmpty)
        // A marathon from 3 minutes of running, six months out: the plan says the long run falls short.
        let couch = PlanBuilder.build(PlanRequest(goal: .marathon, raceDate: monday.addingTimeInterval(25 * 7 * 86_400), startDate: monday,
                                                  continuousMinutes: 3, runDays: [1, 2, 4, 6], longRunDay: 6, age: 30, restingHr: 67), calendar: cal)
        XCTAssertTrue(couch.meta!.warnings.contains { $0.contains("long run only reaches") })
        let taperKm = couch.phases.last!.weeks.dropLast().compactMap(\.km).max()!   // race week holds the race itself
        let peakKm = couch.phases.first { $0.phase == "peak" }!.weeks.compactMap(\.km).max()!
        XCTAssertLessThan(taperKm, peakKm, "the taper is lighter than the peak")
        let before = plan.phases[0].weeks[0].sessions
        let longBefore = before.first { $0.type == "long" }!
        plan.move(phase: plan.phases[0].phase, week: 1, from: 6, to: 5)
        let after = plan.phases[0].weeks[0].sessions
        XCTAssertEqual(after.first { $0.type == "long" }?.day, 5)
        XCTAssertEqual(after.first { $0.title == longBefore.title }?.day, 5)
        // Round trip through JSON keeps everything, dates included.
        let back = try? TrainingPlan.decode(plan.encoded())
        XCTAssertEqual(back, plan)
    }

    func testRecalibrateMovesThePaces() throws {
        let r = PlanRequest(goal: .tenK, startDate: monday, continuousMinutes: 45, recentRace: RecentRace(distanceM: 5000, seconds: 30 * 60),
                            runDays: [1, 3, 5, 6], longRunDay: 6, style: .pace, age: 30, restingHr: 67)
        let plan = PlanBuilder.build(r, calendar: cal)
        let faster = PlanBuilder.recalibrate(plan, vdot: 40, fromWeek: 3)
        func easyPace(_ p: TrainingPlan, week: Int) -> Double? {
            p.phases.flatMap(\.weeks)[week - 1].sessions.first { $0.type == "easy" }?.workout?.blocks.first?.steps.first?.target?.paceFast
        }
        XCTAssertEqual(easyPace(faster, week: 1), easyPace(plan, week: 1), "past weeks untouched")
        XCTAssertLessThan(try XCTUnwrap(easyPace(faster, week: 4)), try XCTUnwrap(easyPace(plan, week: 4)))
        XCTAssertEqual(faster.meta?.paces?.vdot, 40)
    }
}

final class UnitsTests: XCTestCase {
    func testNamesInMiles() {
        XCTAssertEqual("Easy 6.5 km".inUnits(miles: true), "Easy 4 mi")
        XCTAssertEqual("Long 16 km, marathon-pace finish".inUnits(miles: true), "Long 9.9 mi, marathon-pace finish")
        XCTAssertEqual("3 × 1000 m".inUnits(miles: true), "3 × 1000 m")
        XCTAssertEqual("Easy 2.5 km".inUnits(miles: true), "Easy 1.6 mi")
        XCTAssertEqual("Easy 2.5 km".inUnits(miles: false), "Easy 2.5 km")
    }
}
