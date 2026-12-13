// The run as a file: the web app's compact session format (marathon/tools/session-format.js,
// schema_version 2), so a watch run pastes into the same audit as a phone run, and the web app can
// import it into the same history.
//
// Recorded at one hertz; the summary statistics are computed at that resolution, then the trace is
// thinned to a five-second grid for transport -- the same rule as session-format.js.

import Foundation

public final class SessionRecorder {
    public static let stepS = 5

    public let startedAt: Date
    public let plan: RunPlan
    public let device: String

    private(set) public var t: [Int] = []
    private(set) public var hr: [Double?] = []
    private(set) public var distanceM: [Double?] = []
    private(set) public var grade: [Double?] = []
    private(set) public var altitudeM: [Double?] = []
    /// The watch's own speed (Apple's running speed or GPS Doppler, smoothed), m/s; nil where it had none.
    private(set) public var speedMps: [Double?] = []
    /// Steps per minute (pedometer) and running power (W, Apple Watch), when the watch has them.
    private(set) public var cadence: [Double?] = []
    private(set) public var powerW: [Double?] = []
    /// Share of heart-rate time from the armband rather than the wrist, set before `compact`.
    public var hrBandPct: Int?
    /// The heart-rate cleaner's quality for each second (0–1; see `HrCleaner`).
    private(set) public var hrQuality: [Double?] = []
    /// Share of the heart-rate time that was good, set before `compact` (`HrCleaner.goodPct`).
    public var hrGoodPct: Int?
    /// The GPS filter: every fix goes through it; the route, distance and speeds come from its smoothed line.
    public let gps = GpsKalman()
    /// A distance measured independently of the GPS line (Apple's workout distance, or the iPhone pedometer),
    /// and its relative uncertainty, set before `compact`.
    public var independentDistanceM: Double?
    public var independentSigma = 0.015
    private var finalCache: Final?
    /// DFA-α1 windows from beat-to-beat intervals: [t, heart rate, α1].
    private(set) public var dfaPoints: [[Double]] = []

    public func dfa(t: Double, hr: Double, alpha1: Double, artifactPct: Double? = nil, optical: Bool = false) {
        var row = [t.rounded(), hr.rounded(), (alpha1 * 1000).rounded() / 1000]
        if let a = artifactPct { row += [(a * 10).rounded() / 10, optical ? 1 : 0] }
        dfaPoints.append(row)
    }
    /// [t, lat, lon], one point per `routeStepS`.
    /// Every good GPS fix that moved a few metres, with its time (see `RouteTrace`).
    private(set) public var routePts: [RoutePoint] = []
    public var ascentM: Double = 0
    public var descentM: Double = 0
    private(set) public var labels: [SessionLabel] = []
    private(set) public var logLines: [SessionLog] = []

    public init(startedAt: Date, plan: RunPlan, device: String) {
        self.startedAt = startedAt
        self.plan = plan
        self.device = device
    }

    public func sample(t seconds: Double, hr bpm: Double?, distanceM d: Double?, grade g: Double? = nil,
                       altitudeM alt: Double? = nil, speedMps v: Double? = nil, cadence spm: Double? = nil,
                       powerW w: Double? = nil, hrQuality q: Double? = nil) {
        let s = Int(seconds.rounded())
        if let last = t.last, s <= last { return }        // one sample per second, in order
        finalCache = nil
        t.append(s)
        hr.append(bpm)
        hrQuality.append(bpm == nil ? nil : q)
        distanceM.append(d)
        grade.append(g)
        altitudeM.append(alt)
        speedMps.append(v)
        cadence.append(spm)
        powerW.append(w)
    }

    /// A GPS fix. Kept one per `routeStepS` (the route draws a map; distance comes from the watch).
    public func location(t seconds: Double, lat: Double, lon: Double, accuracyM: Double? = nil) {
        location(GpsFix(t: seconds, lat: lat, lon: lon, accuracyM: accuracyM ?? 10))
    }

