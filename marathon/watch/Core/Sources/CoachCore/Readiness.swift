// Morning readiness: a port of marathon/tools/readiness.js dailyReadiness, fed from the Apple Watch
// instead of a five-minute armband check. The watch records HRV overnight (SDNN, where the armband
// gave RMSSD -- a different number, so it is its own baseline: "one baseline per source"), resting
// heart rate and sleep; the athlete adds soreness, fatigue, stress (1-7) and illness.
//
// Same rules and precedence as the web app: illness, then short sleep (with or without suppressed
// HRV), then HRV well below for two days, then the HRV band; fewer than 14 nights is "unknown".

import Foundation

public struct ReadinessNight: Codable, Equatable, Sendable {
    /// "YYYY-MM-DD", the morning it belongs to.
    public var day: String
    public var hrvMs: Double?
    public var restingHr: Double?
    public var sleepMin: Double?
    /// Hooper scales, 1 (very good) to 7 (very bad).
    public var soreness: Int?
    public var fatigue: Int?
    public var stress: Int?
    public var illness: Bool = false

    public init(day: String, hrvMs: Double? = nil, restingHr: Double? = nil, sleepMin: Double? = nil,
                soreness: Int? = nil, fatigue: Int? = nil, stress: Int? = nil, illness: Bool = false) {
        self.day = day; self.hrvMs = hrvMs; self.restingHr = restingHr; self.sleepMin = sleepMin
        self.soreness = soreness; self.fatigue = fatigue; self.stress = stress; self.illness = illness
    }
}

public enum ReadinessBand: String, Codable, Sendable {
    case primed, normal, suppressed, strained, unknown

    /// What it means for today's session (readiness.js BAND_ACTIONS, in words).
    public var advice: String {
        switch self {
        case .primed, .normal: return "Go ahead as planned."
        case .suppressed: return "Run today's step, no extra blocks; the next step waits."
        case .strained: return "Rest or walk today."
        case .unknown: return "Not enough nights yet for a baseline: go ahead, conservatively."
        }
    }
}

public struct Readiness: Equatable, Sendable {
    public let band: ReadinessBand
    public let score: Int
    public let hrvStatus: String
    public let reasons: [String]
    public let override: String?
}

public enum ReadinessCalc {
    public static let swcMultiplier = 0.5
    public static let rollingDays = 7
    public static let baselineDays = 60
    public static let minBaselineNights = 14
    public static let sleepFloorMin = 6.0 * 60
    public static let sleepTargetMin = 7.5 * 60

    struct Baseline { let meanLn, sdLn, swc, low, high: Double; let rhrMean, rhrSd: Double? }

