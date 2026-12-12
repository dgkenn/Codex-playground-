import Foundation
import XCTest
@testable import CoachCore

final class HomeGuideTests: XCTestCase {
    /// Simulate a run/walk session from the front door; return when the turn came and the distances.
    private func session(rise: Double) -> (turnT: Double?, soonT: Double?, outAtTurn: Double, total: Double, cooldownStartT: Double?) {
        let plan = RunPlan(ceilingBpm: 160, floorBpm: 130, runMin: 4, reps: 5, walkMin: 2, warmupMin: 5)
        let coach = RunCoach(plan: plan, startedAt: Date(timeIntervalSince1970: 1_800_000_000))
        coach.homeGuide = HomeGuide(cooldownS: 300)
        var d = 0.0, hr = 110.0, turnT: Double?, soonT: Double?, outAtTurn = 0.0, cool: Double?
        for t in 0...4000 {
            let running = coach.phase == .run
            // Heart rate climbs while running; with ceilingHit it reaches the ceiling after ~2.5 min.
            hr = running ? min(175, hr + rise) : max(100, hr - 0.6)
            d += running ? 2.5 : (coach.phase == .cooldown ? 1.4 : 1.4)
            for c in coach.tick(t: Double(t), hr: hr, distanceM: d) {
                if case .turnAround(let soon) = c {
                    if soon { soonT = Double(t) } else { turnT = Double(t); outAtTurn = d }
                }
            }
            if coach.phase == .cooldown, cool == nil { cool = Double(t) }
            if let c = cool, Double(t) >= c + 300 { break }
        }
        return (turnT, soonT, outAtTurn, d, cool)
    }

    func testTurnsAtTheHalfOfTheDistance() throws {
        // Blocks that run full (0.12 bpm/s), some cut and made up with extra blocks (0.2), all cut short (0.33).
        for rise in [0.12, 0.2, 0.33] {
            let r = session(rise: rise)
            let turn = try XCTUnwrap(r.turnT, "rise \(rise)")
            XCTAssertNotNil(r.soonT); XCTAssertLessThan(r.soonT!, turn)
            // Turning at the half means the way back equals the way out: within 10%.
            XCTAssertEqual(r.outAtTurn, r.total / 2, accuracy: r.total * 0.1, "rise \(rise)")
        }
    }

    func testSpokenLines() {
        XCTAssertEqual(Cue.turnAround(soon: false).spoken, "Halfway. Turn around and head home.")
        XCTAssertEqual(Cue.turnAround(soon: true).spoken, "Turn around in about two minutes.")
    }
}

final class RunSummaryTests: XCTestCase {
    private func run(_ day: Int, speed: Double, hrRun: Double) -> CompactSession {
        let c = RunCoach(plan: RunPlan(ceilingBpm: 170, floorBpm: 130, runMin: 4, reps: 4, walkMin: 1, warmupMin: 0),
                         startedAt: Date(timeIntervalSince1970: 1_800_000_000 + Double(day) * 86_400))
        var hr = 120.0, d = 0.0
        for t in 0...1500 {
            let running = c.phase == .run
            hr = running ? min(hrRun, hr + 0.3) : max(115, hr - 0.7)
            d += running ? speed : 1.4
            _ = c.tick(t: Double(t), hr: hr, distanceM: d)
        }
        return c.finish(t: 1500)
    }

    func testComparesWithTheRunsBefore() throws {
        let history = (0..<5).map { run($0, speed: 2.3, hrRun: 158) }
        let today = run(6, speed: 2.5, hrRun: 150)
        let s = try XCTUnwrap(RunSummary.make(today, history: history + [today], restingHr: 67, hrMax: 187))
        XCTAssertEqual(s.comparedWith, 5)
        let bpm = try XCTUnwrap(s.heart.first { $0.key == "bpm" })
        XCTAssertEqual(bpm.better, true, "faster at a lower heart rate: fewer beats per mile")
        XCTAssertNotNil(s.heart.first { $0.key == "avgHr" }?.average)
        XCTAssertTrue(s.story.first?.contains("fewer heartbeats") == true)
        XCTAssertEqual(s.headline.first?.key, "distance")
        // The first run ever: no comparisons, no arrows.
        let first = try XCTUnwrap(RunSummary.make(history[0], history: history, restingHr: 67, hrMax: 187))
        XCTAssertEqual(first.comparedWith, 0)
        XCTAssertNil(first.heart.first { $0.key == "bpm" }?.better)
    }
}

final class DataExportTests: XCTestCase {
    func testLayoutAndBlobIds() throws {
        XCTAssertEqual(DataExport.gitBlobSha(Data("hello\n".utf8)), "ce013625030ba8dba906f756967f9e9ca394464a")
        let c = RunCoach(plan: RunPlan(ceilingBpm: 160, floorBpm: 130, runMin: 1, reps: 2, walkMin: 1, warmupMin: 0),
                         startedAt: Date(timeIntervalSince1970: 1_800_000_000))
        for t in 0...400 { _ = c.tick(t: Double(t), hr: 140, distanceM: Double(t) * 2) }
        let s = c.finish(t: 400)
        let files = DataExport.files(runs: [s], book: CoachBookState(), plan: nil, phoneLog: "a\nb", watchLog: "w", app: ["version": "0.11"])
        let paths = files.map(\.path)
        XCTAssertTrue(paths.contains(DataExport.runPath(s)))
        XCTAssertTrue(DataExport.runPath(s).hasPrefix("runs/2027/"))
        XCTAssertTrue(paths.contains("index.json")); XCTAssertTrue(paths.contains("state/coach.json"))
        XCTAssertTrue(paths.contains("diagnostics/watch.log"))
        let run = try XCTUnwrap(files.first { $0.path == DataExport.runPath(s) })
        XCTAssertEqual(try CompactSession.decode(run.data).startedAt, s.startedAt)
        // The coach's state reads back with ISO dates.
        let coach = try XCTUnwrap(files.first { $0.path == "state/coach.json" })
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        XCTAssertNoThrow(try dec.decode(CoachBookState.self, from: coach.data))
    }
}

final class SummaryFormatTests: XCTestCase {
    func testPaceShowsPerMile() {
        let m = SummaryMetric(key: "pace", title: "Avg pace", value: 500, average: nil, lowerIsBetter: true, format: .pace)
        XCTAssertEqual(m.text(500, miles: true), "13:25")        // 500 s/km = 13:25/mi
        XCTAssertEqual(m.text(500, miles: false), "8:20")
    }
}
