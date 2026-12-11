import Foundation
import XCTest
@testable import CoachCore

final class RunCoachTests: XCTestCase {
    let plan = RunPlan(ceilingBpm: 165, floorBpm: 133, runMin: 4, reps: 2, walkMin: 2, warmupMin: 5)

    /// A synthetic athlete: heart rate climbs while running, falls while walking. Speed 2.2 m/s running,
    /// 1.5 walking.
    private func simulate(_ coach: RunCoach, seconds: Int, hrDuringRun: (Double) -> Double = { 130 + $0 / 10 },
                          dropOut: ClosedRange<Int>? = nil) -> [(Int, Cue)] {
        var cues: [(Int, Cue)] = []
        var dist = 0.0
        var hr = 110.0
        for s in 0...seconds {
            let running = coach.phase == .run
            dist += running ? 2.2 : 1.5
            if running { hr = min(hrDuringRun(coach.phaseElapsed), 200) } else { hr = max(120, hr - 0.6) }
            let reading: Double? = dropOut.map { $0.contains(s) } == true ? nil : hr
            for c in coach.tick(t: Double(s), hr: reading, distanceM: dist) { cues.append((s, c)) }
        }
        return cues
    }

    func testFullSessionCuesAndFile() throws {
        let coach = RunCoach(plan: plan, startedAt: Date(timeIntervalSince1970: 1_765_000_000))
        let cues = simulate(coach, seconds: 1200)
        let runs = cues.filter { if case .run = $0.1 { return true }; return false }
        XCTAssertEqual(runs.count, 2, "\(cues)")
        XCTAssertGreaterThanOrEqual(runs.first!.0, 300, "not before the 5-minute warm-up")
        XCTAssertTrue(cues.contains { if case .cooldown = $0.1 { return true }; return false })

        let s = coach.finish(t: 1200)
        XCTAssertEqual(s.schemaVersion, 2)
        XCTAssertEqual(s.title, "Run-walk: 2 blocks of up to 4 min")
        XCTAssertEqual(s.stepS, 5)
        XCTAssertEqual(s.t.count, s.hr.count)
        XCTAssertEqual(s.t.count, s.spd.count)
        XCTAssertEqual(s.t.count, 241)
        XCTAssertEqual(s.labels.first, SessionLabel(t: 0, label: ""))
        XCTAssertEqual(s.labels.map(\.label), ["", "run", "walk", "run", "walk"])
        XCTAssertEqual(s.stats.hrBlocks?.runBlocks, 2)
        XCTAssertEqual(s.stats.hrBlocks?.blocksFull, 2)
        XCTAssertEqual(s.stats.hrBlocks?.endedBy, "reps")
        XCTAssertEqual(s.stats.hrCoveragePct, 100)
        // Running at 2.2 m/s reads 22 (decimetres per second), as session-format.js stores it.
        let runAt = s.labels[1].t / 5 + 10
        XCTAssertEqual(s.spd[runAt], 22)
        XCTAssertTrue(s.log.contains { $0.msg.hasPrefix("Run — block 1") })

        // The JSON is the web app's: snake_case header keys, [t, label] pairs, nulls in arrays.
        let json = s.json()
        XCTAssertTrue(json.contains("\"schema_version\":2"))
        XCTAssertTrue(json.contains("\"labels\":[[0,\"\"],["))
        XCTAssertEqual(try CompactSession.decode(Data(json.utf8)), s)
    }

    func testSkipWarmupStartsTheFirstBlockNow() {
        let coach = RunCoach(plan: plan, startedAt: Date())
        _ = simulate(coach, seconds: 40)
        XCTAssertEqual(coach.phase, .warmup)
        XCTAssertTrue(coach.skipWarmup())
        let cues = coach.tick(t: 41, hr: 110, distanceM: 70)
        XCTAssertEqual(cues, [.run(rep: 1, of: 2, extra: false)])
        XCTAssertFalse(coach.skipWarmup(), "only the warm-up")
        XCTAssertEqual(coach.finish(t: 50).stats.hrBlocks?.warmupSkippedAtS, 41)
    }

    func testNoWarmupWhenThePlanHasNone() {
        var p = plan
        p.warmupMin = 0
        let coach = RunCoach(plan: p, startedAt: Date())
        XCTAssertEqual(coach.tick(t: 0, hr: 100, distanceM: 0), [.run(rep: 1, of: 2, extra: false)])
    }

    func testEaseOffOncePerBlockNearTheCeiling() {
        let coach = RunCoach(plan: plan, startedAt: Date(), lagS: 0)
        // 161 within 30 s of the block: inside the 5 bpm warning band, under the ceiling.
        let cues = simulate(coach, seconds: 700, hrDuringRun: { $0 < 30 ? 140 : 161 })
        let eases = cues.filter { if case .easeOff = $0.1 { return true }; return false }
        XCTAssertEqual(eases.count, 2, "one per block: \(eases)")
    }

