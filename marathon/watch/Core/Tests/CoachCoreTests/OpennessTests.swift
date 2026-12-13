import Foundation
import XCTest
@testable import CoachCore

final class OpennessTests: XCTestCase {
    func testEveryShownMetricIsExplained() {
        for k in ["avgHr", "maxHr", "easy", "bpm", "hrr", "drift", "full", "wpb", "cadence", "load", "distance", "pace", "ceiling"] {
            let i = MetricInfo.of(k)
            XCTAssertFalse(i.how.isEmpty, k); XCTAssertFalse(i.inputs.isEmpty, k); XCTAssertFalse(i.caveat.isEmpty, k)
        }
        XCTAssertTrue(MetricInfo.confidence(hrCoveragePct: 40, comparedWith: 5, needsHr: true).hasPrefix("Low"))
        XCTAssertTrue(MetricInfo.confidence(hrCoveragePct: 99, comparedWith: 1, needsHr: true).hasPrefix("Building"))
        XCTAssertEqual(MetricInfo.confidence(hrCoveragePct: 99, comparedWith: 8, needsHr: true), "High.")
    }

    func testResponseProgressesHoldsOrAbsorbs() {
        let good = TrainingResponse.assess(done: 11, planned: 12, beatsPerMile: [1500, 1490, 1460, 1440], drift: [6, 5, 5, 4], readinessLow: false)
        XCTAssertEqual(good.verdict, .progress); XCTAssertEqual(good.factor, 1.05)
        let flat = TrainingResponse.assess(done: 10, planned: 12, beatsPerMile: [1500, 1500, 1505, 1500], drift: [5, 5, 5, 5], readinessLow: false)
        XCTAssertEqual(flat.verdict, .hold)
        let tired = TrainingResponse.assess(done: 6, planned: 12, beatsPerMile: [], drift: [], readinessLow: true)
        XCTAssertEqual(tired.verdict, .absorb)
        let s = [PlanSession(day: 6, title: "Long run", type: "long", minutes: 100), PlanSession(day: 2, title: "Run/walk", type: "run_walk", minutes: 30)]
        let p = TrainingResponse.apply(s, factor: 1.05)
        XCTAssertEqual(p[0].minutes, 105); XCTAssertEqual(p[1].minutes, 30, "run/walk follows the ladder, not this")
    }

    func testRacePlanIsEvenEffortWithCaps() {
        let segs = RacePacing.plan(distanceM: 42195, vdot: 45, hrMax: 190)
        XCTAssertEqual(segs.first?.fromM, 0); XCTAssertEqual(segs.last?.toM, 42195)
        XCTAssertGreaterThan(segs[0].paceSecKm, segs[2].paceSecKm, "first stretch a touch slower")
        XCTAssertEqual(segs[1].hrCap, 160, "84% of 190")
        XCTAssertNil(segs.last?.hrCap, "the end is raced")
        let total = segs.reduce(0) { $0 + ($1.toM - $1.fromM) / 1000 * $1.paceSecKm }
        XCTAssertEqual(total, Daniels.raceSeconds(vdot: 45, distanceM: 42195), accuracy: 120, "within two minutes of the predicted time")
        let w = RacePacing.workout(segs, name: "Marathon")
        XCTAssertEqual(w.blocks.count, segs.count)
    }

    func testCalendarAndLiveMessages() {
        let plan = PlanBuilder.build(PlanRequest(goal: .tenK, raceDate: Date().addingTimeInterval(12 * 7 * 86_400), startDate: Date(),
                                                 continuousMinutes: 40, runDays: [1, 3, 6], longRunDay: 6, age: 30, restingHr: 60))
        let ics = PlanCalendar.ics(plan, from: Date(), miles: true)
        XCTAssertTrue(ics.hasPrefix("BEGIN:VCALENDAR")); XCTAssertTrue(ics.contains("BEGIN:VEVENT")); XCTAssertTrue(ics.hasSuffix("END:VCALENDAR\r\n"))
        XCTAssertEqual(ics.components(separatedBy: "BEGIN:VEVENT").count, ics.components(separatedBy: "END:VEVENT").count)
        let t = LiveTrack.newTopic()
        XCTAssertEqual(t.count, 30); XCTAssertNotEqual(t, LiveTrack.newTopic())
        let m = LiveTrack.message(phase: "run", rep: 2, reps: 5, distanceM: 3218.7, hr: 148, elapsedS: 1500, lat: 42.36, lon: -71.1, miles: true)
        XCTAssertEqual(m.body, "Running, block 2 of 5 · 2.00 mi in 25 min · heart 148")
        XCTAssertTrue(m.click!.contains("ll=42.36000,-71.10000"))
    }
}