    /// A GPS fix: into the filter, and the good ones kept raw as the fallback line.
    public func location(_ f: GpsFix) {
        finalCache = nil
        gps.fix(f)
        guard f.accuracyM >= 0, f.accuracyM <= RouteTrace.maxAccuracyM else { return }
        let p = RoutePoint(t: Int(f.t.rounded()), lat: f.lat, lon: f.lon)
        if let last = routePts.last, RouteTrace.distance(last, p) < RouteTrace.minStepM { return }
        routePts.append(p)
    }

    // MARK: the finished run's distance

    struct Final {
        let distance: [Double?]
        let smoothed: [SmoothedPoint]
        let speedAt: [Double?]
        let coverage: Double
        let trackM: Double?
        let how: String
    }

    /// The smoothed GPS line, its coverage, the fused total and the per-second distance (cached).
    func final() -> Final {
        if let c = finalCache { return c }
        let pts = gps.smoothed()
        let cum = GpsKalman.cumulative(pts)
        let fixTimes = gps.fixTimes
        // Moving seconds with a fix within 3 s.
        var covered = 0, moving = 0, k = 0
        for i in t.indices where (bestLiveSpeed(at: i) ?? 0) > 0.5 {
            moving += 1
            let x = Double(t[i])
            while k + 1 < fixTimes.count && fixTimes[k + 1] <= x { k += 1 }
            let near = [k, k + 1].filter { fixTimes.indices.contains($0) }.contains { abs(fixTimes[$0] - x) <= 3 }
            if near { covered += 1 }
        }
        let coverage = moving > 0 ? Double(covered) / Double(moving) : (pts.isEmpty ? 0 : 1)
        let trackM = cum.last
        let live = distanceM.compactMap { $0 }.max()
        let other = independentDistanceM ?? (pts.isEmpty ? live : nil)
        let fused = DistanceFusion.combine(trackM: trackM, coverage: coverage, otherM: other, otherSigma: independentSigma)
        var series = distanceM
        if let f = fused {
            series = DistanceFusion.reshape(t: t, live: distanceM, track: zip(pts, cum).map { ($0.t, $1) }, total: f.m)
        }
        // Smoothed speed per second where the line covers it.
        var speedAt = [Double?](repeating: nil, count: t.count)
        var j = 0
        for i in t.indices {
            let x = Double(t[i])
            while j + 1 < pts.count && pts[j + 1].t <= x { j += 1 }
            if pts.indices.contains(j), abs(pts[j].t - x) <= 2, coverage > 0 { speedAt[i] = pts[j].speed }
        }
        let c = Final(distance: series, smoothed: pts, speedAt: speedAt, coverage: coverage, trackM: trackM,
                      how: fused?.how ?? "watch")
        finalCache = c
        return c
    }

    /// One line for the run's log: how the distance was decided.
    func distanceNote() -> String? {
        let f = final()
        let total = f.distance.compactMap { $0 }.max() ?? 0
        guard total > 0 else { return nil }
        var parts = ["distance \(Int(total.rounded())) m from the \(f.how)"]
        if let tm = f.trackM, tm > 0 { parts.append("GPS line \(Int(tm.rounded())) m (\(Int((f.coverage * 100).rounded()))% covered, \(gps.fixesUsed) fixes, \(gps.fixesRejected) rejected)") }
        if let o = independentDistanceM { parts.append("watch \(Int(o.rounded())) m") }
        return parts.joined(separator: "; ")
    }

    /// Mile splits from the final distance: the moment each mile was passed (interpolated between seconds).
    func splits() -> [SessionSplit] {
        let dist = final().distance
        var out: [SessionSplit] = []
        let t0 = Double(t.first ?? 0)
        var next = 1609.344, lastAt = t0
        var prev: (t: Double, d: Double)?
        for (i, d) in dist.enumerated() {
            guard let d else { continue }
            let ti = Double(t[i])
            while d >= next {
                var at = ti
                if let p = prev, d > p.d { at = p.t + (next - p.d) / (d - p.d) * (ti - p.t) }
                let took = at - lastAt
                out.append(SessionSplit(n: out.count + 1, atS: Int((at - t0).rounded()), tookS: Int(took.rounded()),
                                        paceSecKm: took / 1.609344))
                lastAt = at
                next += 1609.344
            }
            prev = (ti, d)
        }
        return out
    }

