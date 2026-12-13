// Trust and openness: how every number is worked out (MetricInfo), whether a block of training is
// working (TrainingResponse, so plans keep progressing past the point fixed plans go flat), a race
// plan paced by heart (RacePacing), the plan as a calendar a coach or club can subscribe to
// (PlanCalendar), and live tracking messages (LiveTrack).

import Foundation

// MARK: - How each number is worked out

public struct MetricInfo: Equatable, Sendable {
    public let title: String
    public let how: String
    public let inputs: String
    public let caveat: String

    public static func of(_ key: String) -> MetricInfo {
        switch key {
        case "avgHr": return MetricInfo(title: "Average heart rate", how: "The mean of the cleaned heart rate, five seconds apart: spikes faster than a heart can move are held, a wrist sensor stuck on your step rate (cadence lock) is set aside, and the armband is trusted over the wrist.",
                                        inputs: "Your sensor's heart rate, cadence.", caveat: "A chest strap or armband beats the wrist; the quality line below says how clean this run's signal was.")
        case "maxHr": return MetricInfo(title: "Peak in the runs", how: "The highest cleaned heart rate inside the run blocks (walks excluded); a glitch or spike cannot set it.",
                                        inputs: "Heart rate, block by block.", caveat: "Your maximum heart rate is taken only from a level held for 15 s.")
        case "easy": return MetricInfo(title: "Zone 2 or easier", how: "Share of the run's time at or below Zone 2, zones from your heart-rate reserve (resting to maximum).",
                                       inputs: "Heart rate, resting heart rate, maximum heart rate.", caveat: "As good as your resting and maximum heart rate: set them in Profile or let a hard effort teach the maximum.")
        case "bpm": return MetricInfo(title: "Beats per mile", how: "Heartbeats spent per mile inside the run blocks: average heart rate × minutes ÷ miles.",
                                      inputs: "Heart rate and distance while running.", caveat: "Hills, heat and wind raise it; compare similar runs. Falling over weeks means a stronger heart.")
        case "hrr": return MetricInfo(title: "1-minute recovery", how: "How far heart rate drops in the first minute of each walk, the median across walks.",
                                      inputs: "Heart rate at the end of each block and 60 s later.", caveat: "Needs a few walks to settle; a very short block barely raises it, so recovery looks small.")
        case "drift": return MetricInfo(title: "Cardiac drift", how: "How much heart rate rises from the first to the last run block at the same effort, in percent.",
                                        inputs: "Heart rate and pace across the blocks.", caveat: "Heat and dehydration raise it; under 5% is a well-paced aerobic run.")
        case "full": return MetricInfo(title: "Blocks run in full", how: "Share of the planned run blocks that ran their whole length before heart rate reached the ceiling.",
                                       inputs: "The coach's block decisions.", caveat: "A block the ceiling cut is the heart saying enough, not a failure.")
        case "wpb": return MetricInfo(title: "Watts per beat", how: "Running power divided by heart rate while running: the work each heartbeat buys.",
                                      inputs: "Apple Watch running power and heart rate.", caveat: "Power is estimated by the watch; compare your own runs, not other people's.")
        case "cadence": return MetricInfo(title: "Cadence", how: "Steps per minute while running, from the watch's motion sensors.",
                                          inputs: "Pedometer.", caveat: "There is no right number; it rises naturally with speed.")
        case "load": return MetricInfo(title: "Training load", how: "Banister TRIMP: minutes × heart-rate reserve fraction × 0.64·e^(1.92 × fraction), summed over the run.",
                                       inputs: "Heart rate, resting and maximum heart rate, duration.", caveat: "A relative number: it compares your sessions, it is not a score.")
        case "distance": return MetricInfo(title: "Distance", how: "Every GPS fix goes through a Kalman filter (position, Doppler speed, a stop detector and your learned stride; outliers dropped), smoothed forwards and backwards, and measured along that line; then weighed against the watch's own distance by how much of the run GPS covered. On a treadmill, your stride, corrected by what the treadmill said.",
                                           inputs: "GPS, the watch's motion sensors.", caveat: "Under heavy tree cover or tall buildings the stride and the watch fill in; the line below says how much GPS covered.")
        case "pace": return MetricInfo(title: "Average pace", how: "Time divided by distance, walks included.", inputs: "Time and distance.", caveat: "Run/walk pace is not running pace; the splits show the running.")
        case "ceiling": return MetricInfo(title: "Your ceiling", how: "Your first ventilatory threshold, estimated: a prior from age, sex, resting heart rate and ability, refined by talk tests, steady-run drift and (with a chest strap) DFA-α1, then half its uncertainty below it.",
                                          inputs: "Profile, talk tests, runs, chest-strap beat intervals.", caveat: "An estimate with a stated range (Heart-rate limits); a lab test beats it.")
        default: return MetricInfo(title: key, how: "", inputs: "", caveat: "")
        }
    }

