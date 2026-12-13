import XCTest
@testable import CoachCore

/// Deterministic noise for simulated runs.
struct Noise {
    var state: UInt64
    init(_ seed: UInt64) { state = seed }
    mutating func uniform() -> Double {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Double(state >> 11) / Double(1 << 53)
    }
    mutating func gauss(_ sigma: Double) -> Double {
        let u = max(uniform(), 1e-12), v = uniform()
        return sigma * (-2 * log(u)).squareRoot() * cos(2 * .pi * v)
    }
}

final class HeartSignalTests: XCTestCase {
    func band(_ x: Double) -> HrFusion.Reading { HrFusion.Reading(bpm: x, source: .band) }
    func wrist(_ x: Double) -> HrFusion.Reading { HrFusion.Reading(bpm: x, source: .wrist) }

    func testASpikeIsHeldNotFollowed() {
        let c = HrCleaner()
        var outs: [Double] = []
        for t in 0..<60 {
            let x: Double = t == 30 ? 205 : 150
            outs.append(c.step(t: Double(t), reading: band(x), cadence: 170).out!.bpm)
        }
        XCTAssertEqual(outs[30], 150, accuracy: 1, "one-second glitch to 205 is not shown")
        XCTAssertEqual(outs.max()!, 150, accuracy: 1)
        XCTAssertEqual(c.spikes, 1)
    }

    func testARealChangeIsFollowedWithinSeconds() {
        let c = HrCleaner()
        var last = 0.0
        for t in 0..<40 {
            let x: Double = t < 20 ? 140 : 168          // a sudden real rise (a hill sprint)
            last = c.step(t: Double(t), reading: band(x), cadence: 175).out!.bpm
            if t == 28 { XCTAssertGreaterThan(last, 160, "new level accepted after holding 5 s") }
        }
        XCTAssertEqual(last, 168, accuracy: 1)
    }

    func testGradualRiseIsNotDelayed() {
        let c = HrCleaner()
        var out = 0.0
        for t in 0..<60 { out = c.step(t: Double(t), reading: band(120 + Double(t)), cadence: 170).out!.bpm }
        XCTAssertEqual(out, 179, accuracy: 3, "1 bpm/s is a heart, not a spike")
        XCTAssertEqual(c.spikes, 0)
    }

    func testCadenceLockIsHeld() {
        let c = HrCleaner()
        var note: String?
        var outs: [Double] = []
        for t in 0..<150 {
            let x: Double = t < 90 ? 146 : 171          // wrist jumps onto the step rate
            let r = c.step(t: Double(t), reading: wrist(x), cadence: 172)
            if let n = r.note { note = n }
            outs.append(r.out!.bpm)
            if t == 100 { XCTAssertEqual(r.out!.quality, 0.3) }
        }
        XCTAssertNotNil(note)
        XCTAssertEqual(outs[120], 146, accuracy: 2, "held at the last good value")
        XCTAssertEqual(c.locks, 1)
    }

    func testQualityBySource() {
        let c = HrCleaner()
        XCTAssertEqual(c.step(t: 0, reading: wrist(120), cadence: nil).out?.quality, 0.6, "wrist settling")
        XCTAssertEqual(c.step(t: 70, reading: wrist(121), cadence: nil).out?.quality, 0.8)
        XCTAssertEqual(c.step(t: 71, reading: band(121), cadence: nil).out?.quality, 1)
    }

    func testStoredSpikesAndLocksAreCleaned() {
        var hr: [Int?] = Array(repeating: 150, count: 40)
        hr[10] = 210
        var cad: [Int?] = Array(repeating: 170, count: 40)
        for i in 25..<30 { hr[i] = 170 }                  // locked onto 170 after a 20 bpm jump
        cad[0] = 170
        let out = HrClean.series(hr, cadence: cad, wrist: true)
        XCTAssertEqual(out[10], 150)
        XCTAssertNil(out[26])
        XCTAssertEqual(out[35], 150)
        let strap = HrClean.series(hr, cadence: cad, wrist: false)
        XCTAssertEqual(strap[26], 170, "a chest strap does not lock onto cadence")
    }

