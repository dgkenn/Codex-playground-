// Niggles: a port of marathon/tools/load-watch.js painTrend and painHolds. Focal pain stops running
// whatever its score; over 5/10 stops; a pattern (escalating, 3+ entries in a fortnight, there the
// next morning, worse as the run goes on) holds the ladder.

import Foundation

public enum PainTiming: String, Codable, CaseIterable, Sendable {
    case duringRun = "during_run", afterRun = "after_run", nextMorning = "next_morning", allTime = "all_time"
}

public struct PainEntry: Codable, Equatable, Identifiable, Sendable {
    public var id: String { "\(day)|\(site)|\(level)" }
    /// "YYYY-MM-DD"
    public var day: String
    public var site: String
    /// 0-10
    public var level: Int
    public var timing: PainTiming
    /// One specific point you can press on.
    public var focal: Bool
    public var worsensDuringRun: Bool

    public init(day: String, site: String, level: Int, timing: PainTiming, focal: Bool, worsensDuringRun: Bool) {
        self.day = day; self.site = site; self.level = level; self.timing = timing
        self.focal = focal; self.worsensDuringRun = worsensDuringRun
    }
}

public enum PainVerdict: Int, Codable, Comparable, Sendable {
    case urgent = 0, stopAndAssess = 1, holdVolume = 2, watch = 3
    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}

public struct PainTrend: Equatable, Sendable {
    public let site: String
    public let entries: Int
    public let maxLevel: Int
    public let verdict: PainVerdict
    public let message: String
}

public enum Niggles {
    public static let windowDays = 14
    public static let escalationDays = 3
    public static let commonSites = ["left shin", "right shin", "left calf", "right calf", "left knee", "right knee",
                                     "left achilles", "right achilles", "left foot", "right foot", "left hip", "right hip"]

    public static func trend(_ entries: [PainEntry], asOf: String? = nil) -> [PainTrend] {
        let es = entries.filter { !$0.site.isEmpty }
        guard let end = asOf ?? es.map(\.day).max() else { return [] }
        let endN = ReadinessCalc.dayNum(end), startN = endN - (windowDays - 1)
        let recent = es.filter { let d = ReadinessCalc.dayNum($0.day); return d >= startN && d <= endN }
        var out: [PainTrend] = []
        for site in Set(recent.map(\.site)).sorted() {
            let list = recent.filter { $0.site == site }.sorted { $0.day < $1.day }
            let levels = list.map(\.level)
            var escalating = false
            if levels.count >= 3 {
                let mid = levels.count / 2
                let a = Double(levels[..<mid].reduce(0, +)) / Double(mid)
                let b = Double(levels[mid...].reduce(0, +)) / Double(levels.count - mid)
                escalating = b > a + 0.5
            }
            let maxL = levels.max() ?? 0
            let nextMorning = list.contains { $0.timing == .nextMorning }
            let worsening = list.contains(where: \.worsensDuringRun)
            let verdict: PainVerdict
            let message: String
            if list.contains(where: \.focal) {
                verdict = .urgent
                message = "Pain at a single point on the \(site). Focal bone tenderness is how a stress injury presents: stop running and get it assessed before the next run."
            } else if maxL > 5 {
                verdict = .stopAndAssess
                message = "Pain reached \(maxL)/10 at the \(site). Above 5/10 the rule is stop: no running until it is under 3/10 at rest and walking, then restart from the ladder."
            } else if escalating || list.count >= escalationDays || nextMorning || worsening {
                verdict = .holdVolume
                var why: [String] = []
                if escalating { why.append("it is getting worse across the fortnight") }
                if list.count >= escalationDays { why.append("it has come up \(list.count) times") }
                if nextMorning { why.append("it is there the morning after") }
                if worsening { why.append("it worsens as the run goes on") }
                message = "The \(site) is a pattern, not a niggle: \(why.joined(separator: ", and ")). Volume holds until two clean weeks."
            } else {
                verdict = .watch
                message = "Occasional mild discomfort at the \(site) (max \(maxL)/10). Keep logging it."
            }
            out.append(PainTrend(site: site, entries: list.count, maxLevel: maxL, verdict: verdict, message: message))
        }
        return out.sorted { $0.verdict < $1.verdict }
    }

    /// load-watch.js painHolds: does anything in the log stop the ladder?
    public static func hold(_ trends: [PainTrend]) -> (stop: Bool, site: String, message: String)? {
        guard let worst = trends.first else { return nil }
        switch worst.verdict {
        case .urgent, .stopAndAssess: return (true, worst.site, worst.message)
        case .holdVolume: return (false, worst.site, worst.message)
        case .watch: return nil
        }
    }
}
