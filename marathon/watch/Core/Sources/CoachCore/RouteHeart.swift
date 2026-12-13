// The route coloured by the heart: each stretch of the map line is "recovering" (under the floor),
// "in your band" (floor to ceiling) or "over the ceiling", from the heart rate smoothed over about
// 20 s at that moment. Stretches shorter than a few points fold into their neighbour so the line
// reads as a story, not confetti. Each route point's time is recorded (older runs: spread evenly).

import Foundation

public enum RouteZone: String, Sendable, CaseIterable {
    case recovering, inBand, over, unknown
    /// Runs without heart rate are coloured by what the runner was doing.
    case running, walking

    public var label: String {
        switch self {
        case .recovering: return "recovering"
        case .inBand: return "in your band"
        case .over: return "over the ceiling"
        case .unknown: return "no heart rate"
        case .running: return "running"
        case .walking: return "walking"
        }
    }
}

/// Route points `from...to` (inclusive, so neighbouring stretches share a point and the line joins up).
public struct RouteStretch: Equatable, Sendable {
    public let from: Int
    public let to: Int
    public let zone: RouteZone
}

public enum RouteHeart {
    /// Heart rate smoothed over ±`halfWindowS` around `t`, from the session's series.
    static func hr(at t: Double, _ s: CompactSession, halfWindowS: Double = 10) -> Double? {
        var sum = 0.0, n = 0.0
        for (i, ti) in s.t.enumerated() where abs(Double(ti) - t) <= halfWindowS {
            if let h = s.hr[i] { sum += Double(h); n += 1 }
        }
        return n > 0 ? sum / n : nil
    }

    public static func zone(_ hr: Double?, floor: Double, ceiling: Double) -> RouteZone {
        guard let hr else { return .unknown }
        if hr > ceiling { return .over }
        if hr < floor { return .recovering }
        return .inBand
    }

    public static func stretches(_ raw: CompactSession, minPoints: Int = 4) -> [RouteStretch] {
        let s = raw.cleaned()
        let n = s.route.count
        guard n >= 2 else { return [] }
        let withHr = Double(s.hr.compactMap { $0 }.count) / Double(max(1, s.hr.count))
        let labels = s.labels.sorted { $0.t < $1.t }
        let zones = (0..<n).map { i -> RouteZone in
            let t = s.routeTime(i)
            if withHr < 0.2 { return labels.last { Double($0.t) <= t }?.label == "run" ? .running : .walking }
            return zone(hr(at: t, s), floor: s.plan.floorBpm, ceiling: s.plan.ceilingBpm)
        }
        // Runs of equal zones.
        var runs: [(from: Int, to: Int, zone: RouteZone)] = []
        for (i, z) in zones.enumerated() {
            if let last = runs.last, last.zone == z { runs[runs.count - 1].to = i } else { runs.append((i, i, z)) }
        }
        // Fold short runs into the previous one (or the next, at the start).
        var merged: [(from: Int, to: Int, zone: RouteZone)] = []
        for r in runs {
            if r.to - r.from + 1 < minPoints, !merged.isEmpty {
                merged[merged.count - 1].to = r.to
            } else if let last = merged.last, last.zone == r.zone {
                merged[merged.count - 1].to = r.to
            } else {
                merged.append(r)
            }
        }
        if merged.count >= 2, merged[0].to - merged[0].from + 1 < minPoints {
            merged[1].from = merged[0].from
            merged.removeFirst()
        }
        // Join each stretch to the next by sharing its first point.
        return merged.enumerated().map { k, r in
            RouteStretch(from: k == 0 ? r.from : max(0, r.from - 1), to: r.to, zone: r.zone)
        }
    }

    /// Share of heart-rate samples (with a reading) under, inside and over the band, in percent.
    public static func shares(_ raw: CompactSession) -> (recovering: Int, inBand: Int, over: Int)? {
        let s = raw.cleaned()
        let vals = s.hr.compactMap { $0 }.map(Double.init)
        guard !vals.isEmpty else { return nil }
        let f = s.plan.floorBpm, c = s.plan.ceilingBpm
        let over = vals.filter { $0 > c }.count, under = vals.filter { $0 < f }.count
        let pct = { (k: Int) in Int((Double(k) / Double(vals.count) * 100).rounded()) }
        return (pct(under), 100 - pct(under) - pct(over), pct(over))
    }

    /// "Saturday morning run": the weekday and part of the day the run started.
    public static func title(_ startedAt: Date, calendar: Calendar = .current) -> String {
        let f = DateFormatter()
        f.calendar = calendar; f.timeZone = calendar.timeZone
        f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "EEEE"
        let h = calendar.component(.hour, from: startedAt)
        let part = h < 5 ? "night" : h < 12 ? "morning" : h < 17 ? "afternoon" : h < 21 ? "evening" : "night"
        return "\(f.string(from: startedAt)) \(part) run"
    }
}