    // MARK: beats

    func cleanBeats(_ n: Int, seed: UInt64 = 7) -> [Double] {
        var g = Noise(seed), out: [Double] = [], a = 0.0
        for _ in 0..<n { a = 0.7 * a + g.gauss(8); out.append(420 + a) }   // ~143 bpm, correlated variation
        return out
    }

    func testMissedExtraAndEctopicBeatsAreCorrected() {
        var rr = cleanBeats(300)
        rr[50] = rr[50] + rr[51]; rr.remove(at: 51)                        // missed beat: one long interval
        let e = rr[120]; rr[120] = e * 0.45; rr.insert(e * 0.55, at: 121)  // extra beat: one split in two
        rr[200] = 300; rr[201] = 540                                       // ectopic: short then compensatory long
        let r = RRClean.correct(rr)
        XCTAssertGreaterThanOrEqual(r.missed, 1)
        XCTAssertGreaterThanOrEqual(r.extra, 1)
        XCTAssertGreaterThanOrEqual(r.ectopic + r.longShort, 1)
        XCTAssertEqual(r.rr.count, 300, accuracy: 1)
        XCTAssertLessThan(r.artifactPct, 3)
        XCTAssertLessThan(r.rr.max()!, 520)
        XCTAssertGreaterThan(r.rr.min()!, 330)
    }

    func testCleanBeatsAreLeftAlone() {
        let rr = cleanBeats(240, seed: 11)
        let r = RRClean.correct(rr)
        XCTAssertLessThan(r.artifactPct, 1)
    }

    func testAlphaOneSurvivesArtefacts() {
        let rr = cleanBeats(240, seed: 3)
        let a = Dfa.alpha1(rr)!
        var bad = rr
        bad[60] = bad[60] + bad[61]; bad.remove(at: 61)
        bad[150] = 250; bad[151] = 600
        let b = Dfa.alpha1(bad)
        XCTAssertNotNil(b)
        XCTAssertEqual(b!, a, accuracy: 0.08, "corrected, α1 barely moves")
    }

    func testDfaRowsCarryArtefactsAndOptical() throws {
        let rec = SessionRecorder(startedAt: Date(), plan: .standard, device: "test")
        rec.sample(t: 0, hr: 140, distanceM: 0)
        rec.dfa(t: 0, hr: 140, alpha1: 0.81, artifactPct: 2.3, optical: true)
        let s = rec.compact(summary: nil)
        XCTAssertEqual(s.dfa?.first, [0, 140, 0.81, 2.3, 1])
    }
}

final class GpsFilterTests: XCTestCase {
    let lat0 = 42.3601, lon0 = -71.0942
    func at(_ e: Double, _ n: Double) -> (Double, Double) {
        (lat0 + n / 111_320, lon0 + e / (111_320 * cos(lat0 * .pi / 180)))
    }

