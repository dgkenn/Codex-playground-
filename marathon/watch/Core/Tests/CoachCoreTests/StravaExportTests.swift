import Foundation
import XCTest
#if canImport(FoundationXML)
import FoundationXML
#endif
@testable import CoachCore

final class StravaExportTests: XCTestCase {
    private func makeRun() -> CompactSession {
        let c = RunCoach(plan: RunPlan(ceilingBpm: 160, floorBpm: 130, runMin: 3, reps: 3, walkMin: 2, warmupMin: 2),
                         startedAt: Date(timeIntervalSince1970: 1_797_060_600))
        var hr = 110.0, d = 0.0
        for t in 0...1200 {
            let r = c.phase == .run
            hr = r ? min(158, hr + 0.3) : max(112, hr - 0.5)
            d += r ? 2.6 : 1.4
            let a = d / 3000 * 2 * Double.pi
            c.location(t: Double(t), lat: 42.33 + 0.004 * sin(a), lon: -71.05 + 0.006 * cos(a))
            _ = c.tick(t: Double(t), hr: hr, distanceM: d, altitudeM: nil, cadence: r ? 164 : 110, powerW: r ? 210 : 90)
        }
        return c.finish(t: 1200)
    }

    /// Collects what Strava reads from the file.
    private final class Reader: NSObject, XMLParserDelegate {
        var laps = 0, points = 0, hr = 0, positions = 0, cadence = 0, lastDistance = 0.0, text = "", path: [String] = []
        func parser(_ p: XMLParser, didStartElement e: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
            path.append(e); text = ""
            if e == "Lap" { laps += 1 }; if e == "Trackpoint" { points += 1 }; if e == "Position" { positions += 1 }
        }
        func parser(_ p: XMLParser, foundCharacters s: String) { text += s }
        func parser(_ p: XMLParser, didEndElement e: String, namespaceURI: String?, qualifiedName: String?) {
            if e == "Value", path.dropLast().last == "HeartRateBpm" { hr += 1 }
            if e == "ns3:RunCadence" || e == "RunCadence" { cadence += 1 }
            if e == "DistanceMeters", path.dropLast().last == "Trackpoint" { lastDistance = Double(text) ?? -1 }
            path.removeLast()
        }
    }

    func testTcxIsValidAndComplete() throws {
        let s = makeRun()
        let xml = StravaExport.tcx(s)
        let r = Reader()
        let p = XMLParser(data: Data(xml.utf8)); p.delegate = r
        XCTAssertTrue(p.parse(), p.parserError.map { "\($0)" } ?? "")
        XCTAssertEqual(r.laps, s.labels.count, "a lap per block")
        XCTAssertEqual(r.points, s.t.count, "every sample once")
        XCTAssertEqual(r.hr, s.hr.compactMap { $0 }.count)
        XCTAssertEqual(r.positions, r.points)
        XCTAssertGreaterThan(r.cadence, 0)
        XCTAssertEqual(r.lastDistance, Double(s.stats.distanceM), accuracy: 1.5)
        XCTAssertTrue(xml.contains("<Id>2026-12-12T07:30:00Z</Id>"))
    }

    func testNameAndDescription() {
        let s = makeRun()
        XCTAssertTrue(StravaExport.name(s).hasSuffix("run-walk"), StravaExport.name(s))
        let d = StravaExport.description(s)
        XCTAssertTrue(d.contains("in my band")); XCTAssertTrue(d.contains("Heart band 130–160 bpm"))
        XCTAssertTrue(d.hasSuffix("Run by heart."))
        XCTAssertEqual(StravaExport.externalId(s).prefix(8), "zonetwo-")
    }
}