    /// How sure a number is: from how much good heart-rate data the run had (the cleaner's quality, or
    /// coverage for older runs), how much of the moving time GPS covered (for distance and pace), and how
    /// many runs it is compared with.
    public static func confidence(hrCoveragePct: Int, comparedWith: Int, needsHr: Bool, hrGoodPct: Int? = nil,
                                  needsGps: Bool = false, gpsCoveragePct: Int? = nil) -> String {
        let hr = hrGoodPct ?? hrCoveragePct
        let word = hrGoodPct == nil ? "covered" : "was clean for"
        if needsHr && hr < 60 { return "Low: heart rate \(word) only \(hr)% of the run." }
        if needsGps, let g = gpsCoveragePct, g < 70 { return "Low: GPS covered only \(g)% of the moving time; the watch's motion sensors filled in." }
        if comparedWith < 3 { return "Building: compared with \(comparedWith) run\(comparedWith == 1 ? "" : "s") so far; trends firm up after five." }
        if needsHr && hr < 90 { return "Good: heart rate \(word) \(hr)% of the run." }
        if needsGps, let g = gpsCoveragePct, g < 90 { return "Good: GPS covered \(g)% of the moving time." }
        return "High."
    }
}

// MARK: - Is the training working?

public enum ResponseVerdict: String, Codable, Sendable { case progress, hold, absorb }

public struct TrainingResponse: Equatable, Sendable {
    public let verdict: ResponseVerdict
    public let factor: Double
    public let reasons: [String]

    /// The last three weeks: sessions done against planned, and whether the heart is getting more for
    /// less (beats per mile falling, drift not rising). Responding well and getting it done: the next
    /// week grows 5% beyond the plan. Struggling: 10% lighter to absorb. Otherwise as planned.
    public static func assess(done: Int, planned: Int, beatsPerMile: [Double], drift: [Double], readinessLow: Bool) -> TrainingResponse {
        var reasons: [String] = []
        let completion = planned > 0 ? Double(done) / Double(planned) : 1
        reasons.append("\(done) of \(planned) planned runs done in three weeks.")
        func trend(_ xs: [Double]) -> Double? {
            guard xs.count >= 4 else { return nil }
            let half = xs.count / 2
            let a = xs.prefix(half).reduce(0, +) / Double(half), b = xs.suffix(xs.count - half).reduce(0, +) / Double(xs.count - half)
            return a > 0 ? (b - a) / a : nil
        }
        let bpm = trend(beatsPerMile), dr = trend(drift)
        if let bpm { reasons.append(String(format: "Beats per mile %@ %.0f%%.", bpm <= 0 ? "down" : "up", abs(bpm * 100))) }
        if let dr { reasons.append(String(format: "Cardiac drift %@ %.0f%%.", dr <= 0 ? "down" : "up", abs(dr * 100))) }
        if readinessLow { reasons.append("Morning readiness has been low.") }
        if completion < 0.6 || ((bpm ?? 0) > 0.04 && (dr ?? 0) > 0.15) || (readinessLow && completion < 0.8) {
            return TrainingResponse(verdict: .absorb, factor: 0.9, reasons: reasons)
        }
        if completion >= 0.8, (bpm ?? 0) <= -0.01, (dr ?? 0) <= 0.05, !readinessLow {
            return TrainingResponse(verdict: .progress, factor: 1.05, reasons: reasons)
        }
        return TrainingResponse(verdict: .hold, factor: 1, reasons: reasons)
    }

    public static func apply(_ sessions: [PlanSession], factor: Double) -> [PlanSession] {
        guard factor != 1 else { return sessions }
        return sessions.map { s in
            guard s.isRun, !s.isRunWalk else { return s }
            var e = s
            if let m = e.minutes { e.minutes = (m * factor / 5).rounded() * 5 }
            if let k = e.km { e.km = (k * factor * 2).rounded() / 2 }
            return e
        }
    }
}

// MARK: - Race day, paced by heart

public struct RaceSegment: Equatable, Sendable {
    public let fromM: Double
    public let toM: Double
    public let paceSecKm: Double
    /// Heart rate to stay under in this stretch (nil: race it).
    public let hrCap: Int?
    public let note: String
}

