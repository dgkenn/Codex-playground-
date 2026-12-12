import Foundation
import XCTest
@testable import CoachCore

/// Power-led ease-off, runs from Apple Health, the morning brief. Synthetic data only.
final class CoachingExtrasTests: XCTestCase {
    /// A watch run whose heart rate settles at 90 + 0.3 × watts, 20 s behind the power.
    private func powerRun(_ startedAt: String, watts: [Double]) -> CompactSession {
        let plan = RunPlan(ceilingBpm: 165, floorBpm: 133, runMin: 5, reps: watts.count, walkMin: 1, warmupMin: 0)
        let coach = RunCoach(plan: plan, startedAt: DateParse.iso(startedAt)!)
        var hr = 110.0, d = 0.0
        for t in 0..<(watts.count * 420) {
            // Power follows the coach: the block's watts while running, 90 W walking.
            let running = coach.phase == .run
            let w = running ? watts[min(max(coach.rep - 1, 0), watts.count - 1)] : 90
            hr += ((90 + 0.3 * w) - hr) / 20
            d += running ? 2.3 : 1.4
            _ = coach.tick(t: Double(t), hr: hr, distanceM: d, powerW: w)
        }
        let t = watts.count * 420
        return coach.finish(t: Double(t))
    }

    func testPowerLineIsLearnedAndGivesCeilingWatts() throws {
        let runs = [powerRun("2026-12-01T12:00:00Z", watts: [200, 220, 240]),
                    powerRun("2026-12-04T12:00:00Z", watts: [210, 230, 250])]
        let m = try XCTUnwrap(PowerGuide.fit(runs))
        XCTAssertEqual(m.slope, 0.3, accuracy: 0.08)
        let w = try XCTUnwrap(PowerGuide.ceilingWatts(m, ceilingBpm: 165))
        // 162 = 90 + 0.3 W → 240 W, give or take the fit.
        XCTAssertEqual(w, 240, accuracy: 20)
        XCTAssertNil(PowerGuide.fit([]), "no power, no line")
    }

    func testRunningHotEarlyInABlockGetsOneEaseOff() {
        var plan = RunPlan(ceilingBpm: 165, floorBpm: 133, runMin: 4, reps: 2, walkMin: 1, warmupMin: 0)
        plan.ceilingWatts = 230
        let coach = RunCoach(plan: plan, startedAt: Date())
        var cues: [Cue] = []
        for t in 0..<200 {
            // Heart rate still low (it lags); power well over 230 from the start.
            cues += coach.tick(t: Double(t), hr: 125 + Double(t) * 0.1, distanceM: Double(t) * 2.5, powerW: 260)
        }
        let power = cues.filter { if case .easeOffPower = $0 { return true }; return false }
        XCTAssertEqual(power.count, 1, "once per block")
        if case let .easeOffPower(w, target) = power[0] { XCTAssertEqual(w, 260); XCTAssertEqual(target, 230) }
        XCTAssertEqual(power[0].spoken, "Ease off a little. This pace will take you over the ceiling.")
        // Without learned watts: no power cue.
        let plain = RunCoach(plan: RunPlan(ceilingBpm: 165, floorBpm: 133, runMin: 4, reps: 2, walkMin: 1, warmupMin: 0), startedAt: Date())
        var none: [Cue] = []
        for t in 0..<200 { none += plain.tick(t: Double(t), hr: 125, distanceM: Double(t) * 2.5, powerW: 260) }
        XCTAssertFalse(none.contains { if case .easeOffPower = $0 { return true }; return false })
    }

    func testAWorkoutFromHealthBecomesASession() throws {
        let start = DateParse.iso("2026-12-10T12:00:00Z")!
        var w = WorkoutSamples(start: start, end: start.addingTimeInterval(1800), sourceName: "Garmin Connect")
        for s in stride(from: 0, to: 1800, by: 3) {
            let t = start.addingTimeInterval(Double(s))
            let running = s >= 300 && s < 1500
            w.hr.append((t, running ? 150 : 115))
            w.distance.append((t, t.addingTimeInterval(3), running ? 3 * 2.6 : 3 * 1.4))
        }
        w.steps.append((start, start.addingTimeInterval(1800), 1800 * 2.6))
        let s = try XCTUnwrap(HealthImport.session(w))
        XCTAssertTrue(s.fromHealth)
        XCTAssertEqual(s.title, "Run: 30 min (Garmin Connect)")
        XCTAssertEqual(s.stats.runningS ?? 0, 1200, accuracy: 30)
        XCTAssertGreaterThan(s.stats.hrCoveragePct, 90)
        XCTAssertEqual(s.labels.filter { $0.label == "run" }.count, 1, "one continuous run, not flicker")
        XCTAssertEqual(s.stats.splits?.count, 2)
        let m = try XCTUnwrap(RunMetrics.of(s, restingHr: 67, hrMax: 187))
        XCTAssertNil(m.rung, "not a ladder step")
        XCTAssertEqual(try XCTUnwrap(m.beatsPerMile), 150.0 / 60 / 2.6 * 1609.344, accuracy: 30)
        // Round-trips as JSON, and is a duplicate of itself.
        let back = try CompactSession.decode(Data(s.json().utf8))
        XCTAssertTrue(back.fromHealth)
        XCTAssertTrue(HealthImport.isDuplicate(start.addingTimeInterval(120), of: [back]))
        XCTAssertFalse(HealthImport.isDuplicate(start.addingTimeInterval(3600), of: [back]))
        // Under five minutes: not a run worth keeping.
        XCTAssertNil(HealthImport.session(WorkoutSamples(start: start, end: start.addingTimeInterval(200), sourceName: "x")))
    }

    func testMorningBriefWords() throws {
        let json = """
        {"day":2,"title":"Run-walk","type":"run_walk","minutes":38}
        """
        let rw = try JSONDecoder().decode(PlanSession.self, from: Data(json.utf8))
        let plan = RunPlan(ceilingBpm: 165, floorBpm: 133, runMin: 4, reps: 5, walkMin: 2)
        let b = Brief.make(session: rw, plan: plan, readiness: .suppressed)
        XCTAssertEqual(b.title, "Today: run-walk, 5 × 4 min")
        XCTAssertTrue(b.body.contains("Blocks end at 165, walks to 133."))
        XCTAssertTrue(b.body.contains("no extra blocks"))
        XCTAssertEqual(Brief.make(session: nil, plan: plan).title, "Today: rest")
        XCTAssertTrue(Brief.make(session: rw, plan: plan).body.contains("Check in when you wake."))
    }
}
