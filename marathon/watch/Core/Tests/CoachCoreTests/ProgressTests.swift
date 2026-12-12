import Foundation
import XCTest
@testable import CoachCore

/// Progress metrics from synthetic sessions (never a real run: the repo is public).
final class ProgressTests: XCTestCase {
    /// A run/walk session: 5-min walk warm-up, `reps` × (`runS` run, 90 s walk), 5-min cool-down.
    /// Heart rate climbs to `peak` in each run, falls 1 bpm per second in walks (to 100); speed `runMs` m/s.
    private func session(_ startedAt: String, reps: Int = 5, runS: Int = 240, peak: Int = 155, runMs: Double = 2.2,
                         walkDrop: Int = 1, source: String = "web") -> String {
        var t: [Int] = [], hr: [Int?] = [], spd: [Int?] = [], labels: [String] = ["[0,\"\"]"]
        var clock = 0, h = 100
        func walk(_ secs: Int) {
            for _ in stride(from: 0, to: secs, by: 5) {
                t.append(clock); hr.append(h); spd.append(14); clock += 5; h = max(100, h - 5 * walkDrop)
            }
        }
        walk(300)
        for _ in 0..<reps {
            labels.append("[\(clock),\"run\"]")
            for k in stride(from: 0, to: runS, by: 5) {
                t.append(clock); h = 120 + (peak - 120) * k / runS; hr.append(h); spd.append(Int((runMs * 10).rounded())); clock += 5
            }
            labels.append("[\(clock),\"walk\"]")
            walk(90)
        }
        walk(300)
        func list(_ xs: [Int?]) -> String { "[" + xs.map { $0.map(String.init) ?? "null" }.joined(separator: ",") + "]" }
        return """
        {"schema_version":2,"started_at":"\(startedAt)","title":"Run-walk: \(reps) blocks of up to \(runS / 60) min",
         "stats":{"durationS":\(clock),"distanceM":4000,"hrCoveragePct":100,"source":"\(source)",
           "splits":[{"n":1,"atS":900,"tookS":900,"paceSecKm":560}],
           "hrBlocks":{"runBlocks":\(reps),"blocksPlanned":\(reps),"blocksFull":\(reps),"blocksCut":0,"runBlockTargetS":\(runS),
             "runningS":\(reps * runS),"longestRunBlockS":\(runS),"walkS":\(reps * 90),"peakRunHr":\(peak),"ceilingBpm":165,"floorBpm":133}},
         "step_s":5,"t0":0,"t":\(list(t)),"hr":\(list(hr)),"spd":\(list(spd)),"grd":[],"acc":[],
         "labels":[\(labels.joined(separator: ","))],"route":[],"log":[]}
        """
    }

    private func decode(_ json: String) throws -> CompactSession { try CompactSession.decode(Data(json.utf8)) }

    func testOneRunsNumbers() throws {
        let s = try decode(session("2026-12-01T12:00:00Z"))
        let m = try XCTUnwrap(RunMetrics.of(s, restingHr: 67, hrMax: 187))
        XCTAssertEqual(m.runningS, 1200)
        XCTAssertEqual(m.longestBlockS, 240)
        XCTAssertEqual(m.rung.map { Ladder.rungs[$0].reps }, 5)
        // Mean run HR ≈ 137 over 2.2 m/s: about 1,670 beats a mile.
        let bpm = try XCTUnwrap(m.beatsPerMile)
        XCTAssertEqual(bpm, 137.0 / 60 / 2.2 * 1609.344, accuracy: 40)
        XCTAssertEqual(try XCTUnwrap(m.runPaceSecMi), 1609.344 / 2.2, accuracy: 1)
        // Heart rate falls 5 bpm per sample in walks: the first minute drops by ~55-60.
        XCTAssertGreaterThan(try XCTUnwrap(m.hrr60), 40)
        XCTAssertNotNil(m.toFloorS)
        // HR rises within each block at constant speed: the second half buys less running per beat.
        XCTAssertGreaterThan(try XCTUnwrap(m.driftPct), -50)
        XCTAssertEqual(m.fullBlocksPct, 100)
        XCTAssertEqual(m.fastestMileS, 900)
        XCTAssertGreaterThan(m.trimp, 10)
        XCTAssertEqual(m.zoneS.reduce(0, +), m.durationS, accuracy: 10)
        XCTAssertEqual(m.zoneS.count, 6)
    }

