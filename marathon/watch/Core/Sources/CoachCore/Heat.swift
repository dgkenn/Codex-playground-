// Heat and humidity. Runners' working rule (popularised by running coaches and widely used in pace
// calculators): add the air temperature and the dew point in °F; under 100 costs nothing, then the
// same effort runs slower by roughly 0.5% per 10 points up to 130, then faster: about 1-2% at 130,
// 3-4.5% at 150, 6-8% at 170, and over 180 hard running is not advised. Zone Two coaches by heart
// rate, so the ceiling already slows the runner in the heat; this tells them by how much to expect,
// and when today is coolest.

import Foundation

public struct HeatHour: Equatable, Sendable {
    public let time: Date
    public let tempC: Double
    public let dewPointC: Double
    public init(time: Date, tempC: Double, dewPointC: Double) { self.time = time; self.tempC = tempC; self.dewPointC = dewPointC }

    /// Temperature + dew point, both °F.
    public var index: Double { (tempC * 9 / 5 + 32) + (dewPointC * 9 / 5 + 32) }
}

public enum Heat {
    /// Expected slowdown at the same effort, percent, from temperature + dew point (°F).
    public static func slowdownPct(index: Double) -> Double {
        let table: [(Double, Double)] = [(100, 0), (110, 0.5), (120, 1), (130, 2), (140, 3), (150, 4.5), (160, 6), (170, 8), (180, 10)]
        if index <= 100 { return 0 }
        if index >= 180 { return 10 }
        for i in 1..<table.count where index <= table[i].0 {
            let (x0, y0) = table[i - 1], (x1, y1) = table[i]
            return y0 + (y1 - y0) * (index - x0) / (x1 - x0)
        }
        return 10
    }

    public enum Level: String, Sendable { case fine, warm, hot, tooHot }

    public static func level(index: Double) -> Level {
        index < 120 ? .fine : index < 150 ? .warm : index < 180 ? .hot : .tooHot
    }

    /// The coolest `hours`-long stretch between `earliest` and `latest` o'clock, from now on today.
    public static func bestWindow(_ forecast: [HeatHour], now: Date, hours: Int = 1, earliest: Int = 5, latest: Int = 21,
                                  calendar: Calendar = .current) -> [HeatHour]? {
        let day = calendar.startOfDay(for: now)
        let usable = forecast.filter {
            let h = calendar.component(.hour, from: $0.time)
            return calendar.startOfDay(for: $0.time) == day && h >= earliest && h <= latest && $0.time >= now.addingTimeInterval(-1800)
        }.sorted { $0.time < $1.time }
        guard usable.count >= hours else { return nil }
        var best: [HeatHour]?, bestScore = Double.infinity
        for i in 0...(usable.count - hours) {
            let w = Array(usable[i..<(i + hours)])
            let score = w.map(\.index).reduce(0, +) / Double(hours)
            if score < bestScore { bestScore = score; best = w }
        }
        return best
    }

    /// What to tell the runner about the next hours.
    public static func advice(_ forecast: [HeatHour], now: Date, miles: Bool, calendar: Calendar = .current) -> String? {
        guard let current = forecast.min(by: { abs($0.time.timeIntervalSince(now)) < abs($1.time.timeIntervalSince(now)) }) else { return nil }
        let pct = slowdownPct(index: current.index)
        let deg = miles ? "\(Int((current.tempC * 9 / 5 + 32).rounded()))°F" : "\(Int(current.tempC.rounded()))°C"
        var s: String
        switch level(index: current.index) {
        case .fine: s = "\(deg) now: no heat cost."
        case .warm: s = String(format: "%@ and humid: expect about %.0f%% slower at the same heart rate. That is the plan working, not fitness lost.", deg, pct)
        case .hot: s = String(format: "%@ and humid: about %.0f%% slower at the same heart rate. Drink before you go, and let the ceiling set the pace.", deg, pct)
        case .tooHot: s = "\(deg) and humid: too hot for a hard run. Go early, go easy, or go indoors."
        }
        if let w = bestWindow(forecast, now: now, calendar: calendar), let first = w.first,
           first.index + 8 < current.index {
            let f = DateFormatter(); f.calendar = calendar; f.timeZone = calendar.timeZone; f.dateFormat = "h a"
            s += String(format: " Coolest today: around %@ (%.0f%% slower).", f.string(from: first.time).lowercased(), slowdownPct(index: first.index))
        }
        return s
    }
}
