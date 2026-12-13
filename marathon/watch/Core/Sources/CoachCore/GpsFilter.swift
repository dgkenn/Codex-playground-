// GPS a runner can trust: position, pace and distance the way a good GPS watch post-processes them.
//
//   GpsKalman   a constant-velocity Kalman filter in local metres (east, north) fed by every fix with
//               its own accuracy (σ = accuracy / 1.5 per axis; Apple's accuracy is a 68% radius), its
//               Doppler velocity (speed + course, the most precise thing a receiver measures), a "still"
//               measurement when the pedometer and the speed both say stopped (no drift at a red light),
//               and the stride speed under trees or between buildings. A fix more than 3.7 σ from where
//               the runner should be (χ² 13.8, two degrees of freedom) is an outlier and is dropped;
//               six in a row means the filter, not the fix, is lost, and it restarts there.
//               At the finish a Rauch–Tung–Striebel pass runs backwards over every step (the smoother
//               pyehicle and FilterPy implement): each point is then estimated from the fixes before
//               AND after it, which straightens straights and keeps corners. Distance is measured
//               along that smoothed line.
//   StrideModel metres per step, learned on the athlete's own good-GPS running and walking; gives speed
//               from cadence when GPS is poor or absent (and treadmill-free indoor estimates).
//   DistanceFusion  the final distance: the smoothed GPS line and the watch's own distance (Apple's
//               fused GPS + accelerometer, or the iPhone pedometer) weighed by how much of the run the
//               GPS covered; the per-second trace takes its shape from the smoothed line.

import Foundation

public struct GpsFix: Equatable, Sendable {
    public let t: Double
    public let lat: Double
    public let lon: Double
    public let accuracyM: Double
    /// Doppler speed (m/s) and its accuracy; course in degrees clockwise from north and its accuracy.
    public let speed: Double?
    public let speedAccuracy: Double?
    public let course: Double?
    public let courseAccuracy: Double?

    public init(t: Double, lat: Double, lon: Double, accuracyM: Double, speed: Double? = nil, speedAccuracy: Double? = nil,
                course: Double? = nil, courseAccuracy: Double? = nil) {
        self.t = t; self.lat = lat; self.lon = lon; self.accuracyM = accuracyM
        self.speed = speed.flatMap { $0 >= 0 ? $0 : nil }
        self.speedAccuracy = speedAccuracy.flatMap { $0 >= 0 ? $0 : nil }
        self.course = course.flatMap { $0 >= 0 ? $0 : nil }
        self.courseAccuracy = courseAccuracy.flatMap { $0 >= 0 ? $0 : nil }
    }
}

/// 4×4 and 2×2 helpers, row-major.
enum Mat {
    static func mul(_ a: [Double], _ b: [Double], _ n: Int, _ m: Int, _ p: Int) -> [Double] {
        var c = [Double](repeating: 0, count: n * p)
        for i in 0..<n { for k in 0..<m { let aik = a[i * m + k]; if aik == 0 { continue }; for j in 0..<p { c[i * p + j] += aik * b[k * p + j] } } }
        return c
    }
    static func t(_ a: [Double], _ n: Int, _ m: Int) -> [Double] {
        var c = [Double](repeating: 0, count: n * m)
        for i in 0..<n { for j in 0..<m { c[j * n + i] = a[i * m + j] } }
        return c
    }
    static func add(_ a: [Double], _ b: [Double]) -> [Double] { zip(a, b).map { $0 + $1 } }
    static func sub(_ a: [Double], _ b: [Double]) -> [Double] { zip(a, b).map { $0 - $1 } }
    static func eye(_ n: Int) -> [Double] { (0..<(n * n)).map { $0 / n == $0 % n ? 1 : 0 } }
    /// Gauss–Jordan inverse; nil if singular.
    static func inv(_ a: [Double], _ n: Int) -> [Double]? {
        var m = a, r = eye(n)
        for c in 0..<n {
            var piv = c
            for i in c..<n where abs(m[i * n + c]) > abs(m[piv * n + c]) { piv = i }
            guard abs(m[piv * n + c]) > 1e-12 else { return nil }
            if piv != c { for j in 0..<n { m.swapAt(c * n + j, piv * n + j); r.swapAt(c * n + j, piv * n + j) } }
            let d = m[c * n + c]
            for j in 0..<n { m[c * n + j] /= d; r[c * n + j] /= d }
            for i in 0..<n where i != c {
                let f = m[i * n + c]
                if f == 0 { continue }
                for j in 0..<n { m[i * n + j] -= f * m[c * n + j]; r[i * n + j] -= f * r[c * n + j] }
            }
        }
        return r
    }
}

