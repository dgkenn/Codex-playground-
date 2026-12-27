import XCTest
@testable import CoachCore

final class CompanionTests: XCTestCase {
    private let plan = RunPlan(ceilingBpm: 165, floorBpm: 133, runMin: 4, reps: 3, walkMin: 2, warmupMin: 2)
    private func tmp() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("j-\(UUID().uuidString).txt") }

    /// A run second by second from `a` to `b`, the same inputs every time.
    private func drive(_ c: RunCoach, _ a: Int, _ b: Int, hr: inout Double, dist: inout Double) {
        for s in a..<b {
            let run = c.phase == .run
            hr = run ? min(170, max(hr, 135) + 0.18) : max(118, hr - 0.4)
            dist += run ? 2.4 : 1.4
            let here = (42.35 + dist / 111_320, -71.1)
            if s % 2 == 0 { c.location(GpsFix(t: Double(s), lat: here.0, lon: here.1, accuracyM: 6, speed: run ? 2.4 : 1.4, speedAccuracy: 0.4)) }
            else { c.gpsHint(run ? 2.4 : 1.4, sigma: 0.35, at: Double(s)) }
            _ = c.tick(t: Double(s), hr: hr, distanceM: dist, altitudeM: 10 + dist / 400, speedMps: run ? 2.4 : 1.4, cadence: run ? 162 : 110, hrQuality: 0.9)
        }
    }

    func testAKilledRunComesBackExactly() throws {
        let url = tmp(), start = Date(timeIntervalSince1970: 1_800_000_000)
        let head = JournalHeader(startedAt: start, plan: plan, lagS: 10, outAndBack: true, indoor: false)
        // The run nobody interrupted.
        let whole = RunCoach(plan: plan, startedAt: start, lagS: 10); whole.homeGuide = HomeGuide()
        var h1 = 110.0, d1 = 0.0
        drive(whole, 0, 1500, hr: &h1, dist: &d1)
        // The same run, killed at 14:00 and picked up from its journal.
        var h2 = 110.0, d2 = 0.0
        do {
            let first = RunCoach(plan: plan, startedAt: start, lagS: 10); first.homeGuide = HomeGuide()
            let j = try RunJournal(url: url, header: head); j.flushEvery = 1
            first.journal = j
            drive(first, 0, 840, hr: &h2, dist: &d2)
            first.journal = nil
        }
        let r = try XCTUnwrap(RunJournal.recover(url))
        XCTAssertEqual(r.lastT, 839)
        XCTAssertEqual(r.coach.phase, .run)
        XCTAssertEqual(RunJournal.verdict(r, now: r.lastSeen.addingTimeInterval(30)), .resume)
        XCTAssertEqual(RunJournal.verdict(r, now: r.lastSeen.addingTimeInterval(7200)), .salvage)
        r.coach.journal = try RunJournal(continuing: url)
        drive(r.coach, 840, 1500, hr: &h2, dist: &d2)
        XCTAssertEqual(r.coach.finish(t: 1499), whole.finish(t: 1499), "same blocks, route, distance and log")
        r.coach.journal?.close()
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testPausesAndATornLastLine() throws {
        let url = tmp(), start = Date(timeIntervalSince1970: 1_800_000_000)
        let c = RunCoach(plan: plan, startedAt: start)
        c.journal = try RunJournal(url: url, header: JournalHeader(startedAt: start, plan: plan, lagS: 10, outAndBack: false, indoor: true))
        for s in 0..<100 { _ = c.tick(t: Double(s), hr: 120, distanceM: Double(s)) }
        c.paused(at: start.addingTimeInterval(100)); c.resumed(at: start.addingTimeInterval(160))
        for s in 100..<130 { _ = c.tick(t: Double(s), hr: nil, distanceM: Double(s)) }
        c.note(130, "a, note")
        c.paused(at: start.addingTimeInterval(200))
        let f = try FileHandle(forWritingTo: url); _ = try f.seekToEnd(); try f.write(contentsOf: Data("T,131,12".utf8)); try f.close()
        let r = try XCTUnwrap(RunJournal.recover(url))
        XCTAssertEqual(r.lastT, 129)
        XCTAssertEqual(r.distanceM, 129)
        XCTAssertEqual(r.pausedS, 60)
        XCTAssertEqual(r.pausedAt, start.addingTimeInterval(200))
        XCTAssertTrue(r.coach.recorder.logLines.contains { $0.msg == "a, note" })
        XCTAssertNil(RunJournal.recover(tmp()))
    }

    func testATwoHourRunComesBackQuickly() throws {
        let url = tmp(), start = Date(), long = RunPlan(ceilingBpm: 165, floorBpm: 133, runMin: 10, reps: 12, walkMin: 1)
        let c = RunCoach(plan: long, startedAt: start); c.homeGuide = HomeGuide()
        c.journal = try RunJournal(url: url, header: JournalHeader(startedAt: start, plan: long, lagS: 10, outAndBack: true, indoor: false))
        var h = 120.0, d = 0.0
        drive(c, 0, 7200, hr: &h, dist: &d)
        c.journal?.flush()
        let t0 = Date()
        XCTAssertNotNil(RunJournal.recover(url))
        XCTAssertLessThan(Date().timeIntervalSince(t0), 3, "a debug build on a server; a watch is slower but optimised")
    }

    // MARK: the phone's view

    private func snap(_ t: Double, phase: BlockPhase = .run, hr: Int? = 150, m: Double? = nil) -> LiveSnapshot {
        var s = LiveSnapshot(startedAt: 1000, sentAt: 1000 + t, t: t, phase: phase)
        s.hr = hr; s.distanceM = m ?? t * 2; s.ceiling = 165; s.floor = 133; s.reps = 3; s.rep = 1
        return s
    }

    func testSnapshotSurvivesTheTrip() throws {
        var s = snap(612.4)
        s.phaseElapsed = 72.4; s.phaseTargetS = 240; s.paceMps = 2.31; s.cadence = 164; s.remainingS = 900; s.turnInS = 100
        s.lat = 42.1; s.lon = -71.2; s.battery = 0.62; s.fromBand = true
        s.done = [DoneBlock(seconds: 240, peakHr: 158, cut: false), DoneBlock(seconds: 180, peakHr: nil, cut: true)]
        // As WatchConnectivity carries it: a binary property list.
        let data = try PropertyListSerialization.data(fromPropertyList: s.dictionary, format: .binary, options: 0)
        let back = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        XCTAssertEqual(LiveSnapshot(back), s)
        XCTAssertNil(LiveSnapshot(["kind": "live", "phase": "run"]), "an older watch build")
    }

    func testJoiningLateAsksForTheTrail() throws {
        var c = Companion()
        let now = Date(timeIntervalSince1970: 1600)
        XCTAssertTrue(c.receive(snap(600), at: now))
        XCTAssertFalse(c.receive(snap(605), at: now.addingTimeInterval(5)))
        c.receive(LiveTrail(startedAt: 1000, rows: (0...120).map { .init(t: $0 * 5, hr: 140, m: $0 * 10) }, route: [[0, 42, -71], [600, 42.01, -71]]))
        XCTAssertEqual(c.rows.count, 122)
        XCTAssertEqual(c.rows.last?.t, 605)
        XCTAssertTrue(c.receive(snap(700), at: now.addingTimeInterval(100)), "out of range for a while")
        XCTAssertTrue(c.receive({ var s = snap(20); s.startedAt = 5000; return s }(), at: now), "another run starts over")
        XCTAssertEqual(c.rows.count, 1)
    }

    func testTheTrailFitsOneMessage() throws {
        let c = RunCoach(plan: plan, startedAt: Date())
        var h = 120.0, d = 0.0
        drive(c, 0, 9000, hr: &h, dist: &d)
        let trail = c.recorder.liveTrail()
        let data = try JSONEncoder().encode(trail)
        XCTAssertLessThan(data.count, 50_000)
        let back = try JSONDecoder().decode(LiveTrail.self, from: data)
        XCTAssertEqual(back.rows, trail.rows)
        XCTAssertEqual(back.route.count, trail.route.count)
        XCTAssertGreaterThan(trail.rows.last!.t, 8990)
    }

    func testWhoLeads() {
        var c = Companion()
        let t = Date(timeIntervalSince1970: 2000)
        XCTAssertEqual(c.link(at: t), .none)
        c.receive(snap(10), at: t)
        XCTAssertEqual(c.link(at: t.addingTimeInterval(8)), .live)
        XCTAssertTrue(c.watchLeads(at: t.addingTimeInterval(40)))
        XCTAssertEqual(c.link(at: t.addingTimeInterval(90)), .quiet(90))
        XCTAssertFalse(c.watchLeads(at: t.addingTimeInterval(90)), "the phone takes over the talking")
        XCTAssertTrue(c.inProgress(at: t.addingTimeInterval(90)))
        XCTAssertFalse(c.inProgress(at: t.addingTimeInterval(4 * 3600)))
        c.end()
        XCTAssertEqual(c.link(at: t), .ended)
        c.receive(snap(15), at: t.addingTimeInterval(5))
        XCTAssertEqual(c.link(at: t.addingTimeInterval(5)), .ended, "a late message does not reopen a finished run")
        XCTAssertEqual(RunDevices.lead(paired: true, watchAppInstalled: false), .phone)
        XCTAssertTrue(RunDevices.keepPhoneCopy(phoneS: 1800, watchS: 600))
        XCTAssertFalse(RunDevices.keepPhoneCopy(phoneS: 1800, watchS: 1790))
    }

    func testNotesSeeTheCeilingComing() {
        var c = Companion()
        for k in 0...10 {
            var s = snap(Double(300 + k * 5), hr: 146 + k)          // 12 beats a minute
            s.phaseElapsed = Double(20 + k * 5); s.phaseTargetS = 240
            c.receive(s, at: Date(timeIntervalSince1970: Double(1300 + k * 5)))
        }
        let at = Date(timeIntervalSince1970: 1351)
        XCTAssertEqual(c.hrTrend ?? 0, 12, accuracy: 0.5)
        let n = c.notes(at: at)
        XCTAssertEqual(n.first?.kind, .toCeiling)
        XCTAssertTrue(n[0].text.contains("about 50 s"), n[0].text)
        XCTAssertTrue(c.notes(at: at.addingTimeInterval(60)).isEmpty, "no forecasts from old readings")
    }

    func testSplitsAndFinishTime() {
        var c = Companion()
        for k in 0...400 { c.receive(snap(Double(k * 5), m: Double(k * 5) * 2.5), at: Date(timeIntervalSince1970: Double(1000 + k * 5))) }
        let s = c.splits(miles: true)
        XCTAssertEqual(s.count, 3)
        for x in s { XCTAssertEqual(x, 1609.344 / 2.5, accuracy: 1.5) }
        XCTAssertEqual(c.splits(miles: false).count, 5)
        var last = snap(2005); last.remainingS = 600
        let at = Date(timeIntervalSince1970: 3005)
        c.receive(last, at: at)
        XCTAssertEqual(c.finish(at: at), at.addingTimeInterval(600))
        XCTAssertEqual(c.progress(at: at) ?? 0, 2005.0 / 2605, accuracy: 0.001)
    }

    func testTimeLeftIsKnownWithoutOutAndBack() {
        let c = RunCoach(plan: plan, startedAt: Date())
        _ = c.tick(t: 0, hr: 110, distanceM: 0)
        XCTAssertNil(c.home)
        XCTAssertGreaterThan(c.remainingS ?? 0, 15 * 60)
    }

    // MARK: sounds

    func testChimes() {
        for c in Chime.allCases {
            let w = c.wav()
            XCTAssertEqual(String(decoding: w.prefix(4), as: UTF8.self), "RIFF")
            XCTAssertEqual(Double(w.count - 44) / 2 / 22_050, c.seconds, accuracy: 0.01)
            XCTAssertLessThan(c.seconds, 1, "said before the runner has taken three steps")
        }
        XCTAssertGreaterThan(Chime.run.notes.last!.hz, Chime.run.notes[0].hz)
        XCTAssertLessThan(Chime.walk.notes.last!.hz, Chime.walk.notes[0].hz)
        XCTAssertTrue(Cue.walk(reason: "ceiling").urgent)
        XCTAssertFalse(Cue.uphill.urgent)
    }
}
