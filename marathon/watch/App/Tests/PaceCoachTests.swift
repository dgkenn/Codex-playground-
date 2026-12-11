import XCTest
import CoachCore
@testable import PaceCoach

final class PaceCoachTests: XCTestCase {
    func testVersionStringHasBuildNumber() {
        XCTAssertTrue(AppInfo.versionString.contains("("))
    }

    func testDemoRunsAreRealSessions() {
        XCTAssertEqual(DemoData.sessions.count, 4)
        XCTAssertGreaterThanOrEqual(DemoData.sessions[0].startedAt, DemoData.sessions[3].startedAt, "newest first")
        XCTAssertNoThrow(try CompactSession.decode(Data(DemoData.sessions[0].json().utf8)))
        XCTAssertFalse(DemoData.sessions[0].route.isEmpty)
        XCTAssertNotNil(DemoData.sessions[0].alt)
    }

    func testDemoBookMovedUpTheLadder() {
        XCTAssertGreaterThan(DemoData.book.state.ladder.rung, 3)
        XCTAssertEqual(DemoData.book.state.records.count, 4)
    }

    func testSentence() {
        XCTAssertEqual("repeat this rung".sentence, "Repeat this rung.")
    }

    func testPaceText() {
        XCTAssertEqual(AppInfo.fmtPace(1609.344 / 720), "12:00")
        XCTAssertEqual(AppInfo.fmtPace(nil), "—")
    }
}
