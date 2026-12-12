// Training paces and race predictions: Daniels & Gilbert's VDOT, ported from
// engine/marathon_engine/physiology.py (the tested reference; keep the constants in step).
//
// The pace families are fitted to Daniels' printed tables, not his prose (see physiology.py's
// calibration note): taken literally the prose makes "easy" faster than marathon pace.

import Foundation

public enum Daniels {
    /// Gilbert's oxygen cost of running at v m/min (ml/kg/min).
    public static func vo2(atVelocity v: Double) -> Double { -4.60 + 0.182258 * v + 0.000104 * v * v }

    /// The velocity (m/min) that costs `vo2`.
    public static func velocity(atVo2 vo2: Double) -> Double {
        let a = 0.000104, b = 0.182258, c = -4.60 - vo2
        return (-b + (b * b - 4 * a * c).squareRoot()) / (2 * a)
    }

    /// Fraction of VO2max sustainable for `minutes` of racing.
    public static func fractionSustained(minutes t: Double) -> Double {
        0.8 + 0.1894393 * exp(-0.012778 * t) + 0.2989558 * exp(-0.1932605 * t)
    }

    /// VDOT from a race or all-out time trial.
    public static func vdot(distanceM d: Double, seconds s: Double) -> Double {
        let m = s / 60
        return vo2(atVelocity: d / m) / fractionSustained(minutes: m)
    }

    /// The race time (s) a VDOT predicts for a distance (solved by bisection).
    public static func raceSeconds(vdot: Double, distanceM d: Double) -> Double {
        var lo = d / 10.0, hi = d / 0.8          // between 10 m/s and 0.8 m/s
        for _ in 0..<80 {
            let mid = (lo + hi) / 2
            // Faster than the VDOT allows → the implied VDOT is higher → the time is too short.
            if self.vdot(distanceM: d, seconds: mid) > vdot { lo = mid } else { hi = mid }
        }
        return (lo + hi) / 2
    }

    /// Below this, no interval or repetition paces are prescribed (Daniels publishes none).
    public static let intervalFloor = 35.0
}

/// Paces in seconds per kilometre.
public struct TrainingPaces: Codable, Equatable, Sendable {
    public let vdot: Double
    public let easy: Double
    public let easySlow: Double
    public let easyFast: Double
    public let marathon: Double
    public let threshold: Double
    public let interval: Double
    public let repetition: Double

    public init(vdot: Double) {
        func pace(_ pct: Double) -> Double { 60_000 / Daniels.velocity(atVo2: vdot * pct) }
        self.vdot = vdot
        easy = pace(0.590)
        easySlow = pace(0.570)
        easyFast = pace(0.625)
        marathon = pace(0.780)
        threshold = pace(0.880)
        interval = pace(0.970)
        repetition = pace(1.075)
    }

    public var intervalsAllowed: Bool { vdot >= Daniels.intervalFloor }

    /// Pace (s/km) to race a distance at this fitness.
    public func race(_ distanceM: Double) -> Double { Daniels.raceSeconds(vdot: vdot, distanceM: distanceM) / (distanceM / 1000) }
}

public struct RacePrediction: Equatable, Sendable, Identifiable {
    public var id: String { name }
    public let name: String
    public let distanceM: Double
    public let seconds: Double
}

extension TrainingPaces {
    public static let standardDistances: [(String, Double)] = [("5K", 5000), ("10K", 10000), ("Half marathon", 21097.5), ("Marathon", 42195)]

    public var predictions: [RacePrediction] {
        Self.standardDistances.map { RacePrediction(name: $0.0, distanceM: $0.1, seconds: Daniels.raceSeconds(vdot: vdot, distanceM: $0.1)) }
    }

    /// "5:42/km" or, with `miles`, "9:10/mi".
    public static func text(_ secPerKm: Double, miles: Bool) -> String {
        let s = Int((miles ? secPerKm * 1.609344 : secPerKm).rounded())
        return "\(s / 60):" + String(format: "%02d", s % 60) + (miles ? "/mi" : "/km")
    }

    /// "1:31:35" or "19:57".
    public static func clock(_ seconds: Double) -> String {
        let s = Int(seconds.rounded())
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }
}

/// Heart-rate zones from heart-rate reserve (Karvonen). Zone 2 — 60–70% of reserve — is where easy
/// running lives, and where most of the training happens.
public struct HrZones: Codable, Equatable, Sendable {
    public let rest: Double
    public let max: Double
    public init(rest: Double, max: Double) { self.rest = rest; self.max = max }

    public func bpm(_ fraction: Double) -> Double { (rest + fraction * (max - rest)).rounded() }
    /// Lower and upper bpm of zone 1…5.
    public func zone(_ z: Int) -> (lo: Double, hi: Double) {
        let edges = [0.5, 0.6, 0.7, 0.8, 0.9, 1.0]
        let i = Swift.max(1, Swift.min(5, z)) - 1
        return (bpm(edges[i]), bpm(edges[i + 1]))
    }
    public var zoneTwoTop: Double { zone(2).hi }
}