    func testFalseStartsAreLeftOut() throws {
        let short = """
        {"schema_version":2,"started_at":"2026-10-24T18:38:20.085Z","stats":{"durationS":2},"t":[0],"hr":[120],"spd":[null]}
        """
        XCTAssertNil(RunMetrics.of(try decode(short), restingHr: 67, hrMax: 187))
        let export = """
        {"exported_at":"2026-12-12T14:11:54.125Z","settings":{"band.profile":"{\\"age\\":30,\\"hrRest\\":67}",
          "band.unit":"mi"},"sessions":[\(session("2026-12-09T12:48:45.062Z")),\(short),
          {"schema_version":2,"started_at":"2026-10-24T18:11:05.100Z","stats":null,"t":[0,5,600],"hr":[98,98,150],"spd":[null,13,20]}]}
        """
        let w = try XCTUnwrap(WebImport.read(Data(export.utf8)))
        XCTAssertEqual(w.runs.count, 2, "the 2-second save is dropped; a session with null stats is kept")
        XCTAssertEqual(w.skipped, 1)
        XCTAssertEqual(w.restingHr, 67)
        XCTAssertEqual(w.age, 30)
        XCTAssertEqual(w.runs.first?.startedAt, "2026-12-09T12:48:45.062Z", "newest first")
        XCTAssertTrue(w.summary.contains("left out 1 false start"))
        // A bare list of sessions works too.
        let list = "[\(session("2026-12-05T21:50:12.756Z"))]"
        XCTAssertEqual(WebImport.read(Data(list.utf8))?.runs.count, 1)
    }

    func testTrendsWeeksAndRecords() throws {
        // Six runs over three weeks: each costs fewer beats (faster at the same heart rate), recovery quickens.
        let days = ["2026-11-02", "2026-11-05", "2026-11-09", "2026-11-12", "2026-11-16", "2026-11-19"]
        let sessions = try days.enumerated().map { i, d in
            try decode(session("\(d)T12:00:00Z", reps: 5, runS: 180 + 30 * (i / 2), runMs: 2.0 + 0.08 * Double(i)))
        }
        let now = DateParse.iso("2026-11-21T12:00:00Z")!
        var cal = Calendar.mondayFirst; cal.timeZone = TimeZone(identifier: "UTC")!
        let r = ProgressReport(sessions: sessions, restingHr: 67, hrMax: 187, now: now, calendar: cal)
        XCTAssertEqual(r.runs.count, 6)
        XCTAssertEqual(r.weeks.count, 3)
        XCTAssertEqual(r.weeks.map(\.runs), [2, 2, 2])
        XCTAssertEqual(r.streakWeeks, 3)
        XCTAssertEqual(r.runsLast28Days, 6)
        XCTAssertEqual(r.beatsPerMileTrend?.improving, true)
        XCTAssertEqual(r.paceTrend?.improving, true)
        XCTAssertNil(r.loadRatio, "under three weeks of history")
        let recs = Dictionary(uniqueKeysWithValues: r.records.map { ($0.title, $0) })
        XCTAssertEqual(recs["Longest run block"]?.value, "4:00")
        XCTAssertEqual(recs["Fewest beats per mile"]?.startedAt, "2026-11-19T12:00:00Z")
        XCTAssertTrue(r.headlines.first?.hasPrefix("Running costs fewer heartbeats") == true)

        // A month on, the same history gives a load ratio; a heavy week reads as a spike.
        let later = DateParse.iso("2026-11-30T12:00:00Z")!
        let heavy = try (0..<4).map { try decode(session("2026-11-2\(4 + $0)T12:00:00Z", reps: 8, runS: 300)) }
        let r2 = ProgressReport(sessions: sessions + heavy, restingHr: 67, hrMax: 187, now: later, calendar: cal)
        let ratio = try XCTUnwrap(r2.loadRatio)
        XCTAssertGreaterThan(ratio, 1.5)
        XCTAssertTrue(ProgressReport.loadWords(ratio).contains("spike"))
    }
}
