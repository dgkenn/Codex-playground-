// What the watch believes, second by second, from more than one sensor.
//
//   HrFusion     heart rate from the Polar armband (Bluetooth, on the upper arm) and the watch's own
//                wrist sensor. The armband leads while it is fresh; the wrist fills in when it drops.
//                When both are live and disagree, the armband wins, and if the wrist reading sits on
//                the step rate it is "cadence lock" (a wrist sensor counting footfalls), which is logged.
//   SpeedFilter  pace from Apple's own running speed (GPS and accelerometer, calibrated to the
//                athlete), else the GPS Doppler speed when its accuracy is good, else the distance
//                trace; smoothed so the face does not jump with every stride.

import Foundation

public enum HrSource: String, Codable, Sendable {
    case band, wrist
}

public final class HrFusion {
    /// A reading older than this is not current.
    public static let bandFreshS = 4.0
    // Apple Watch updates heart rate every 1–5 s mid-workout, longer when the arm swings hard: 10 s keeps
    // the face from flickering to "--" between good readings.
    public static let wristFreshS = 10.0
    /// Disagreement that counts, and for how long, before it is called.
    public static let disagreeBpm = 15.0
    public static let disagreeForS = 20.0

    public private(set) var band: (bpm: Double, at: Double)?
    public private(set) var wrist: (bpm: Double, at: Double)?
    public private(set) var cadence: (spm: Double, at: Double)?
    /// Seconds each source was the one used.
    public private(set) var usedS: [HrSource: Double] = [:]
    private var lastT: Double?
    private var disagreeSince: Double?
    private var calledDisagreement = false

    public init() {}

    public func band(_ bpm: Double, at t: Double) { if bpm > 30 && bpm < 230 { band = (bpm, t) } }
    public func wrist(_ bpm: Double, at t: Double) { if bpm > 30 && bpm < 230 { wrist = (bpm, t) } }
    public func cadence(_ spm: Double, at t: Double) { if spm >= 0 { cadence = (spm, t) } }

    public struct Reading: Equatable, Sendable {
        public let bpm: Double
        public let source: HrSource
    }

    /// The heart rate to use at `t`, and anything worth a log line (said once).
    public func read(at t: Double) -> (reading: Reading?, note: String?) {
        defer { lastT = t }
        let dt = lastT.map { min(max(t - $0, 0), 2) } ?? 0
        let b = band.flatMap { t - $0.at <= Self.bandFreshS ? $0.bpm : nil }
        let w = wrist.flatMap { t - $0.at <= Self.wristFreshS ? $0.bpm : nil }
        var note: String?
        if let b, let w, abs(b - w) >= Self.disagreeBpm {
            if disagreeSince == nil { disagreeSince = t }
            if !calledDisagreement, t - disagreeSince! >= Self.disagreeForS {
                calledDisagreement = true
                if let c = cadence, t - c.at <= 10, c.spm > 120, abs(w - c.spm) <= 6 {
                    note = "the wrist reads \(Int(w)), close to your step rate (\(Int(c.spm))/min): cadence lock. Following the armband (\(Int(b)))."
                } else {
                    note = "armband \(Int(b)) and wrist \(Int(w)) disagree; following the armband."
                }
            }
        } else {
            disagreeSince = nil
        }
        let r: Reading? = b.map { Reading(bpm: $0, source: .band) } ?? w.map { Reading(bpm: $0, source: .wrist) }
        if let r { usedS[r.source, default: 0] += dt }
        return (r, note)
    }

    /// Share of the time with heart rate that came from the armband, percent.
    public var bandPct: Int? {
        let total = usedS.values.reduce(0, +)
        return total > 0 ? Int(((usedS[.band] ?? 0) / total * 100).rounded()) : nil
    }
}

public final class SpeedFilter {
    public static let appleFreshS = 6.0
    public static let gpsFreshS = 4.0
    /// GPS speed is used only when the receiver says it is this good (m/s).
    public static let gpsGoodAccuracy = 0.6
    /// Smoothing time constant, seconds.
    public let tauS: Double

    private var apple: (v: Double, at: Double)?
    private var gps: (v: Double, at: Double)?
    private var smoothed: Double?
    private var lastT: Double?
    public private(set) var source: String?

    public init(tauS: Double = 6) { self.tauS = tauS }

    public func apple(_ mps: Double, at t: Double) { if mps >= 0 && mps < 12 { apple = (mps, t) } }

    /// A GPS fix's own speed (Doppler) and its accuracy; negative values mean unknown and are ignored.
    public func gps(_ mps: Double, accuracy: Double, at t: Double) {
        guard mps >= 0, mps < 12, accuracy >= 0, accuracy <= Self.gpsGoodAccuracy else { return }
        gps = (mps, t)
    }

    /// The speed to use at `t` (m/s), given the distance-trace speed as the last resort.
    public func value(at t: Double, fallback: Double?) -> Double? {
        let raw: Double?
        if let a = apple, t - a.at <= Self.appleFreshS { raw = a.v; source = "apple" }
        else if let g = gps, t - g.at <= Self.gpsFreshS { raw = g.v; source = "gps" }
        else if let f = fallback { raw = f; source = "distance" }
        else { raw = nil; source = nil }
        defer { lastT = t }
        guard let x = raw else { return smoothed }
        guard let s = smoothed, let lt = lastT, t > lt else { smoothed = x; return x }
        let a = 1 - exp(-(t - lt) / tauS)
        smoothed = s + a * (x - s)
        return smoothed
    }
}

extension CoachProfile {
    /// Resting heart rate from Health: the median of the last 14 mornings that have one (7 at least),
    /// refreshed every 14 days. Returns the new value when it should change, nil otherwise.
    public static let restingRefreshDays = 14

    public func restingFromHealth(_ nights: [ReadinessNight], now: Date = Date()) -> Double? {
        let cutoff = CoachBook.day(now.addingTimeInterval(-Double(Self.restingRefreshDays) * 86_400))
        let recent = nights.filter { $0.day > cutoff }.compactMap(\.restingHr).filter { $0 > 30 && $0 < 120 }
        guard recent.count >= 7, let m = median(recent) else { return nil }
        return m.rounded()
    }
}

extension CoachBook {
    /// Every 14 days (or the first time Health has enough), take resting heart rate from Health.
    /// Returns a sentence for the log when it changed.
    @discardableResult
    public func refreshRestingFromHealth(now: Date = Date()) -> String? {
        if let at = state.profile.restingFromHealthAt,
           now.timeIntervalSince(at) < Double(CoachProfile.restingRefreshDays) * 86_400 { return nil }
        guard let v = state.profile.restingFromHealth(state.nights, now: now) else { return nil }
        let old = state.profile.restingHr
        state.profile.restingFromHealthAt = now
        state.profile.restingHr = v
        return v == old ? nil : "resting heart rate \(Int(old)) → \(Int(v)) bpm (median of the last 14 mornings in Health)"
    }
}
