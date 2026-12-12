import Foundation
import XCTest
@testable import CoachCore

/// The personal ceiling and floor. Synthetic data only.
final class HrLimitsTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testMaximumBySexAndObservation() {
        XCTAssertEqual(HrLimits.hrMax(age: 30, sex: .male, observed: nil).bpm, 187)
        XCTAssertEqual(HrLimits.hrMax(age: 30, sex: .female, observed: nil).bpm, 180)        // Gulati
        XCTAssertEqual(HrLimits.hrMax(age: 30, sex: .male, observed: 195).bpm, 195, "a real effort wins")
        XCTAssertEqual(HrLimits.hrMax(age: 30, sex: .male, observed: 179).bpm, 187, "a lower one does not")
    }

    func testPriorDependsOnAbilityAndStaysCautious() {
        let novice = HrLimits.estimate(age: 30, sex: .male, restingHr: 67, heartMeds: false, vdot: nil, continuousMinutes: 3,
                                       observedMax: nil, observations: [], now: now)
        let trained = HrLimits.estimate(age: 30, sex: .male, restingHr: 50, heartMeds: false, vdot: 55, continuousMinutes: 90,
                                        observedMax: nil, observations: [], now: now)
        XCTAssertEqual(novice.priorVt1, 137)                  // 67 + 0.58 × 120
        XCTAssertGreaterThan(trained.priorVt1, novice.priorVt1)
        XCTAssertEqual(novice.ceiling, (novice.vt1 - 4.5).rounded(), "half the ±9 below the estimate")
        XCTAssertEqual(novice.confidence, .low)
        let meds = HrLimits.estimate(age: 30, sex: .male, restingHr: 67, heartMeds: true, vdot: nil, continuousMinutes: 3,
                                     observedMax: nil, observations: [], now: now)
        XCTAssertLessThan(meds.ceiling, novice.ceiling, "more uncertainty, more caution")
    }

    func testEvidencePullsTheEstimateAndTightensIt() {
        let talks = (0..<4).map { i in LimitObservation(kind: "talk", at: now.addingTimeInterval(-Double(i) * 3 * 86_400), bpm: 160, sd: 4, note: "") }
        let e = HrLimits.estimate(age: 30, sex: .male, restingHr: 67, heartMeds: false, vdot: nil, continuousMinutes: 20,
                                  observedMax: nil, observations: talks, now: now)
        XCTAssertGreaterThan(e.vt1, 154); XCTAssertLessThan(e.vt1, 160)
        XCTAssertLessThan(e.vt1Sd, 3)
        XCTAssertEqual(e.confidence, .high)
        XCTAssertGreaterThan(e.ceiling, 152)
        // Old evidence counts less.
        let old = talks.map { LimitObservation(kind: $0.kind, at: $0.at.addingTimeInterval(-120 * 86_400), bpm: $0.bpm, sd: $0.sd, note: "") }
        let stale = HrLimits.estimate(age: 30, sex: .male, restingHr: 67, heartMeds: false, vdot: nil, continuousMinutes: 20,
                                      observedMax: nil, observations: old, now: now)
        XCTAssertGreaterThan(stale.vt1Sd, e.vt1Sd)
        // Guardrail: never above 87% of maximum.
        let high = (0..<6).map { _ in LimitObservation(kind: "talk", at: now, bpm: 180, sd: 3, note: "") }
        let capped = HrLimits.estimate(age: 30, sex: .male, restingHr: 67, heartMeds: false, vdot: nil, continuousMinutes: 20,
                                       observedMax: nil, observations: high, now: now)
        XCTAssertEqual(capped.ceiling, (0.87 * 187).rounded())
    }

    func testTalkTestsAnchorToTheRun() {
        let s = try! CompactSession.decode(Data("""
        {"schema_version":2,"started_at":"2027-01-10T10:00:00.000Z","t":[0,5],"hr":[150,158],
         "stats":{"durationS":1800,"hrBlocks":{"runBlocks":4,"blocksFull":4,"blocksCut":0,"runBlockTargetS":300,"runningS":1200,
           "longestRunBlockS":300,"walkS":200,"peakRunHr":158,"ceilingBpm":165,"floorBpm":133}}}
        """.utf8))
        let at = DateParse.iso("2027-01-10T10:45:00Z")!
        let obs = HrLimits.talkObservations([TalkEntry(answer: .hard, at: at)], sessions: [s], fallbackAnchor: 165)
        XCTAssertEqual(obs.first?.bpm, 152, "couldn't talk at the run's peak of 158 → VT1 below it")
        let far = HrLimits.talkObservations([TalkEntry(answer: .just, at: at.addingTimeInterval(5 * 86_400))], sessions: [s], fallbackAnchor: 165)
        XCTAssertEqual(far.first?.bpm, 165, "no run nearby: the ceiling of the day")
    }

    func testDriftOnASteadyRun() throws {
        // 40 minutes steady at 2.6 m/s; heart rate climbs 150 → 162 (8% drift): above VT1.
        var t: [Int] = [], hr: [Int?] = [], spd: [Int?] = []
        for i in 0..<480 { t.append(i * 5); hr.append(150 + 12 * i / 480); spd.append(26) }
        func json(_ h: [Int?]) -> String { "[" + h.map { $0.map(String.init) ?? "null" }.joined(separator: ",") + "]" }
        let s = try CompactSession.decode(Data("""
        {"schema_version":2,"started_at":"2027-01-10T10:00:00.000Z","stats":{"durationS":2400},"labels":[[0,"run"]],
         "t":\(json(t)),"hr":\(json(hr)),"spd":\(json(spd))}
        """.utf8))
        let obs = HrLimits.driftObservations([s])
        XCTAssertEqual(obs.count, 1)
        XCTAssertLessThan(obs[0].bpm, 156, "drifted: VT1 below the run's heart rate")
        // The same run with a flat heart rate: at or below VT1.
        let flat = try CompactSession.decode(Data("""
        {"schema_version":2,"started_at":"2027-01-11T10:00:00.000Z","stats":{"durationS":2400},"labels":[[0,"run"]],
         "t":\(json(t)),"hr":\(json(t.map { _ in 150 })),"spd":\(json(spd))}
        """.utf8))
        XCTAssertEqual(HrLimits.driftObservations([flat]).first?.bpm, 153)
    }

    func testFloorStartsOneBlockBelowAndTunes() {
        XCTAssertEqual(HrLimits.floor(ceiling: 158, runMin: 5, tune: 0, restingHr: 67, hrMax: 187), 130)   // 158 − 28.5
        XCTAssertEqual(HrLimits.floor(ceiling: 158, runMin: 1, tune: 0, restingHr: 67, hrMax: 187), 140)
        XCTAssertLessThanOrEqual(HrLimits.floor(ceiling: 150, runMin: 1, tune: 10, restingHr: 67, hrMax: 187), 135, "15 under the ceiling at least")

        func run(_ day: Int, ends: [String], walkS: Int) -> CompactSession {
            var labels = "[0,\"\"]", log = "", t = 0
            for e in ends {
                labels += ",[\(t),\"run\"],[\(t + 240),\"walk\"]"
                t += 240 + walkS
                log += "{\"t\":\(t),\"msg\":\"Run — block 2 (\(e))\"},"
            }
            labels += ",[\(t),\"run\"]"
            return try! CompactSession.decode(Data("""
            {"schema_version":2,"started_at":"2027-01-\(String(format: "%02d", day))T10:00:00.000Z","t":[0,5],"hr":[120,130],
             "stats":{"durationS":2000,"source":"watch","hrBlocks":{"runBlocks":4,"blocksFull":3,"blocksCut":1,"runBlockTargetS":240,
             "runningS":960,"longestRunBlockS":240,"walkS":400,"ceilingBpm":160,"floorBpm":130,"governedBy":"hr"}},
             "labels":[\(labels)],"log":[\(log.dropLast())]}
            """.utf8))
        }
        let stalling = [run(1, ends: ["going again", "going again", "recovered"], walkS: 190), run(3, ends: ["going again", "recovered", "recovered"], walkS: 190)]
        XCTAssertEqual(HrLimits.floorTune(stalling)?.delta, 2)
        let fine = [run(1, ends: ["recovered", "recovered", "recovered"], walkS: 90), run(3, ends: ["recovered", "recovered", "recovered"], walkS: 90)]
        XCTAssertNil(HrLimits.floorTune(fine))
    }

    func testDailyReadinessAndCycle() {
        XCTAssertEqual(HrLimits.daily(readiness: .suppressed, luteal: false).delta, -4)
        XCTAssertEqual(HrLimits.daily(readiness: .normal, luteal: true).delta, 2)
        XCTAssertNil(HrLimits.daily(readiness: .normal, luteal: false).why)
        XCTAssertTrue(HrLimits.isLuteal(lastPeriodStart: now.addingTimeInterval(-20 * 86_400), now: now))
        XCTAssertFalse(HrLimits.isLuteal(lastPeriodStart: now.addingTimeInterval(-5 * 86_400), now: now))
    }

    func testBookUsesTheEstimateOnlyWhenAutomatic() {
        let book = CoachBook()
        book.updateLimits(sessions: [], vdot: nil, now: now)
        XCTAssertNotNil(book.state.limits)
        XCTAssertEqual(book.ceilingBpm, 165, "by hand until the runner chooses automatic")
        var p = book.state.profile; p.limitsAuto = true; book.setProfile(p)
        XCTAssertEqual(book.ceilingBpm, book.state.limits!.ceiling)
        XCTAssertLessThanOrEqual(book.plan(now: now).floorBpm, book.plan(now: now).ceilingBpm - 15)
    }

    func testDfaAlpha1() {
        var rng = SeededGenerator(seed: 42)
        func gauss() -> Double {
            let u = Double.random(in: 0.0001..<1, using: &rng), v = Double.random(in: 0..<1, using: &rng)
            return (-2 * log(u)).squareRoot() * cos(2 * .pi * v)
        }
        // Uncorrelated beat-to-beat noise: α1 ≈ 0.5 (heavy exercise). A random walk: α1 ≈ 1.5.
        let white = (0..<300).map { _ in 600 + 15 * gauss() }
        let a = Dfa.alpha1(white)!
        XCTAssertEqual(a, 0.5, accuracy: 0.2)
        var x = 800.0
        let walk = (0..<300).map { _ -> Double in x += 4 * gauss(); x = min(1100, max(500, x)); return x }
        XCTAssertGreaterThan(Dfa.alpha1(walk)!, 1.1)
        // Too many artifacts: no answer.
        var bad = white
        for i in stride(from: 0, to: 300, by: 10) { bad[i] = 2500 }
        XCTAssertNil(Dfa.alpha1(bad))
    }
}

/// Repeatable noise for tests (SplitMix64).
struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