    public func label(_ seconds: Double, _ text: String) {
        if labels.last?.label == text { return }
        labels.append(SessionLabel(t: Int(seconds.rounded()), label: text))
    }

    public func log(_ seconds: Double, _ msg: String) {
        if logLines.count >= 400 { return }               // a fault that logs every second must not grow without bound
        logLines.append(SessionLog(t: Int(seconds.rounded()), msg: msg))
    }

    /// Speed at sample `i`, m/s: distance over the last `windowS` seconds (the watch's distance arrives
    /// in steps every few seconds, so a one-second difference is mostly zeros and jumps).
    func speed(at i: Int, windowS: Int = 10, in series: [Double?]? = nil) -> Double? {
        let d = series ?? distanceM
        guard let d1 = d[i] else { return nil }
        var j = i
        while j > 0 && t[i] - t[j - 1] <= windowS { j -= 1 }
        guard j < i, let d0 = d[j], t[i] > t[j] else { return nil }
        return max(0, (d1 - d0) / Double(t[i] - t[j]))
    }

    /// The latest speed (m/s), for the watch face.
    public func currentSpeed() -> Double? { t.isEmpty ? nil : speed(at: t.count - 1) }

    /// Speed while running: the watch's own when it had one, else from the distance trace.
    func bestLiveSpeed(at i: Int) -> Double? { speedMps[i] ?? speed(at: i) }

    /// Speed to record at sample `i`: the smoothed GPS line's, else the watch's own, else from the final distance.
    func bestSpeed(at i: Int) -> Double? {
        let f = final()
        return f.speedAt[i] ?? speedMps[i] ?? speed(at: i, in: f.distance)
    }

    private static func mean(_ xs: [Double?]) -> Int? {
        let v = xs.compactMap { $0 }.filter { $0 > 0 }
        return v.isEmpty ? nil : Int((v.reduce(0, +) / Double(v.count)).rounded())
    }

    public func stats(summary: HrBlockSummary?) -> SessionStats {
        let known = hr.compactMap { $0 }
        let duration = (t.last ?? 0) - (t.first ?? 0)
        let fin = final()
        let dist = fin.distance.compactMap { $0 }.max() ?? 0
        let q = hrQuality.compactMap { $0 }
        let good = q.isEmpty ? nil : Int((100 * Double(q.filter { $0 >= 0.7 }.count) / Double(q.count)).rounded())
        let moving = (0..<t.count).filter { (bestSpeed(at: $0) ?? 0) > 0.5 }.count
        let runningIdx = (0..<t.count).filter { (bestSpeed(at: $0) ?? 0) > 1.6 }
        return SessionStats(
            durationS: duration,
            movingS: moving,
            distanceM: Int(dist.rounded()),
            avgPaceSecKm: dist > 50 && moving > 0 ? Double(moving) / (dist / 1000) : nil,
            avgHr: known.isEmpty ? nil : Int((known.reduce(0, +) / Double(known.count)).rounded()),
            maxHr: known.max().map { Int($0) },
            minHr: known.min().map { Int($0) },
            hrCoveragePct: t.isEmpty ? 0 : Int((100 * Double(known.count) / Double(t.count)).rounded()),
            runningS: summary.map { Int($0.runningS.rounded()) },
            ascentM: Int(ascentM.rounded()),
            descentM: Int(descentM.rounded()),
            gradeKnownPct: t.isEmpty ? 0 : Int((100 * Double(grade.compactMap { $0 }.count) / Double(t.count)).rounded()),
            splits: splits(),
            source: "watch",
            hrBlocks: summary.map { SessionHrBlocks($0, plan: plan,
                                                    governedBy: !t.isEmpty && Double(known.count) / Double(t.count) >= 0.5 ? "hr" : "time") },
            avgCadence: Self.mean(runningIdx.map { cadence[$0] }),
            avgPowerW: Self.mean(runningIdx.map { powerW[$0] }),
            hrBandPct: hrBandPct,
            hrGoodPct: hrGoodPct ?? good,
            gpsCoveragePct: fin.smoothed.isEmpty ? nil : Int((fin.coverage * 100).rounded()),
            distanceBy: fin.how)
    }