    /// A run along `path` (east, north per second) with GPS noise; returns the filter and the raw summed distance.
    func run(_ path: [(Double, Double)], posSigma: Double = 5, seed: UInt64 = 1, doppler: Bool = true,
             outliers: Set<Int> = []) -> (GpsKalman, Double, Double) {
        var g = Noise(seed)
        let k = GpsKalman()
        var raw = 0.0, truth = 0.0
        var prevRaw: RoutePoint?
        var bias = (0.0, 0.0)
        for (i, p) in path.enumerated() {
            if i > 0 { truth += hypot(p.0 - path[i - 1].0, p.1 - path[i - 1].1) }
            bias = (0.9 * bias.0 + g.gauss(posSigma * 0.44), 0.9 * bias.1 + g.gauss(posSigma * 0.44))  // GPS error wanders
            var e = p.0 + bias.0, n = p.1 + bias.1
            if outliers.contains(i) { e += 180; n -= 120 }
            let (la, lo) = at(e, n)
            var v: Double?, c: Double?
            if doppler, i > 0 {
                let dx = p.0 - path[i - 1].0, dy = p.1 - path[i - 1].1
                v = hypot(dx, dy) + g.gauss(0.15)
                c = (atan2(dx, dy) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
            }
            k.fix(GpsFix(t: Double(i), lat: la, lon: lo, accuracyM: posSigma * 1.5, speed: v.map { max(0, $0) },
                         speedAccuracy: doppler ? 0.3 : nil, course: c, courseAccuracy: doppler ? 8 : nil))
            let rp = RoutePoint(t: i, lat: la, lon: lo)
            if let pr = prevRaw { raw += RouteTrace.distance(pr, rp) }
            prevRaw = rp
        }
        return (k, raw, truth)
    }

    func testStraightRunDistanceIsAccurate() {
        let path = (0..<600).map { (Double($0) * 3.0, 0.0) }      // 1.8 km east at 3 m/s
        let (k, raw, truth) = run(path)
        let smooth = GpsKalman.cumulative(k.smoothed()).last!
        XCTAssertEqual(smooth, truth, accuracy: truth * 0.01, "smoothed line within 1%")
        XCTAssertGreaterThan(abs(raw - truth), abs(smooth - truth), "better than summing raw fixes")
        XCTAssertEqual(k.speed!, 3, accuracy: 0.3)
    }

    func testOutliersAreRejected() {
        let path = (0..<300).map { (Double($0) * 3.0, 0.0) }
        let (k, _, truth) = run(path, outliers: [100, 101, 200])
        XCTAssertGreaterThanOrEqual(k.fixesRejected, 3)
        XCTAssertEqual(GpsKalman.cumulative(k.smoothed()).last!, truth, accuracy: truth * 0.015)
    }

    func testStandingStillAddsNoDistance() {
        var path: [(Double, Double)] = (0..<120).map { (Double($0) * 3.0, 0.0) }
        path += Array(repeating: (357.0, 0.0), count: 90)          // a red light
        path += (1...120).map { (357 + Double($0) * 3.0, 0.0) }
        let (k, raw, truth) = run(path, posSigma: 6, seed: 5)
        let d = GpsKalman.cumulative(k.smoothed()).last!
        XCTAssertEqual(d, truth, accuracy: truth * 0.03, "Doppler says stopped")
        XCTAssertGreaterThan(raw - truth, d - truth)
    }

    func testThePedometerStopsDriftWithoutDoppler() {
        var g = Noise(5)
        let k = GpsKalman()
        var bias = (0.0, 0.0)
        for i in 0..<300 {
            bias = (0.9 * bias.0 + g.gauss(2.6), 0.9 * bias.1 + g.gauss(2.6))
            let p = at(bias.0, bias.1)
            k.fix(GpsFix(t: Double(i), lat: p.0, lon: p.1, accuracyM: 9))
            k.still(at: Double(i) + 0.5)                              // cadence 0, speed 0: standing
        }
        XCTAssertLessThan(GpsKalman.cumulative(k.smoothed()).last!, 15, "five minutes standing adds almost nothing")
    }

    func testCornersAreKept() {
        var path: [(Double, Double)] = (0...200).map { (Double($0) * 3.0, 0.0) }
        path += (1...200).map { (600.0, Double($0) * 3.0) }          // a right-angle turn north
        let (k, _, truth) = run(path, posSigma: 4, seed: 9)
        let pts = k.smoothed()
        XCTAssertEqual(GpsKalman.cumulative(pts).last!, truth, accuracy: truth * 0.015)
        // The point nearest the corner is within 8 m of it.
        let corner = at(600, 0)
        let best = pts.map { RouteTrace.distance(RoutePoint(t: 0, lat: $0.lat, lon: $0.lon), RoutePoint(t: 0, lat: corner.0, lon: corner.1)) }.min()!
        XCTAssertLessThan(best, 8)
    }

    func testSegmentsDoNotJoinAcrossAPause() {
        let k = GpsKalman()
        for i in 0..<60 { let p = at(Double(i) * 3, 0); k.fix(GpsFix(t: Double(i), lat: p.0, lon: p.1, accuracyM: 5)) }
        k.breakSegment()
        for i in 60..<120 { let p = at(500 + Double(i) * 3, 0); k.fix(GpsFix(t: Double(i), lat: p.0, lon: p.1, accuracyM: 5)) }
        let d = GpsKalman.cumulative(k.smoothed()).last!
        XCTAssertEqual(d, 354, accuracy: 15, "the 500 m jump while paused is not distance")
    }

    func testStrideLearnsAndPredicts() {
        var m = StrideModel()
        XCTAssertNil(m.speed(cadence: 170))
        for _ in 0..<100 { m.learn(speed: 3.0, cadence: 170) }
        XCTAssertEqual(m.speed(cadence: 170)!, 3.0, accuracy: 0.01)
        XCTAssertEqual(m.speed(cadence: 180)!, 3.0 * 180 / 170, accuracy: 0.01)
        XCTAssertNil(m.speed(cadence: 110), "walking not learned yet")
    }

    func testFusionWeighsCoverage() {
        let full = DistanceFusion.combine(trackM: 5000, coverage: 1, otherM: 5100)!
        XCTAssertEqual(full.m, 5000 + 100 * 0.01 * 0.01 / (0.01 * 0.01 + 0.015 * 0.015), accuracy: 1)
        let poor = DistanceFusion.combine(trackM: 5000, coverage: 0.5, otherM: 5100)!
        XCTAssertEqual(poor.m, 5100, "line covers too little")
        XCTAssertEqual(DistanceFusion.combine(trackM: nil, coverage: 0, otherM: 4000)?.m, 4000)
    }

    func testReshapeKeepsTotalAndShape() {
        let t = Array(0...100)
        let live: [Double?] = t.map { Double($0 / 5 * 5) * 3 }       // steps every 5 s
        let track = t.map { (t: Double($0), cum: Double($0) * 3.0) }
        let out = DistanceFusion.reshape(t: t, live: live, track: track, total: 303)
        XCTAssertEqual(out.last!!, 303, accuracy: 0.01)
        XCTAssertEqual(out[50]!, 151.5, accuracy: 0.5, "smooth, not stepped")
    }

    func testRecorderUsesTheSmoothedLineAndInterpolatesSplits() {
        let rec = SessionRecorder(startedAt: Date(), plan: .standard, device: "test")
        var g = Noise(4)
        for i in 0..<900 {
            let e = Double(i) * 3.0
            let p = at(e + g.gauss(3), g.gauss(3))
            rec.location(GpsFix(t: Double(i), lat: p.0, lon: p.1, accuracyM: 5, speed: 3 + g.gauss(0.1), speedAccuracy: 0.3,
                                course: 90, courseAccuracy: 5))
            rec.sample(t: Double(i), hr: 150, distanceM: Double(i / 5 * 5) * 3.05, speedMps: 3, hrQuality: 1)
        }
        rec.independentDistanceM = 2700 * 1.01
        let s = rec.compact(summary: nil)
        XCTAssertEqual(Double(s.stats.distanceM), 2697, accuracy: 30)
        XCTAssertEqual(s.stats.splits?.first?.tookS ?? 0, 536, accuracy: 6, "1609 m at 3 m/s")
        XCTAssertEqual(s.stats.hrGoodPct, 100)
        XCTAssertNotNil(s.hrq)
        XCTAssertGreaterThanOrEqual(s.stats.gpsCoveragePct ?? 0, 95)
        XCTAssertTrue(s.log.contains { $0.msg.hasPrefix("distance ") })
        XCTAssertLessThan(s.route.count, 60, "a straight line simplifies to few points")
    }
}
