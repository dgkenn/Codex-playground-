// Hills from the watch's barometric altimeter. The web app looks elevations up over the network
// (terrain.js), and on 5 and 9 December those lookups froze or failed; the Ultra measures height
// itself, about 10 cm resolution, drifting slowly with the weather -- which a 50 m window ignores.

import Foundation

public final class AltitudeGrade {
    /// Fitted over this much path, metres. Shorter reads stride bounce as slope; longer averages an
    /// overpass ramp away (terrain.js PathGrade uses 45 m on lidar).
    public let runM: Double
    public let minRunM: Double
    public let maxGrade: Double
    /// Climb counted only past this much height change (barometric noise is ~0.2-0.5 m).
    public let hysteresisM: Double

    private var pts: [(d: Double, a: Double)] = []
    private var anchor: Double?
    public private(set) var ascentM: Double = 0
    public private(set) var descentM: Double = 0

    public init(runM: Double = 50, minRunM: Double = 30, maxGrade: Double = 0.15, hysteresisM: Double = 1) {
        self.runM = runM
        self.minRunM = minRunM
        self.maxGrade = maxGrade
        self.hysteresisM = hysteresisM
    }

    /// One reading: distance along the run (m) and relative altitude (m).
    public func add(distanceM d: Double, altitudeM a: Double) {
        if let last = pts.last, d < last.d { pts = [] }
        if let last = pts.last, d - last.d < 1 {          // standing still: keep the newest height only
            pts[pts.count - 1] = (last.d, a)
        } else {
            pts.append((d, a))
        }
        while pts.count > 2, d - pts[0].d > runM { pts.removeFirst() }
        if let an = anchor {
            if a - an >= hysteresisM { ascentM += a - an; anchor = a }
            else if an - a >= hysteresisM { descentM += an - a; anchor = a }
        } else {
            anchor = a
        }
    }

    /// Least-squares slope over the last `runM`, clamped; nil until `minRunM` has been covered.
    public var grade: Double? {
        guard pts.count >= 2, let first = pts.first, let last = pts.last, last.d - first.d >= minRunM else { return nil }
        let n = Double(pts.count)
        let md = pts.reduce(0) { $0 + $1.d } / n, ma = pts.reduce(0) { $0 + $1.a } / n
        var sxy = 0.0, sxx = 0.0
        for p in pts { sxy += (p.d - md) * (p.a - ma); sxx += (p.d - md) * (p.d - md) }
        guard sxx > 0 else { return nil }
        return max(-maxGrade, min(maxGrade, sxy / sxx))
    }
}

/// One cue when a climb or descent starts while running, nothing while it continues; hysteresis on
/// both edges (terrain.js HillCues, same thresholds).
public final class HillCues {
    public enum State: Sendable { case flat, up, down }
    public let upGrade: Double, downGrade: Double, release: Double
    public private(set) var state: State = .flat

    public init(upGrade: Double = 0.05, downGrade: Double = -0.05, release: Double = 0.02) {
        self.upGrade = upGrade
        self.downGrade = downGrade
        self.release = release
    }

    public func update(_ grade: Double?, running: Bool) -> Cue? {
        guard let g = grade else { return nil }
        var next = state
        if state == .up && g < upGrade - release { next = .flat }
        if state == .down && g > downGrade + release { next = .flat }
        if next == .flat || state == .flat {
            if g >= upGrade { next = .up } else if g <= downGrade { next = .down }
        }
        let entered = next != state && next != .flat
        state = next
        guard entered, running else { return nil }
        return next == .up ? .uphill : .downhill
    }
}

extension Cue {
    /// What the voice says. Short: it is heard mid-stride, over music.
    public var spoken: String {
        switch self {
        case let .run(rep, of, extra):
            return extra ? "Run. Extra block \(rep - of)." : "Run. Block \(rep) of \(of)."
        case let .walk(reason):
            return reason == "ceiling" || reason == "well over the ceiling" ? "Walk. Heart rate at the ceiling." : "Walk."
        case .cooldown:
            return "Blocks done. Walk to cool down."
        case let .easeOff(hr):
            return "Ease off. Heart rate \(hr)."
        case .easeOffPower:
            return "Ease off a little. This pace will take you over the ceiling."
        case let .turnAround(soon):
            return soon ? "Turn around in about two minutes." : "Halfway. Turn around and head home."
        case .hrLost:
            return "Heart rate lost. Blocks on the clock."
        case .hrBack:
            return "Heart rate back."
        case .uphill:
            return "Uphill. Shorter steps, and let the pace go."
        case .downhill:
            return "Downhill. Short, quick steps."
        case let .fuel(n, _):
            return n == 1 ? "Time to fuel. First gel." : "Time to fuel. Gel \(n)."
        case .noSensor:
            return "No heart rate sensor. Running by time and feel: easy enough to talk in sentences."
        case .talkCheck:
            return "Talk check. Say a full sentence out loud. If you can't, slow down."
        }
    }
}
