import Foundation
import XCTest
@testable import CoachCore

final class SensorTests: XCTestCase {
    func testArmbandLeadsAndTheWristFillsIn() {
        let f = HrFusion()
        f.wrist(140, at: 0)
        XCTAssertEqual(f.read(at: 0).reading, .init(bpm: 140, source: .wrist))
        f.band(138, at: 1)
        XCTAssertEqual(f.read(at: 1).reading, .init(bpm: 138, source: .band))
        // The armband drops: the wrist carries on while it is fresh.
        f.wrist(142, at: 5)
        XCTAssertEqual(f.read(at: 6).reading?.source, .wrist)
        // Neither fresh: nothing.
        XCTAssertNil(f.read(at: 20).reading)
        f.band(140, at: 21)
        _ = f.read(at: 22)
        XCTAssertNotNil(f.bandPct)
    }

    func testCadenceLockIsCalledOnce() {
        let f = HrFusion()
        var notes: [String] = []
        for t in 0...40 {
            let d = Double(t)
            f.band(150, at: d)
            f.wrist(168, at: d)
            f.cadence(166, at: d)
            let r = f.read(at: d)
            XCTAssertEqual(r.reading?.bpm, 150, "the armband wins")
            if let n = r.note { notes.append(n) }
        }
        XCTAssertEqual(notes.count, 1)
        XCTAssertTrue(notes[0].contains("cadence lock"))
    }

    func testSpeedPrefersAppleThenGoodGpsAndSmooths() {
        let s = SpeedFilter(tauS: 6)
        XCTAssertEqual(s.value(at: 0, fallback: 2.0), 2.0)
        XCTAssertEqual(s.source, "distance")
        s.gps(3.0, accuracy: 2.0, at: 1)                 // poor accuracy: ignored
        _ = s.value(at: 1, fallback: 2.0)
        XCTAssertEqual(s.source, "distance")
        s.gps(3.0, accuracy: 0.3, at: 2)
        let v = s.value(at: 2, fallback: 2.0)!
        XCTAssertEqual(s.source, "gps")
        XCTAssertGreaterThan(v, 2.0); XCTAssertLessThan(v, 3.0, "smoothed, not a jump")
        s.apple(2.5, at: 3)
        _ = s.value(at: 3, fallback: nil)
        XCTAssertEqual(s.source, "apple")
        var x = 0.0
        for t in 4...40 { s.apple(2.5, at: Double(t)); x = s.value(at: Double(t), fallback: nil)! }
        XCTAssertEqual(x, 2.5, accuracy: 0.01)
    }

    func testRestingHeartRateFromHealthEveryFortnight() {
        let book = CoachBook()
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
        let now = f.date(from: "2026-12-12")!.addingTimeInterval(12 * 3600)
        for i in 0..<10 {
            let day = CoachBook.day(now.addingTimeInterval(-Double(i) * 86_400))
            book.record(night: ReadinessNight(day: day, restingHr: 60 + Double(i % 3)))
        }
        let msg = book.refreshRestingFromHealth(now: now)
        XCTAssertEqual(book.state.profile.restingHr, 61)
        XCTAssertTrue(msg?.contains("67 → 61") == true)
        // A week later: not yet. Two weeks later: again.
        book.record(night: ReadinessNight(day: CoachBook.day(now.addingTimeInterval(86_400)), restingHr: 50))
        XCTAssertNil(book.refreshRestingFromHealth(now: now.addingTimeInterval(7 * 86_400)))
        XCTAssertEqual(book.state.profile.restingHr, 61)
        // Too few mornings in the window: unchanged.
        let empty = CoachBook()
        XCTAssertNil(empty.refreshRestingFromHealth(now: now))
        XCTAssertEqual(empty.state.profile.restingHr, 67)
    }

    func testCadenceAndPowerTravelInTheSession() throws {
        let coach = RunCoach(plan: RunPlan(ceilingBpm: 165, floorBpm: 133, runMin: 3, reps: 2, walkMin: 1, warmupMin: 0),
                             startedAt: Date(timeIntervalSince1970: 1_800_000_000))
        var d = 0.0
        for t in 0...400 {
            d += 2.4
            _ = coach.tick(t: Double(t), hr: 130 + Double(t % 20), distanceM: d, speedMps: 2.4, cadence: 166, powerW: 210)
        }
        coach.recorder.hrBandPct = 100
        let s = coach.finish(t: 400)
        XCTAssertEqual(s.stats.avgCadence, 166)
        XCTAssertEqual(s.stats.avgPowerW, 210)
        XCTAssertEqual(s.spd.compactMap { $0 }.first, 24, "recorded speed, decimetres per second")
        XCTAssertTrue(s.notes.contains("Polar armband"))
        let back = try CompactSession.decode(Data(s.json().utf8))
        XCTAssertEqual(back.cad?.compactMap { $0 }.first, 166)
        XCTAssertEqual(back.stats.hrBandPct, 100)
        let m = try XCTUnwrap(RunMetrics.of(back, restingHr: 67, hrMax: 187))
        XCTAssertEqual(try XCTUnwrap(m.cadence), 166, accuracy: 0.5)
        XCTAssertNotNil(m.wattsPerBeat)
    }
}