public enum RacePacing {
    /// Even effort, not even pace: a slightly slower first tenth, goal pace through the middle under a
    /// heart-rate cap that rises with the distance done, and the last stretch raced. Caps are fractions
    /// of maximum heart rate typical of each race (marathon ~84%, half ~88%, 10K ~91%).
    public static func plan(distanceM d: Double, vdot: Double, hrMax: Double) -> [RaceSegment] {
        let goal = Daniels.raceSeconds(vdot: vdot, distanceM: d) / (d / 1000)
        let (cap, freeFrom): (Double, Double) = d > 30000 ? (0.84, 0.85) : d > 15000 ? (0.88, 0.8) : d > 7000 ? (0.91, 0.7) : (0.95, 0.6)
        let seg = d > 15000 ? 5000.0 : d > 7000 ? 2000.0 : 1000.0
        var out: [RaceSegment] = [], at = 0.0
        while at < d - 1 {
            let to = min(d, at + seg), mid = (at + to) / 2 / d
            let pace = mid < 0.1 ? goal * 1.02 : goal
            let free = mid >= freeFrom
            let c = free ? nil : Int((hrMax * (cap + (mid > 0.5 ? 0.02 : 0))).rounded())
            let note = mid < 0.1 ? "Settle in: a touch slower than goal." : free ? "Race it: empty the tank." : "Goal pace; ease off if heart rate passes the cap."
            out.append(RaceSegment(fromM: at, toM: to, paceSecKm: pace, hrCap: c, note: note))
            at = to
        }
        return out
    }

    /// The race plan as a structured workout for the watch: each stretch a step with its pace range.
    public static func workout(_ segs: [RaceSegment], name: String) -> StructuredWorkout {
        StructuredWorkout(name: name, blocks: segs.map { s in
            WorkoutBlock(1, [WorkoutStep(.work, meters: s.toM - s.fromM,
                                         target: StepTarget(paceFast: s.paceSecKm * 0.98, paceSlow: s.paceSecKm * 1.02),
                                         label: s.hrCap.map { "Under \($0) bpm" } ?? "Race it")])
        }, purpose: "Race day: even effort, heart rate capped until the last stretch.")
    }
}

// MARK: - The plan as a calendar

public enum PlanCalendar {
    /// An iCalendar file of the plan's sessions from `from` on, one all-day event each, for a coach,
    /// a club, or the runner's own calendar.
    public static func ics(_ plan: TrainingPlan, from: Date, miles: Bool, calendar: Calendar = .current) -> String {
        let f = DateFormatter(); f.calendar = calendar; f.timeZone = calendar.timeZone; f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyyMMdd"
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: "-", with: "").replacingOccurrences(of: ":", with: "")
        var lines = ["BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//Zone Two//Plan//EN", "CALSCALE:GREGORIAN", "X-WR-CALNAME:Zone Two plan"]
        let start = calendar.startOfDay(for: from)
        for ph in plan.phases {
            for (i, w) in ph.weeks.enumerated() {
                guard let monday = plan.weekStart(ph.phase, i + 1, calendar: calendar) else { continue }
                for s in w.sessions {
                    guard let day = calendar.date(byAdding: .day, value: s.day, to: monday), day >= start,
                          let next = calendar.date(byAdding: .day, value: 1, to: day) else { continue }
                    let desc = ([s.structure, s.workout?.purpose].compactMap { $0 }.joined(separator: " ")).replacingOccurrences(of: "\n", with: " ")
                    lines += ["BEGIN:VEVENT", "UID:zonetwo-\(ph.phase)-\(i + 1)-\(s.day)@zonetwo", "DTSTAMP:\(stamp)",
                              "DTSTART;VALUE=DATE:\(f.string(from: day))", "DTEND;VALUE=DATE:\(f.string(from: next))",
                              "SUMMARY:\(s.displayName(miles: miles))", "DESCRIPTION:\(desc)", "END:VEVENT"]
                }
            }
        }
        lines.append("END:VCALENDAR")
        return lines.joined(separator: "\r\n") + "\r\n"
    }
}

// MARK: - Live tracking

public enum LiveTrack {
    /// An unguessable topic for the ntfy.sh relay: the link is the only key.
    public static func newTopic() -> String {
        let chars = Array("abcdefghijklmnopqrstuvwxyz0123456789")
        return "zonetwo-" + String((0..<22).map { _ in chars.randomElement()! })
    }

    public static func link(_ topic: String) -> URL { URL(string: "https://ntfy.sh/\(topic)")! }

    /// One update: a title and a line followers read, and a map link to where the runner is.
    public static func message(phase: String, rep: Int, reps: Int, distanceM: Double, hr: Int?, elapsedS: Double,
                               lat: Double?, lon: Double?, miles: Bool) -> (title: String, body: String, click: String?) {
        let d = miles ? String(format: "%.2f mi", distanceM / 1609.344) : String(format: "%.2f km", distanceM / 1000)
        let mins = Int(elapsedS / 60)
        let what: String = {
            switch phase {
            case "run": return reps > 0 ? "Running, block \(rep) of \(reps)" : "Running"
            case "walk": return "Walking to recover"
            case "warmup": return "Warming up"
            case "cooldown": return "Cooling down"
            case "done": return "Finished"
            case "paused": return "Paused"
            default: return phase.capitalized
            }
        }()
        let body = "\(what) · \(d) in \(mins) min" + (hr.map { " · heart \($0)" } ?? "")
        let click = (lat != nil && lon != nil) ? String(format: "https://maps.apple.com/?ll=%.5f,%.5f&q=Runner", lat!, lon!) : nil
        return ("Zone Two run", body, click)
    }
}