    static func dayNum(_ d: String) -> Int {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "UTC"); f.dateFormat = "yyyy-MM-dd"
        return Int(((f.date(from: String(d.prefix(10))) ?? Date(timeIntervalSince1970: 0)).timeIntervalSince1970 / 86_400).rounded())
    }

    static func ln(_ n: ReadinessNight) -> Double? { n.hrvMs.flatMap { $0 > 0 ? Foundation.log($0) : nil } }
    static func mean(_ xs: [Double]) -> Double { xs.reduce(0, +) / Double(xs.count) }
    static func sd(_ xs: [Double]) -> Double {
        guard xs.count > 1 else { return 0 }
        let m = mean(xs)
        return (xs.reduce(0) { $0 + ($1 - m) * ($1 - m) } / Double(xs.count - 1)).squareRoot()
    }

    static func baseline(_ nights: [ReadinessNight], asOf: String) -> Baseline? {
        let end = dayNum(asOf), start = end - baselineDays
        let usable = nights.filter { let d = dayNum($0.day); return d >= start && d <= end && ln($0) != nil }
        guard usable.count >= minBaselineNights else { return nil }
        let lns = usable.compactMap(ln)
        let m = mean(lns), s = sd(lns)
        let rhrs = usable.compactMap(\.restingHr)
        return Baseline(meanLn: m, sdLn: s, swc: swcMultiplier * s, low: m - swcMultiplier * s, high: m + swcMultiplier * s,
                        rhrMean: rhrs.isEmpty ? nil : mean(rhrs), rhrSd: rhrs.count > 1 ? sd(rhrs) : nil)
    }

    static func rollingMeanLn(_ nights: [ReadinessNight], asOf: Int) -> Double? {
        let start = asOf - (rollingDays - 1)
        let lns = nights.filter { let d = dayNum($0.day); return d >= start && d <= asOf }.compactMap(ln)
        return lns.count >= 3 ? mean(lns) : nil
    }

    static func consecutiveWellBelow(_ nights: [ReadinessNight], today: Int, base: Baseline) -> Int {
        let threshold = base.meanLn - 2 * base.swc
        var count = 0, d = today
        while let m = rollingMeanLn(nights, asOf: d), m < threshold, count <= 30 { count += 1; d -= 1 }
        return count
    }

    static func hooper(_ n: ReadinessNight) -> (Double, [String]) {
        var penalty = 0.0
        var flags: [String] = []
        for (label, val, w) in [("soreness", n.soreness, 3.0), ("fatigue", n.fatigue, 3.0), ("stress", n.stress, 2.0)] {
            if let v = val, v > 3 {
                penalty += Double(v - 3) * w
                if v >= 6 { flags.append("self-reported \(label) \(v)/7") }
            }
        }
        return (min(30, penalty), flags)
    }

    /// readiness.js dailyReadiness. `nights` any order; `asOf` defaults to the latest day.
    public static func daily(_ nights: [ReadinessNight], asOf: String? = nil) -> Readiness {
        guard let latest = nights.map(\.day).max() else {
            return Readiness(band: .unknown, score: 50, hrvStatus: "no_baseline", reasons: [], override: nil)
        }
        let today = asOf ?? latest
        let todayN = dayNum(today)
        let tonight = nights.first { $0.day == today }
        let base = baseline(nights, asOf: today)
        let m7 = rollingMeanLn(nights, asOf: todayN)
        var reasons: [String] = []
        var high = false
        var hrvStatus = "no_baseline"
        var hrvC = 50.0, hasHrv = false
        if let b = base, let m = m7 {
            hasHrv = true
            if m > b.high { hrvStatus = "above"; hrvC = 85 }
            else if m >= b.low {
                hrvC = 50 + 25 * ((m - b.meanLn) / max(1e-9, (b.high - b.low) / 2)); hrvStatus = "within"
            } else if m >= b.meanLn - 2 * b.swc { hrvStatus = "below"; hrvC = 30 }
            else { hrvStatus = "well_below"; hrvC = 12 }
            if hrvStatus == "below" || hrvStatus == "well_below" {
                reasons.append("7-day HRV \(Int(exp(m).rounded())) ms is below your \(Int(exp(b.meanLn).rounded())) ms baseline band")
                if hrvStatus == "well_below" { high = true }
            }
        }
        var sleepC = 50.0
        let tst = tonight?.sleepMin
        if let t = tst {
            sleepC = max(0, min(100, 100 * t / sleepTargetMin))
            if t < sleepFloorMin { reasons.append(String(format: "%.1f h of sleep, under the 6 h floor", t / 60)); high = true }
        }
        var rhrC = 50.0
        if let r = tonight?.restingHr, let b = base, let rm = b.rhrMean, let rs = b.rhrSd {
            let z = (r - rm) / max(1, rs)
            rhrC = max(0, min(100, 50 - z * 20))
            if z >= 1.5 { reasons.append("resting HR \(Int(r)) is \(String(format: "%.1f", z)) SD above your baseline") }
        }
        let (subj, subjFlags) = tonight.map(hooper) ?? (0, [])
        reasons.append(contentsOf: subjFlags)
        var score = hasHrv ? 0.40 * hrvC + 0.28 * sleepC + 0.14 * rhrC + 0.18 * 100 : 0.55 * sleepC + 0.45 * 100
        score = max(0, min(100, score - subj))

        var band: ReadinessBand
        var override: String?
        let suppressed = hrvStatus == "below" || hrvStatus == "well_below"
        if tonight?.illness == true { band = .strained; override = "illness reported" }
        else if let t = tst, t < sleepFloorMin, suppressed { band = .strained; override = "short sleep plus suppressed HRV" }
        else if let t = tst, t < sleepFloorMin { band = .suppressed; override = "sleep below the 6 h floor" }
        else if hrvStatus == "no_baseline" { band = .unknown }
        else if hrvStatus == "well_below", let b = base, consecutiveWellBelow(nights, today: todayN, base: b) >= 2 {
            band = .strained; override = "HRV well below baseline for 2+ days"
        } else if suppressed { band = .suppressed }
        else if hrvStatus == "above" { band = .primed }
        else { band = .normal }
        if (band == .primed || band == .normal) && high { band = .suppressed; override = "a high-severity flag is present" }
        return Readiness(band: band, score: Int(score.rounded()), hrvStatus: hrvStatus, reasons: reasons, override: override)
    }
}