public struct SmoothedPoint: Equatable, Sendable {
    public let t: Double
    public let lat: Double
    public let lon: Double
    public let speed: Double
    public let segment: Int
}

public final class GpsKalman {
    /// Running accelerations (m/s²): how quickly velocity may change between fixes.
    public static let accelSigma = 1.2
    /// Outlier gate, χ² with two degrees of freedom (99.9%).
    public static let gate = 13.8
    public static let maxAccuracyM = 65.0

    struct Step {
        var t: Double
        var dt: Double
        var xPrior: [Double]
        var pPrior: [Double]
        var x: [Double]
        var p: [Double]
        var segment: Int
        var measured: Bool
    }

    private var lat0: Double?
    private var lon0 = 0.0
    private var kx = 111_320.0
    private let ky = 111_320.0
    private var steps: [Step] = []
    private var segment = 0
    private var needsInit = true
    private var rejectRun = 0
    public private(set) var fixesUsed = 0
    public private(set) var fixesRejected = 0
    public private(set) var restarts = 0
    /// Distance along the filtered track so far (live), metres.
    public private(set) var distanceM = 0.0
    /// Time of the last fix used, and of every fix used.
    public private(set) var lastFixT: Double?
    public private(set) var fixTimes: [Double] = []

    public init() {}

    public var hasState: Bool { !needsInit && !steps.isEmpty }
    var x: [Double] { steps.last?.x ?? [0, 0, 0, 0] }
    var p: [Double] { steps.last?.p ?? Mat.eye(4) }

    /// Filtered speed (m/s) and its 1-σ.
    public var speed: Double? { hasState ? (x[2] * x[2] + x[3] * x[3]).squareRoot() : nil }
    public var speedSigma: Double? { hasState ? ((p[10] + p[15]) / 2).squareRoot() : nil }
    public var positionSigma: Double? { hasState ? ((p[0] + p[5]) / 2).squareRoot() : nil }
    public var heading: (Double, Double)? {
        guard let v = speed, v > 0.5 else { return nil }
        return (x[2] / v, x[3] / v)
    }

    func local(_ lat: Double, _ lon: Double) -> (Double, Double) {
        if lat0 == nil { lat0 = lat; lon0 = lon; kx = 111_320 * cos(lat * .pi / 180) }
        return ((lon - lon0) * kx, (lat - lat0!) * ky)
    }

    func geo(_ e: Double, _ n: Double) -> (Double, Double) { (lat0! + n / ky, lon0 + e / kx) }

    /// The run paused or the filter must not join what comes next to what came before.
    public func breakSegment() {
        guard !needsInit else { return }
        needsInit = true
        segment += 1
    }

    private func predict(to t: Double) {
        guard var last = steps.last else { return }
        let dt = max(0, t - last.t)
        if dt == 0 { return }
        let f: [Double] = [1, 0, dt, 0, 0, 1, 0, dt, 0, 0, 1, 0, 0, 0, 0, 1]
        let q2 = Self.accelSigma * Self.accelSigma
        let a = dt * dt * dt * dt / 4 * q2, b = dt * dt * dt / 2 * q2, c = dt * dt * q2
        let q: [Double] = [a, 0, b, 0, 0, a, 0, b, b, 0, c, 0, 0, b, 0, c]
        let xp = Mat.mul(f, last.x, 4, 4, 1)
        let pp = Mat.add(Mat.mul(Mat.mul(f, last.p, 4, 4, 4), Mat.t(f, 4, 4), 4, 4, 4), q)
        last = Step(t: t, dt: dt, xPrior: xp, pPrior: pp, x: xp, p: pp, segment: segment, measured: false)
        steps.append(last)
    }