    public func compact(summary: HrBlockSummary?) -> CompactSession {
        if let n = distanceNote(), !logLines.contains(where: { $0.msg == n }) { log(Double(t.last ?? 0), n) }
        let st = stats(summary: summary)
        var gt: [Int] = [], ghr: [Int?] = [], gspd: [Int?] = [], ggrd: [Int?] = [], galt: [Int?] = []
        var gcad: [Int?] = [], gpwr: [Int?] = [], ghrq: [Int?] = []
        let byT = Dictionary(t.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        let t0 = t.first ?? 0, tEnd = t.last ?? 0
        var k = t0
        while k <= tEnd {
            var idx = byT[k]
            var d = 1
            while idx == nil && d < Self.stepS { idx = byT[k + d] ?? byT[k - d]; d += 1 }
            if let i = idx {
                gt.append(t[i] - t0)
                ghr.append(hr[i].map { Int($0.rounded()) })
                ghrq.append(hrQuality[i].map { Int(($0 * 100).rounded()) })
                gspd.append(bestSpeed(at: i).map { Int(($0 * 10).rounded()) })
                gcad.append(cadence[i].map { Int($0.rounded()) })
                gpwr.append(powerW[i].map { Int($0.rounded()) })
                ggrd.append(grade[i].map { Int(($0 * 10_000).rounded()) })
                galt.append(altitudeM[i].map { Int(($0 * 10).rounded()) })
            }
            k += Self.stepS
        }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        // The smoothed line (each point from the fixes before and after it), simplified; the raw good
        // fixes when the filter has nothing.
        let fin = final()
        let smoothLine = fin.smoothed.map { RoutePoint(t: Int($0.t.rounded()), lat: $0.lat, lon: $0.lon) }
        let line = smoothLine.count >= 2 ? RouteTrace.simplify(smoothLine) : RouteTrace.finish(routePts)
        return CompactSession(
            schemaVersion: 2,
            startedAt: iso.string(from: startedAt),
            title: plan.title,
            mode: "intervals",
            surface: plan.treadmill == true ? "treadmill" : "road",
            notes: "Recorded by Zone Two on the \(device). " + Self.hrNote(hrBandPct),
            stats: st,
            stepS: Self.stepS,
            t0: t0,
            nFull: t.count,
            t: gt,
            hr: ghr,
            spd: gspd,
            grd: ggrd,
            acc: Array(repeating: nil, count: gt.count),
            labels: labels.map { SessionLabel(t: $0.t - t0, label: $0.label) },
            route: line.map { [($0.lat * 1e6).rounded() / 1e6, ($0.lon * 1e6).rounded() / 1e6] },
            log: logLines,
            plan: plan,
            alt: galt.contains { $0 != nil } ? galt : nil,
            effort: nil,
            cad: gcad.contains { $0 != nil } ? gcad : nil,
            pwr: gpwr.contains { $0 != nil } ? gpwr : nil,
            dfa: dfaPoints.isEmpty ? nil : dfaPoints.map { [$0[0] - Double(t0)] + $0.dropFirst() },
            routeT: line.isEmpty ? nil : line.map { $0.t - t0 },
            hrq: ghrq.contains { $0 != nil } ? ghrq : nil)
    }

    static func hrNote(_ bandPct: Int?) -> String {
        switch bandPct {
        case nil, 0?: return "Heart rate from the watch."
        case 100?: return "Heart rate from the Polar armband."
        case let p?: return "Heart rate from the Polar armband (\(p)% of the time) and the watch."
        }
    }
}

public struct SessionLabel: Codable, Equatable, Sendable {
    public let t: Int
    public let label: String

    public init(t: Int, label: String) { self.t = t; self.label = label }

