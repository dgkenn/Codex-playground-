import Foundation
import XCTest
@testable import CoachCore

final class RouteHeartTests: XCTestCase {
    /// 20 min loop: walk at 115, run climbing to 168 (over a 160 ceiling) each block.
    private func loop() -> CompactSession {
        let c = RunCoach(plan: RunPlan(ceilingBpm: 160, floorBpm: 130, runMin: 4, reps: 3, walkMin: 2, warmupMin: 0),
                         startedAt: Date(timeIntervalSince1970: 1_800_000_000))
        var hr = 115.0, d = 0.0
        for t in 0...1200 {
            let run = c.phase == .run
            hr = run ? min(168, hr + 0.25) : max(115, hr - 0.5)
            d += run ? 2.6 : 1.4
            let a = d / 3000 * 2 * Double.pi
            c.location(t: Double(t), lat: 42.33 + 0.004 * sin(a), lon: -71.05 + 0.006 * cos(a))
            _ = c.tick(t: Double(t), hr: hr, distanceM: d)
        }
        return c.finish(t: 1200)
    }

    func testStretchesCoverTheRouteAndJoinUp() throws {
        let s = loop()
        let st = RouteHeart.stretches(s)
        XCTAssertGreaterThan(s.route.count, 20)
        XCTAssertEqual(st.first?.from, 0)
        XCTAssertEqual(st.last?.to, s.route.count - 1)
        for (a, b) in zip(st, st.dropFirst()) {
            XCTAssertEqual(b.from, a.to, "stretches share a point")
            XCTAssertNotEqual(a.zone, b.zone, "neighbours differ")
        }
        let zones = Set(st.map(\.zone))
        XCTAssertTrue(zones.contains(.recovering)); XCTAssertTrue(zones.contains(.inBand))
    }

    func testSharesAddUp() throws {
        let sh = try XCTUnwrap(RouteHeart.shares(loop()))
        XCTAssertEqual(sh.recovering + sh.inBand + sh.over, 100)
        XCTAssertGreaterThan(sh.inBand, 10)
    }

    func testZoneAndTitle() {
        XCTAssertEqual(RouteHeart.zone(nil, floor: 130, ceiling: 160), .unknown)
        XCTAssertEqual(RouteHeart.zone(161, floor: 130, ceiling: 160), .over)
        XCTAssertEqual(RouteHeart.zone(129, floor: 130, ceiling: 160), .recovering)
        XCTAssertEqual(RouteHeart.zone(150, floor: 130, ceiling: 160), .inBand)
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
        // 2026-12-12 07:30 UTC is a Saturday.
        XCTAssertEqual(RouteHeart.title(Date(timeIntervalSince1970: 1_797_060_600), calendar: cal), "Saturday morning run")
    }
}