    /// Kalman update of the newest step with a 2-D measurement z = H x + noise (H picks position or velocity).
    @discardableResult
    private func update(z: [Double], velocity: Bool, r: [Double], gate: Bool) -> Bool {
        guard var s = steps.last else { return false }
        let h: [Double] = velocity ? [0, 0, 1, 0, 0, 0, 0, 1] : [1, 0, 0, 0, 0, 1, 0, 0]
        let y = Mat.sub(z, Mat.mul(h, s.x, 2, 4, 1))
        let ht = Mat.t(h, 2, 4)
        let sMat = Mat.add(Mat.mul(Mat.mul(h, s.p, 2, 4, 4), ht, 2, 4, 2), r)
        guard let si = Mat.inv(sMat, 2) else { return false }
        if gate {
            let d2 = Mat.mul(Mat.mul(Mat.t(y, 2, 1), si, 1, 2, 2), y, 1, 2, 1)[0]
            if d2 > Self.gate { return false }
        }
        let k = Mat.mul(Mat.mul(s.p, ht, 4, 4, 2), si, 4, 2, 2)
        s.x = Mat.add(s.x, Mat.mul(k, y, 4, 2, 1))
        s.p = Mat.mul(Mat.sub(Mat.eye(4), Mat.mul(k, h, 4, 2, 4)), s.p, 4, 4, 4)
        s.measured = true
        steps[steps.count - 1] = s
        return true
    }

    private func start(_ f: GpsFix) {
        let (e, n) = local(f.lat, f.lon)
        var vx = 0.0, vy = 0.0, pv = 4.0
        if let v = f.speed, let c = f.course { vx = v * sin(c * .pi / 180); vy = v * cos(c * .pi / 180); pv = 1 }
        let sp = max(f.accuracyM, 3) / 1.5
        steps.append(Step(t: f.t, dt: 0, xPrior: [e, n, vx, vy], pPrior: [sp * sp, 0, 0, 0, 0, sp * sp, 0, 0, 0, 0, pv, 0, 0, 0, 0, pv],
                          x: [e, n, vx, vy], p: [sp * sp, 0, 0, 0, 0, sp * sp, 0, 0, 0, 0, pv, 0, 0, 0, 0, pv],
                          segment: segment, measured: true))
        needsInit = false
        rejectRun = 0
        lastFixT = f.t
        fixTimes.append(f.t)
    }

    /// A GPS fix. Returns false when it was rejected (too poor, out of order, or an outlier).
    @discardableResult
    public func fix(_ f: GpsFix) -> Bool {
        guard f.accuracyM >= 0, f.accuracyM <= Self.maxAccuracyM else { fixesRejected += 1; return false }
        if needsInit { start(f); fixesUsed += 1; return true }
        guard let last = steps.last else { start(f); return true }
        // A fix that is a little older than the newest step (the tick ran first) is applied there, with
        // the distance moved in between added to its noise.
        let lateS = max(0, last.t - f.t)
        guard lateS <= 3 else { fixesRejected += 1; return false }
        let before = (last.x[0], last.x[1])
        predict(to: max(f.t, last.t))
        let (e, n) = local(f.lat, f.lon)
        let moved = (speed ?? 0) * lateS
        let sp = max(f.accuracyM, 3) / 1.5
        let rp = sp * sp + moved * moved
        guard update(z: [e, n], velocity: false, r: [rp, 0, 0, rp], gate: true) else {
            fixesRejected += 1
            rejectRun += 1
            if rejectRun >= 6, f.accuracyM <= 20 { restarts += 1; segment += 1; start(f) }
            return false
        }
        rejectRun = 0
        if let v = f.speed, let c = f.course, let sa = f.speedAccuracy, sa > 0, sa <= 1.5, lateS == 0 {
            let ca = (f.courseAccuracy ?? 30) * .pi / 180
            let rv = sa * sa + (v * ca) * (v * ca) / 2
            update(z: [v * sin(c * .pi / 180), v * cos(c * .pi / 180)], velocity: true, r: [rv, 0, 0, rv], gate: true)
        }
        fixesUsed += 1
        lastFixT = f.t
        fixTimes.append(f.t)
        advanceDistance(from: before)
        return true
    }