    func testHeartRateLostAndBackAreSaidOnce() {
        let coach = RunCoach(plan: plan, startedAt: Date())
        let cues = simulate(coach, seconds: 120, dropOut: 30...80).map(\.1)
        XCTAssertEqual(cues.filter { $0 == .hrLost }.count, 1)
        XCTAssertEqual(cues.filter { $0 == .hrBack }.count, 1)
        let s = coach.finish(t: 120)
        XCTAssertLessThan(s.stats.hrCoveragePct, 100)
        XCTAssertTrue(s.hr.contains(nil))
        XCTAssertTrue(s.json().contains("null"))
    }

    func testPlanIsClampedToSaneValues() {
        let p = RunPlan(ceilingBpm: 400, floorBpm: 300, runMin: 0, reps: 0, walkMin: 99, warmupMin: -3).clamped()
        XCTAssertEqual(p.ceilingBpm, 200)
        XCTAssertEqual(p.floorBpm, 190)
        XCTAssertEqual(p.runMin, 0.5)
        XCTAssertEqual(p.reps, 1)
        XCTAssertEqual(p.walkMin, 10)
        XCTAssertEqual(p.warmupMin, 0)
        XCTAssertEqual(RunPlan.standard.summary, "5 × 4 min · 165 / 133")
    }

    func testDiagnosticsLogKeepsTheNewest() {
        let log = DiagnosticsLog(capacity: 3)
        for i in 0..<5 { log.record("t", "event \(i)") }
        XCTAssertEqual(log.snapshot().count, 3)
        XCTAssertTrue(log.snapshot().last!.hasSuffix("event 4"))
    }
}

final class SessionStoreTests: XCTestCase {
    func testSaveListPruneAndRejectGarbage() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("store-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SessionStore(directory: dir, keep: 2)
        let plan = RunPlan.standard
        for day in 0..<3 {
            let coach = RunCoach(plan: plan, startedAt: Date(timeIntervalSince1970: 1_765_000_000 + Double(day) * 86_400))
            for s in 0...30 { _ = coach.tick(t: Double(s), hr: 110, distanceM: Double(s) * 1.5) }
            try store.save(coach.finish(t: 30))
        }
        let all = store.all()
        XCTAssertEqual(all.count, 2, "kept the newest two")
        XCTAssertGreaterThan(all[0].startedAt, all[1].startedAt, "newest first")
        XCTAssertThrowsError(try store.saveRaw(Data("not a session".utf8)))
        store.delete(all[0])
        XCTAssertEqual(store.all().count, 1)
    }
}

final class RunDisplayTests: XCTestCase {
    let plan = RunPlan(ceilingBpm: 165, floorBpm: 133, runMin: 5, reps: 4, walkMin: 2, warmupMin: 5)

    func testRunBlockCountsDownAndFillsTheRing() {
        let d = RunDisplay.make(phase: .run, rep: 2, phaseElapsed: 166, hr: 152, plan: plan, paused: false)
        XCTAssertEqual(d.title, "RUN 2 of 4")
        XCTAssertEqual(d.clock, "2:14")
        XCTAssertEqual(d.clockCaption, "left in block")
        XCTAssertEqual(d.progress, 166.0 / 300, accuracy: 1e-9)
        XCTAssertEqual(d.pills, [.done, .current, .todo, .todo])
        XCTAssertEqual(d.zone, .steady)
    }

    func testWalkRingFollowsHeartRateToTheFloor() {
        let top = RunDisplay.make(phase: .walk, rep: 2, phaseElapsed: 10, hr: 165, plan: plan, paused: false)
        let half = RunDisplay.make(phase: .walk, rep: 2, phaseElapsed: 30, hr: 149, plan: plan, paused: false)
        XCTAssertEqual(top.progress, 0, accuracy: 1e-9)
        XCTAssertEqual(half.progress, 0.5, accuracy: 1e-9)
        XCTAssertEqual(half.clockCaption, "walking · to 133")
        XCTAssertEqual(half.pills, [.done, .done, .todo, .todo])
    }

    func testWarmupExtraBlocksZonesAndPause() {
        XCTAssertEqual(RunDisplay.make(phase: .warmup, rep: 0, phaseElapsed: 60, hr: 100, plan: plan, paused: false).clock, "4:00")
        XCTAssertEqual(RunDisplay.make(phase: .warmup, rep: 0, phaseElapsed: 320, hr: 140, plan: plan, paused: false).clockCaption, "first block at")
        let extra = RunDisplay.make(phase: .run, rep: 5, phaseElapsed: 0, hr: nil, plan: plan, paused: false)
        XCTAssertEqual(extra.title, "EXTRA 1")
        XCTAssertEqual(extra.pills.count, 5)
        XCTAssertEqual(extra.zone, .unknown)
        XCTAssertEqual(RunDisplay.zone(hr: 161, floor: 133, ceiling: 165), .near)
        XCTAssertEqual(RunDisplay.zone(hr: 165, floor: 133, ceiling: 165), .over)
        XCTAssertEqual(RunDisplay.zone(hr: 130, floor: 133, ceiling: 165), .recovered)
        XCTAssertEqual(RunDisplay.make(phase: .run, rep: 1, phaseElapsed: 10, hr: 140, plan: plan, paused: true).title, "PAUSED")
    }
}
