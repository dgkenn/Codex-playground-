import Foundation
import XCTest
@testable import CoachCore

final class HistoryAnalysisTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; c.firstWeekday = 2; return c }()
    /// Saturday 12 Dec 2026, 12:00 UTC.
    let now = Date(timeIntervalSince1970: 1_797_076_800)

    /// A continuous run another app wrote to Health: `km` at `paceMinKm`, `daysAgo` at 07:00.
    private func healthRun(daysAgo: Int, km: Double, paceMinKm: Double, app: String = "Strava", hr: Double = 150) -> CompactSession {
        let start = cal.startOfDay(for: now.addingTimeInterval(-Double(daysAgo) * 86_400)).addingTimeInterval(7 * 3600)
        let secs = km * paceMinKm * 60, mps = km * 1000 / secs
        var w = WorkoutSamples(start: start, end: start.addingTimeInterval(secs), sourceName: app, totalDistanceM: km * 1000)
        var t = 0.0
        while t < secs {
            let e = min(secs, t + 10)
            w.distance.append((start.addingTimeInterval(t), start.addingTimeInterval(e), mps * (e - t)))
            w.speed.append((start.addingTimeInterval(t), mps))
            w.hr.append((start.addingTimeInterval(t), hr + 10 * t / secs))
            t = e
        }
        return HealthImport.session(w)!
    }

    func testAnIntermediateRunnerIsReadCorrectly() throws {
        // Six weeks: Tue 6 km, Thu 6 km, Sun long (10→14 km), all at 6:00/km, from Strava and Nike.
        var runs: [CompactSession] = []
        for wk in 0..<6 {
            let base = 6 + wk * 7   // Sunday of each week, counting back from last Sunday (6 days before Sat)
            runs.append(healthRun(daysAgo: base, km: 14 - Double(wk) * 0.8, paceMinKm: 6.0, app: "Nike Run Club"))
            runs.append(healthRun(daysAgo: base + 3, km: 6, paceMinKm: 6.0))
            runs.append(healthRun(daysAgo: base + 5, km: 6, paceMinKm: 6.0))
        }
        let h = try XCTUnwrap(HistoryAnalysis.analyze(runs, now: now, calendar: cal))
        XCTAssertEqual(h.runs, 18)
        XCTAssertEqual(h.sources, ["Nike Run Club", "Strava"])
        XCTAssertEqual(h.runDays, [1, 3, 6], "Tue, Thu, Sun")
        XCTAssertEqual(h.longRunDay, 6)
        XCTAssertEqual(h.longestKm, 14, accuracy: 0.1)
        XCTAssertEqual(h.weeklyKm, 25, accuracy: 1.5)
        XCTAssertEqual(h.runsPerWeek, 3, accuracy: 0.01)
        XCTAssertEqual(h.continuousMinutes, 84, accuracy: 1)
        // 6:00/km for 14 km is an easy run: VDOT from it is a floor, around 32-36.
        let v = try XCTUnwrap(h.vdot)
        XCTAssertGreaterThan(v, 30); XCTAssertLessThan(v, 40); XCTAssertFalse(h.vdotFromVo2max)
        XCTAssertEqual(h.suggestedGoal, .tenK, "25 km a week, 14 km long: a 10K next (half needs 28+ km a week)")
        XCTAssertEqual(h.observedMaxHr ?? 0, 160, accuracy: 1)
        XCTAssertTrue(h.lines.first!.contains("from Nike Run Club and Strava"))
    }

    func testABeginnerGetsStartRunning() throws {
        // Run-walk: 2.5 km in 25 min with a speed series that is mostly walking.
        let start = now.addingTimeInterval(-3 * 86_400)
        var w = WorkoutSamples(start: start, end: start.addingTimeInterval(1500), sourceName: "Runna", totalDistanceM: 2500)
        for k in 0..<150 {
            let running = (k / 12) % 2 == 0 && k % 12 < 9   // 90 s running, then walking
            let mps = running ? 2.3 : 1.4
            w.speed.append((start.addingTimeInterval(Double(k) * 10), mps))
            w.distance.append((start.addingTimeInterval(Double(k) * 10), start.addingTimeInterval(Double(k + 1) * 10), mps * 10))
        }
        let h = try XCTUnwrap(HistoryAnalysis.analyze([HealthImport.session(w)!], now: now, calendar: cal))
        XCTAssertLessThan(h.continuousMinutes, 2)
        XCTAssertEqual(h.suggestedGoal, .startRunning)
        XCTAssertTrue(h.runDays.isEmpty, "one run is not a habit")
    }

    func testNoRunsButVo2maxStillGivesPaces() throws {
        let h = try XCTUnwrap(HistoryAnalysis.analyze([], vo2max: 45, now: now, calendar: cal))
        XCTAssertTrue(h.vdotFromVo2max)
        XCTAssertEqual(h.vdot ?? 0, 38.25, accuracy: 0.01)
        XCTAssertEqual(h.effort?.distanceM, 5000)
        XCTAssertNil(HistoryAnalysis.analyze([], now: now, calendar: cal))
    }

    func testOldRunsAreIgnored() {
        XCTAssertNil(HistoryAnalysis.analyze([healthRun(daysAgo: 90, km: 10, paceMinKm: 5)], now: now, calendar: cal))
    }

    func testSuggestedWeeksGrowTheLongRunSafely() {
        XCTAssertEqual(HistoryAnalysis.suggestedWeeks(goal: .marathon, insight: nil), 30, "from nothing: the longest allowed")
        var h = HistoryAnalysis.analyze([], vo2max: 45, now: now, calendar: cal)!
        h.longestKm = 18
        XCTAssertEqual(HistoryAnalysis.suggestedWeeks(goal: .marathon, insight: h), 19, "14 km to grow + 3 taper + 2")
        XCTAssertEqual(HistoryAnalysis.suggestedWeeks(goal: .fiveK, insight: h), 8, "already there: the usual 8")
    }
}