    /// Stopped (pedometer and speed agree): velocity is zero.
    public func still(at t: Double) {
        guard hasState, let last = steps.last, t >= last.t else { return }
        predict(to: t)
        update(z: [0, 0], velocity: true, r: [0.02, 0, 0, 0.02], gate: false)
    }

    /// Speed from the stride (or Apple's running speed) along the current heading, when GPS is weak.
    public func speedHint(_ v: Double, sigma: Double, at t: Double) {
        guard hasState, let last = steps.last, t >= last.t, let (ux, uy) = heading else { return }
        let before = (last.x[0], last.x[1])
        predict(to: t)
        update(z: [v * ux, v * uy], velocity: true, r: [sigma * sigma, 0, 0, sigma * sigma], gate: true)
        advanceDistance(from: before)
    }

    private func advanceDistance(from before: (Double, Double)) {
        guard let s = steps.last else { return }
        let dx = s.x[0] - before.0, dy = s.x[1] - before.1
        let d = (dx * dx + dy * dy).squareRoot()
        // Only while moving, and never more than a fast runner covers in that time.
        if (speed ?? 0) > 0.4 { distanceM += min(d, max(1, s.dt) * 9) }
    }

    /// Rauch–Tung–Striebel smoothing over every step, segment by segment.
    public func smoothed() -> [SmoothedPoint] {
        guard lat0 != nil, !steps.isEmpty else { return [] }
        var xs = steps.map(\.x)
        for k in stride(from: steps.count - 2, through: 0, by: -1) {
            let nxt = steps[k + 1]
            guard nxt.segment == steps[k].segment, nxt.dt > 0 else { continue }
            let dt = nxt.dt
            let f: [Double] = [1, 0, dt, 0, 0, 1, 0, dt, 0, 0, 1, 0, 0, 0, 0, 1]
            guard let ppInv = Mat.inv(nxt.pPrior, 4) else { continue }
            let c = Mat.mul(Mat.mul(steps[k].p, Mat.t(f, 4, 4), 4, 4, 4), ppInv, 4, 4, 4)
            xs[k] = Mat.add(steps[k].x, Mat.mul(c, Mat.sub(xs[k + 1], nxt.xPrior), 4, 4, 1))
        }
        return steps.indices.map { i in
            let (lat, lon) = geo(xs[i][0], xs[i][1])
            return SmoothedPoint(t: steps[i].t, lat: lat, lon: lon,
                                 speed: (xs[i][2] * xs[i][2] + xs[i][3] * xs[i][3]).squareRoot(), segment: steps[i].segment)
        }
    }

    /// Cumulative distance along the smoothed line (only while moving), one entry per smoothed point.
    public static func cumulative(_ pts: [SmoothedPoint]) -> [Double] {
        var out: [Double] = [], acc = 0.0
        for i in pts.indices {
            if i > 0, pts[i].segment == pts[i - 1].segment, max(pts[i].speed, pts[i - 1].speed) > 0.3 {
                let a = RoutePoint(t: 0, lat: pts[i - 1].lat, lon: pts[i - 1].lon), b = RoutePoint(t: 0, lat: pts[i].lat, lon: pts[i].lon)
                acc += RouteTrace.distance(a, b)
            }
            out.append(acc)
        }
        return out
    }
}

/// Metres per step, learned from the athlete's own running and walking on good GPS.
public struct StrideModel: Codable, Equatable, Sendable {
    public var runM: Double?
    public var walkM: Double?
    public var runN = 0
    public var walkN = 0