    // [t, "label"], as session-format.js writes it.
    public init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        t = try c.decode(Int.self)
        label = try c.decode(String.self)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.unkeyedContainer()
        try c.encode(t)
        try c.encode(label)
    }
}

public struct SessionSplit: Codable, Equatable, Sendable {
    public let n: Int
    public let atS: Int
    public let tookS: Int
    public let paceSecKm: Double
}

/// What the athlete said after the run, on the watch.
public struct Effort: Codable, Equatable, Sendable {
    /// Session RPE, 1-10.
    public var rpe: Int?
    /// The talk test: could you still talk when the ceiling called a walk?
    public var talk: TalkAnswer?

    public init(rpe: Int? = nil, talk: TalkAnswer? = nil) {
        self.rpe = rpe
        self.talk = talk
    }
}

public struct SessionLog: Codable, Equatable, Sendable {
    public let t: Int
    public let msg: String
}

public struct SessionHrBlocks: Codable, Equatable, Sendable {
    public let runBlocks: Int
    public let blocksPlanned: Int?
    public let blocksFull: Int
    public let blocksCut: Int
    public let runningTargetS: Int?
    public let runBlockTargetS: Int
    public let runningS: Int
    public let longestRunBlockS: Int
    public let walkS: Int
    public let peakRunHr: Int?
    public let ceilingBpm: Int
    public let floorBpm: Int
    public let endedBy: String?
    public let governedBy: String
    public let warmupSkippedAtS: Int?

    public init(runBlocks: Int, blocksPlanned: Int?, blocksFull: Int, blocksCut: Int, runningTargetS: Int?,
                runBlockTargetS: Int, runningS: Int, longestRunBlockS: Int, walkS: Int, peakRunHr: Int?,
                ceilingBpm: Int, floorBpm: Int, endedBy: String?, governedBy: String, warmupSkippedAtS: Int?) {
        self.runBlocks = runBlocks; self.blocksPlanned = blocksPlanned; self.blocksFull = blocksFull
        self.blocksCut = blocksCut; self.runningTargetS = runningTargetS; self.runBlockTargetS = runBlockTargetS
        self.runningS = runningS; self.longestRunBlockS = longestRunBlockS; self.walkS = walkS
        self.peakRunHr = peakRunHr; self.ceilingBpm = ceilingBpm; self.floorBpm = floorBpm
        self.endedBy = endedBy; self.governedBy = governedBy; self.warmupSkippedAtS = warmupSkippedAtS
    }

    init(_ s: HrBlockSummary, plan: RunPlan, governedBy: String = "hr") {
        runBlocks = s.runBlocks
        blocksPlanned = s.blocksPlanned
        blocksFull = s.blocksFull
        blocksCut = s.blocksCut
        runningTargetS = s.runningTargetS.map { Int($0.rounded()) }
        runBlockTargetS = Int((plan.runMin * 60).rounded())
        runningS = Int(s.runningS.rounded())
        longestRunBlockS = Int(s.longestRunBlockS.rounded())
        walkS = Int(s.walkS.rounded())
        peakRunHr = s.peakRunHr.map { Int($0.rounded()) }
        ceilingBpm = Int(s.ceilingBpm.rounded())
        floorBpm = Int(s.floorBpm.rounded())
        endedBy = s.endedBy
        self.governedBy = governedBy
        warmupSkippedAtS = s.warmupSkippedAtS.map { Int($0.rounded()) }
    }
}

public struct SessionStats: Codable, Equatable, Sendable {
    public let durationS: Int
    public let movingS: Int
    public let distanceM: Int
    public let avgPaceSecKm: Double?
    public let avgHr: Int?
    public let maxHr: Int?
    public let minHr: Int?
    public let hrCoveragePct: Int
    public let runningS: Int?
    public let ascentM: Int?
    public let descentM: Int?
    public let gradeKnownPct: Int?
    public let splits: [SessionSplit]?
    public let source: String
    public let hrBlocks: SessionHrBlocks?
    /// Watch extras: steps per minute and watts while running, and the armband's share of heart rate.
    public var avgCadence: Int? = nil
    public var avgPowerW: Int? = nil
    public var hrBandPct: Int? = nil
    /// Heart-rate seconds the cleaner rated good (≥ 0.7), GPS coverage of the moving time, and where the
    /// distance came from (`DistanceFusion`), percent / text (watch runs from 0.15).
    public var hrGoodPct: Int? = nil
    public var gpsCoveragePct: Int? = nil
    public var distanceBy: String? = nil
}

