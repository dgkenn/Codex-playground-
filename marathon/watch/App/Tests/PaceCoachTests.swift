import XCTest
import CoachCore
@testable import PaceCoach

final class PaceCoachTests: XCTestCase {
    func testVersionStringHasBuildNumber() {
        XCTAssertTrue(AppInfo.versionString.contains("("))
    }

    func testDemoRunsAreRealSessions() {
        XCTAssertEqual(DemoData.sessions.count, 2)
        XCTAssertEqual(DemoData.sessions[0].stats.hrBlocks?.runBlocks, 5)
        XCTAssertNoThrow(try CompactSession.decode(Data(DemoData.sessions[0].json().utf8)))
    }

    func testPaceText() {
        XCTAssertEqual(AppInfo.fmtPace(1609.344 / 720), "12:00")
        XCTAssertEqual(AppInfo.fmtPace(nil), "—")
    }
}
