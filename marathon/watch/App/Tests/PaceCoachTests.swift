import XCTest
import CoachCore
@testable import PaceCoach

final class PaceCoachTests: XCTestCase {
    func testVersionStringHasBuildNumber() {
        XCTAssertTrue(AppInfo.versionString.contains("("))
    }

    func testDemoRunsAreRealSessions() {
        XCTAssertEqual(DemoData.sessions.count, 10)
        XCTAssertGreaterThanOrEqual(DemoData.sessions[0].startedAt, DemoData.sessions[9].startedAt, "newest first")
        XCTAssertNoThrow(try CompactSession.decode(Data(DemoData.sessions[0].json().utf8)))
        XCTAssertFalse(DemoData.sessions[0].route.isEmpty)
        XCTAssertNotNil(DemoData.sessions[0].alt)
    }

    func testDemoBookJudgedEveryRun() {
        XCTAssertEqual(DemoData.book.state.records.count, 10)
    }

    func testDemoProgressShowsFitness() {
        let r = ProgressReport(sessions: DemoData.sessions, restingHr: 67, hrMax: 187)
        XCTAssertEqual(r.runs.count, 10)
        XCTAssertEqual(r.beatsPerMileTrend?.improving, true)
        XCTAssertFalse(r.records.isEmpty)
        XCTAssertFalse(r.weeks.isEmpty)
    }

    func testSentence() {
        XCTAssertEqual("repeat this rung".sentence, "Repeat this rung.")
    }

    func testPaceText() {
        XCTAssertEqual(AppInfo.fmtPace(1609.344 / 720), "12:00")
        XCTAssertEqual(AppInfo.fmtPace(nil), "—")
    }
}