/// The web app's compact session (session-format.js, schema_version 2), plus the plan it ran.
public struct CompactSession: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let startedAt: String
    public let title: String
    public let mode: String
    public let surface: String
    public let notes: String
    public let stats: SessionStats
    public let stepS: Int
    public let t0: Int
    public let nFull: Int
    public let t: [Int]
    public var hr: [Int?]
    public let spd: [Int?]
    public let grd: [Int?]
    public let acc: [Int?]
    public let labels: [SessionLabel]
    public let route: [[Double]]
    public let log: [SessionLog]
    public let plan: RunPlan
    /// Barometric altitude, decimetres relative to the start (watch only; the web app has none).
    public let alt: [Int?]?
    /// The athlete's own rating, added after the run.
    public var effort: Effort?
    /// Steps per minute and running power (W), five-second grid like `hr` (watch runs only).
    public var cad: [Int?]? = nil
    public var pwr: [Int?]? = nil
    /// DFA-α1 windows from a chest strap's beat-to-beat intervals: [t, heart rate, α1].
    public var dfa: [[Double]]? = nil
    /// Seconds from the start for each route point (watch runs from 0.12 on; older runs spread the
    /// route evenly in time instead).
    public var routeT: [Int]? = nil
    /// The heart-rate cleaner's quality, 0–100, on the same grid as `hr` (watch runs from 0.15).
    public var hrq: [Int?]? = nil

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version", startedAt = "started_at", title, mode, surface, notes, stats
        case stepS = "step_s", t0, nFull = "n_full", t, hr, spd, grd, acc, labels, route, log, plan, alt, effort, cad, pwr, dfa
        case routeT = "route_t", hrq
    }

    /// The text to paste: one line, keys in a stable order.
    public func json(pretty: Bool = false) -> String {
        let enc = JSONEncoder()
        enc.outputFormatting = pretty ? [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
                                      : [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? enc.encode(self) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }

    public static func decode(_ data: Data) throws -> CompactSession {
        try JSONDecoder().decode(CompactSession.self, from: data)
    }
}

// MARK: - Reading the web app's sessions too
//
// A session pasted from the web app (Bluefy) or restored from its backup has the same shape but no
// `plan`, no `alt`/`effort`, a `stats` with different extras, and numbers that are sometimes decimals.
// These decoders accept both, so Bluefy runs and watch runs sit in one history.

extension KeyedDecodingContainer {
    func lenientInt(_ k: Key) -> Int? {
        if let v = try? decodeIfPresent(Int.self, forKey: k) { return v }
        if let v = try? decodeIfPresent(Double.self, forKey: k), v.isFinite { return Int(v.rounded()) }
        return nil
    }

    func lenientDouble(_ k: Key) -> Double? { try? decodeIfPresent(Double.self, forKey: k) }

    func lenientInts(_ k: Key) -> [Int?] {
        ((try? decodeIfPresent([Double?].self, forKey: k)) ?? nil)?.map { $0.flatMap { $0.isFinite ? Int($0.rounded()) : nil } } ?? []
    }
}

extension SessionHrBlocks {
    enum CodingKeys: String, CodingKey {
        case runBlocks, blocksPlanned, blocksFull, blocksCut, runningTargetS, runBlockTargetS, runningS, longestRunBlockS
        case walkS, peakRunHr, ceilingBpm, floorBpm, endedBy, governedBy, warmupSkippedAtS
    }

    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        self.init(runBlocks: c.lenientInt(.runBlocks) ?? 0, blocksPlanned: c.lenientInt(.blocksPlanned),
                  blocksFull: c.lenientInt(.blocksFull) ?? 0, blocksCut: c.lenientInt(.blocksCut) ?? 0,
                  runningTargetS: c.lenientInt(.runningTargetS), runBlockTargetS: c.lenientInt(.runBlockTargetS) ?? 0,
                  runningS: c.lenientInt(.runningS) ?? 0, longestRunBlockS: c.lenientInt(.longestRunBlockS) ?? 0,
                  walkS: c.lenientInt(.walkS) ?? 0, peakRunHr: c.lenientInt(.peakRunHr),
                  ceilingBpm: c.lenientInt(.ceilingBpm) ?? 0, floorBpm: c.lenientInt(.floorBpm) ?? 0,
                  endedBy: try? c.decodeIfPresent(String.self, forKey: .endedBy),
                  governedBy: (try? c.decodeIfPresent(String.self, forKey: .governedBy)) ?? "time",
                  warmupSkippedAtS: c.lenientInt(.warmupSkippedAtS))
    }
}

