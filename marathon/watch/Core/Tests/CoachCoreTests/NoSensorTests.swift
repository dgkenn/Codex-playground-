import Foundation
import XCTest
@testable import CoachCore

/// Runners without a heart-rate monitor: the run still works, on the clock and by feel.
final class NoSensorTests: XCTestCase {
    private func run(withHr: Bool = false) -> (CompactSession, [Cue], RunCoach) {
        let plan = RunPlan(ceilingBpm: 160, floorBpm: 130, runMin: 2, reps: 3, walkMin: 1, warmupMin: 1)
        let c = RunCoach(plan: plan, startedAt: Date(timeIntervalSince1970: 1_797_060_600))
        var cues: [Cue] = []
        for t in 0...900 {
            let a = Double(t) / 600 * 2 * .pi
            c.location(t: Double(t), lat: 42.36 + 0.003 * sin(a), lon: -71.1 + 0.004 * cos(a), accuracyM: 5)
            cues += c.tick(t: Double(t), hr: withHr && t > 120 ? 140 : nil, distanceM: Double(t) * 2.2)
            if c.phase == .cooldown { break }
        }
        return (c.finish(t: Double(c.lastT) + 60), cues, c)
    }

    func testRunsOnTheClockAndSaysSoOnce() {
        let (s, cues, c) = run()
        XCTAssertTrue(c.noSensor)
        XCTAssertEqual(cues.filter { $0 == .noSensor }.count, 1)
        XCTAssertFalse(cues.contains(.hrLost), "no 'heart rate lost' for a runner who never had one")
        XCTAssertEqual(cues.filter { $0 == .talkCheck }.count, 3, "one talk check per run block")
        let hb = s.stats.hrBlocks!
        XCTAssertEqual(hb.runBlocks, 3)
        XCTAssertNotEqual(hb.governedBy, "hr")
        XCTAssertTrue(Progression.talkTestApplies(hb), "the watch always asks the talk test without a sensor")
        XCTAssertEqual(Set(RouteHeart.stretches(s).map(\.zone)), [.running, .walking])
    }

    func testJudgedByFeelSoTheLadderStillMoves() {
        var (s, _, _) = run()
        s.effort = Effort(rpe: 5, talk: .easy)
        XCTAssertEqual(Progression.judgeByFeel(s.stats.hrBlocks, effort: s.effort)?.verdict, .advance)
        s.effort = Effort(rpe: 8, talk: .just)
        XCTAssertEqual(Progression.judgeByFeel(s.stats.hrBlocks, effort: s.effort)?.verdict, .repeat)
        XCTAssertNil(Progression.judgeByFeel(s.stats.hrBlocks, effort: nil), "no rating, no verdict")
        let book = CoachBook()
        book.setRung(Ladder.index(of: s.plan) ?? 0)
        s.effort = Effort(rpe: 5, talk: .easy)
        XCTAssertNotNil(book.apply(s), "a sensorless run is judged")
    }

    func testASensorThatArrivesLateTakesOver() {
        let (_, cues, c) = run(withHr: true)
        XCTAssertTrue(cues.contains(.noSensor))
        XCTAssertTrue(cues.contains(.hrBack))
        XCTAssertFalse(c.noSensor)
    }
}
