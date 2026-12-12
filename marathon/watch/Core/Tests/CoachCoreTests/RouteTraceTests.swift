import Foundation
import XCTest
@testable import CoachCore

final class RouteTraceTests: XCTestCase {
    /// 400 m east along a street, a right-angle corner, 300 m north; 3 m/s; GPS noise ±2 m.
    private func lShaped(noise: Double = 2) -> [(t: Double, lat: Double, lon: Double)] {
        var rng = SeededGenerator(seed: 7)
        let lat0 = 42.37, lon0 = -71.11, k = 111_320.0, kx = k * cos(lat0 * .pi / 180)
        var out: [(Double, Double, Double)] = []
        for s in 0...233 {
            let d = Double(s) * 3
            let (x, y) = d <= 400 ? (d, 0.0) : (400.0, d - 400)
            let nx = Double.random(in: -noise...noise, using: &rng), ny = Double.random(in: -noise...noise, using: &rng)
            out.append((Double(s), lat0 + (y + ny) / k, lon0 + (x + nx) / kx))
        }
        return out
    }

    func testKeepsTheCornerAndDropsTheStraights() throws {
        let r = SessionRecorder(startedAt: Date(timeIntervalSince1970: 1_800_000_000),
                                plan: RunPlan(ceilingBpm: 160, floorBpm: 130, runMin: 3, reps: 1, walkMin: 1, warmupMin: 0), device: "watch")
        for p in lShaped() { r.location(t: p.t, lat: p.lat, lon: p.lon, accuracyM: 5) }
        XCTAssertGreaterThan(r.routePts.count, 150, "a fix every few metres, not every 15 s")
        let line = RouteTrace.finish(r.routePts)
        XCTAssertLessThan(line.count, r.routePts.count / 3, "straights simplified")
        let corner = RoutePoint(t: 0, lat: 42.37, lon: -71.11 + 400 / (111_320 * cos(42.37 * .pi / 180)))
        let nearest = line.map { RouteTrace.distance($0, corner) }.min()!
        XCTAssertLessThan(nearest, 4, "the corner survives (\(nearest) m)")
        XCTAssertEqual(line.map { $0.t }, line.map { $0.t }.sorted(), "times stay in order")
    }

    func testDropsPoorFixesAndStandingStill() {
        let r = SessionRecorder(startedAt: Date(timeIntervalSince1970: 1_800_000_000),
                                plan: RunPlan(ceilingBpm: 160, floorBpm: 130, runMin: 3, reps: 1, walkMin: 1, warmupMin: 0), device: "watch")
        r.location(t: 0, lat: 42.37, lon: -71.11, accuracyM: 5)
        r.location(t: 1, lat: 42.371, lon: -71.11, accuracyM: 60)      // too vague
        r.location(t: 2, lat: 42.37001, lon: -71.11, accuracyM: 5)     // 1 m: standing still
        r.location(t: 3, lat: 42.3701, lon: -71.11, accuracyM: 5)      // 11 m: kept
        XCTAssertEqual(r.routePts.map { $0.t }, [0, 3])
    }

    func testRouteTimesRoundTripAndOldRunsSpreadEvenly() throws {
        let c = RunCoach(plan: RunPlan(ceilingBpm: 160, floorBpm: 130, runMin: 2, reps: 2, walkMin: 1, warmupMin: 0),
                         startedAt: Date(timeIntervalSince1970: 1_800_000_000))
        let pts = lShaped()
        for (i, p) in pts.enumerated() {
            c.location(t: p.t, lat: p.lat, lon: p.lon, accuracyM: 4)
            _ = c.tick(t: Double(i), hr: 140, distanceM: Double(i) * 3)
        }
        let s = c.finish(t: Double(pts.count - 1))
        let rt = try XCTUnwrap(s.routeT)
        XCTAssertEqual(rt.count, s.route.count)
        let back = try CompactSession.decode(Data(s.json().utf8))
        XCTAssertEqual(back.routeT, rt)
        XCTAssertEqual(back.routeTime(1), Double(rt[1]))
        // A run from before 0.12 has no times: spread over the run.
        var old = back; old.routeT = nil
        XCTAssertEqual(old.routeTime(old.route.count - 1), Double(old.t.last!), accuracy: 0.001)
    }
}