extension SessionStats {
    enum CodingKeys: String, CodingKey {
        case durationS, movingS, distanceM, avgPaceSecKm, avgHr, maxHr, minHr, hrCoveragePct, runningS
        case ascentM, descentM, gradeKnownPct, splits, source, hrBlocks, avgCadence, avgPowerW, hrBandPct
        case hrGoodPct, gpsCoveragePct, distanceBy
    }

    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        durationS = c.lenientInt(.durationS) ?? 0
        movingS = c.lenientInt(.movingS) ?? 0
        distanceM = c.lenientInt(.distanceM) ?? 0
        avgPaceSecKm = c.lenientDouble(.avgPaceSecKm)
        avgHr = c.lenientInt(.avgHr)
        maxHr = c.lenientInt(.maxHr)
        minHr = c.lenientInt(.minHr)
        hrCoveragePct = c.lenientInt(.hrCoveragePct) ?? 0
        runningS = c.lenientInt(.runningS)
        ascentM = c.lenientInt(.ascentM)
        descentM = c.lenientInt(.descentM)
        gradeKnownPct = c.lenientInt(.gradeKnownPct)
        splits = try? c.decodeIfPresent([SessionSplit].self, forKey: .splits)
        source = (try? c.decodeIfPresent(String.self, forKey: .source)) ?? "web"
        hrBlocks = try? c.decodeIfPresent(SessionHrBlocks.self, forKey: .hrBlocks)
        avgCadence = c.lenientInt(.avgCadence)
        avgPowerW = c.lenientInt(.avgPowerW)
        hrBandPct = c.lenientInt(.hrBandPct)
        hrGoodPct = c.lenientInt(.hrGoodPct)
        gpsCoveragePct = c.lenientInt(.gpsCoveragePct)
        distanceBy = try? c.decodeIfPresent(String.self, forKey: .distanceBy)
    }

    static let empty = SessionStats(durationS: 0, movingS: 0, distanceM: 0, avgPaceSecKm: nil, avgHr: nil, maxHr: nil,
                                    minHr: nil, hrCoveragePct: 0, runningS: nil, ascentM: nil, descentM: nil,
                                    gradeKnownPct: nil, splits: nil, source: "web", hrBlocks: nil)
}

extension SessionSplit {
    enum CodingKeys: String, CodingKey { case n, atS, tookS, paceSecKm }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        self.init(n: c.lenientInt(.n) ?? 0, atS: c.lenientInt(.atS) ?? 0, tookS: c.lenientInt(.tookS) ?? 0,
                  paceSecKm: c.lenientDouble(.paceSecKm) ?? 0)
    }
}

extension SessionLog {
    enum CodingKeys: String, CodingKey { case t, msg }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        self.init(t: c.lenientInt(.t) ?? 0, msg: (try? c.decode(String.self, forKey: .msg)) ?? "")
    }
}