    public init() {}

    public static let runCadence = 140.0

    /// One second of good data: GPS speed (σ under 0.2 m/s) and cadence.
    public mutating func learn(speed v: Double, cadence spm: Double) {
        guard spm >= 60, spm <= 240 else { return }
        let l = v / (spm / 60)
        if spm >= Self.runCadence {
            guard v >= 1.6, v <= 7, l >= 0.5, l <= 2.2 else { return }
            runM = runM.map { $0 + (l - $0) * (runN < 300 ? 1 / Double(runN + 1) : 0.003) } ?? l
            runN += 1
        } else {
            guard v >= 0.6, v <= 2.4, l >= 0.3, l <= 1.2 else { return }
            walkM = walkM.map { $0 + (l - $0) * (walkN < 300 ? 1 / Double(walkN + 1) : 0.003) } ?? l
            walkN += 1
        }
    }

    /// Speed from cadence, once at least a minute of that gait has been learned.
    public func speed(cadence spm: Double) -> Double? {
        guard spm >= 60 else { return nil }
        if spm >= Self.runCadence { return runN >= 60 ? runM.map { $0 * spm / 60 } : nil }
        return walkN >= 60 ? walkM.map { $0 * spm / 60 } : nil
    }
}

public enum DistanceFusion {
    /// The final distance: the smoothed GPS line and an independent distance (Apple's, or the iPhone
    /// pedometer's), weighed by their uncertainty. `coverage` is the share of moving time the GPS line covers.
    public static func combine(trackM: Double?, coverage: Double, otherM: Double?, otherSigma: Double = 0.015) -> (m: Double, how: String)? {
        let track = trackM.flatMap { $0 > 50 && coverage >= 0.6 ? $0 : nil }
        switch (track, otherM.flatMap { $0 > 0 ? $0 : nil }) {
        case (nil, nil): return nil
        case let (t?, nil): return (t, "GPS line")
        case let (nil, o?): return (o, "watch")
        case let (t?, o?):
            // The line is good to ~1% with full coverage, worse the more of the run it missed.
            let st = 0.01 + 0.1 * (1 - coverage), so = otherSigma
            let wt = 1 / (st * st), wo = 1 / (so * so)
            // Far apart: one of them is wrong; trust the line when it covers nearly everything.
            if abs(t - o) / o > 0.08 { return coverage >= 0.9 ? (t, "GPS line (watch differed)") : (o, "watch (GPS line differed)") }
            return ((t * wt + o * wo) / (wt + wo), "GPS line and watch")
        }
    }

    /// Per-second distance for the final run: the smoothed line's shape where it covers the run, the live
    /// distance's increments elsewhere, scaled to `total`.
    public static func reshape(t: [Int], live: [Double?], track: [(t: Double, cum: Double)], total: Double) -> [Double?] {
        guard !t.isEmpty else { return [] }
        var j = 0
        func trackAt(_ x: Double) -> Double? {
            guard track.count >= 2 else { return nil }
            while j + 1 < track.count && track[j + 1].t < x { j += 1 }
            guard j + 1 < track.count, track[j].t <= x, track[j + 1].t >= x, track[j + 1].t - track[j].t <= 6 else { return nil }
            let a = track[j], b = track[j + 1]
            let u = b.t > a.t ? (x - a.t) / (b.t - a.t) : 0
            return a.cum + u * (b.cum - a.cum)
        }
        let base = t.map { trackAt(Double($0)) }
        var cum = [Double](repeating: 0, count: t.count)
        for i in 1..<t.count {
            var inc = 0.0
            if let a = base[i - 1], let b = base[i] { inc = b - a }
            else if let a = live[i - 1], let b = live[i] { inc = b - a }
            cum[i] = cum[i - 1] + max(0, inc)
        }
        let raw = cum.last ?? 0
        guard raw > 0 else { return live }
        let k = total / raw
        return cum.map { $0 * k }
    }
}