extension RunPlan {
    /// The plan a web session ran, from its title ("Run-walk: 5 blocks of up to 4 min") and its blocks.
    public static func from(title: String, blocks: SessionHrBlocks?) -> RunPlan {
        var p = RunPlan.standard
        let nums = title.split(whereSeparator: { !"0123456789.".contains($0) }).compactMap { Double($0) }
        if title.hasPrefix("Run-walk"), nums.count >= 2 { p.reps = Int(nums[0]); p.runMin = nums[1] }
        if let b = blocks {
            if b.ceilingBpm > 0 { p.ceilingBpm = Double(b.ceilingBpm) }
            if b.floorBpm > 0 { p.floorBpm = Double(b.floorBpm) }
            if let planned = b.blocksPlanned, planned > 0 { p.reps = planned }
            if b.runBlockTargetS > 0 { p.runMin = Double(b.runBlockTargetS) / 60 }
        }
        if let i = Ladder.rungs.firstIndex(where: { $0.reps == p.reps && $0.runMin == p.runMin }) {
            p.walkMin = max(0.5, Ladder.rungs[i].walkMin)
        }
        return p
    }
}

extension CompactSession {
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        let stats = (try? c.decodeIfPresent(SessionStats.self, forKey: .stats)) ?? .empty
        let title = (try? c.decodeIfPresent(String.self, forKey: .title)) ?? "Session"
        let t = c.lenientInts(.t).compactMap { $0 }
        self.init(
            schemaVersion: c.lenientInt(.schemaVersion) ?? 2,
            startedAt: try c.decode(String.self, forKey: .startedAt),
            title: title,
            mode: (try? c.decodeIfPresent(String.self, forKey: .mode)) ?? "intervals",
            surface: (try? c.decodeIfPresent(String.self, forKey: .surface)) ?? "road",
            notes: (try? c.decodeIfPresent(String.self, forKey: .notes)) ?? "",
            stats: stats,
            stepS: c.lenientInt(.stepS) ?? 5,
            t0: c.lenientInt(.t0) ?? 0,
            nFull: c.lenientInt(.nFull) ?? t.count,
            t: t,
            hr: Self.fit(c.lenientInts(.hr), t.count),
            spd: Self.fit(c.lenientInts(.spd), t.count),
            grd: Self.fit(c.lenientInts(.grd), t.count),
            acc: Self.fit(c.lenientInts(.acc), t.count),
            labels: (try? c.decodeIfPresent([SessionLabel].self, forKey: .labels)) ?? [],
            route: ((try? c.decodeIfPresent([[Double]].self, forKey: .route)) ?? nil) ?? [],
            log: (try? c.decodeIfPresent([SessionLog].self, forKey: .log)) ?? [],
            plan: (try? c.decodeIfPresent(RunPlan.self, forKey: .plan)) ?? RunPlan.from(title: title, blocks: stats.hrBlocks),
            alt: (try? c.decodeIfPresent([Int?].self, forKey: .alt)) ?? nil,
            effort: (try? c.decodeIfPresent(Effort.self, forKey: .effort)) ?? nil,
            cad: c.contains(.cad) ? Self.fit(c.lenientInts(.cad), t.count) : nil,
            pwr: c.contains(.pwr) ? Self.fit(c.lenientInts(.pwr), t.count) : nil,
            dfa: (try? c.decodeIfPresent([[Double]].self, forKey: .dfa)) ?? nil)
        let rt = c.lenientInts(.routeT).compactMap { $0 }
        if !rt.isEmpty, rt.count == route.count { routeT = rt }
        if c.contains(.hrq) { hrq = Self.fit(c.lenientInts(.hrq), t.count) }
    }

    /// Seconds from the start for route point `i`: recorded, or spread evenly over the run.
    public func routeTime(_ i: Int) -> Double {
        if let rt = routeT, rt.indices.contains(i) { return Double(rt[i]) }
        let total = Double(t.last ?? stats.durationS)
        return route.count > 1 ? total * Double(i) / Double(route.count - 1) : 0
    }

    /// Arrays as long as the time axis (a hand-edited or truncated file must not crash a chart).
    static func fit(_ xs: [Int?], _ n: Int) -> [Int?] {
        xs.count >= n ? Array(xs.prefix(n)) : xs + Array(repeating: nil, count: n - xs.count)
    }

    /// Where a session came from, for the list.
    public var fromWatch: Bool { stats.source == "watch" }
}
