// Life happens. A missed run is moved if the week has room without stacking hard days, otherwise
// dropped: never crammed. After a gap the plan eases back in. And when days become unavailable, the
// week's sessions are re-placed: the long run first, then quality, then easy runs, never two hard
// days back to back, and easy runs that no longer fit are dropped rather than squeezed in.

import Foundation

public enum FlexMove: Equatable, Sendable {
    case move(to: Int)
    case drop(reason: String)
}

public enum Flex {
    static func hard(_ s: PlanSession?) -> Bool { s.map { $0.isQuality || $0.type == "long" } ?? false }
    static func free(_ s: PlanSession?) -> Bool { s == nil || !(s!.isRun) }

    /// Run sessions on days before `today` that were neither done nor skipped.
    public static func missed(_ sessions: [PlanSession], today: Int, done: Set<Int>, skipped: Set<Int>) -> [PlanSession] {
        sessions.filter { $0.isRun && $0.day < today && !done.contains($0.day) && !skipped.contains($0.day) }
    }

    /// Where a missed session can go this week (from today on), or why it can't.
    public static func suggest(_ missed: PlanSession, sessions: [PlanSession], today: Int) -> FlexMove {
        let byDay = Dictionary(sessions.map { ($0.day, $0) }, uniquingKeysWith: { a, _ in a })
        let isHard = hard(missed)
        // A long run or quality session prefers a day without a hard neighbour; easy runs just need a free day.
        let candidates = (today...6).filter { free(byDay[$0]) }
        let fit = candidates.filter { d in
            !isHard || (!hard(byDay[d - 1]) && !hard(byDay[d + 1]))
        }
        // The long run likes the weekend; otherwise the soonest.
        let pick = missed.type == "long" ? (fit.last { $0 >= 5 } ?? fit.first) : fit.first
        if let d = pick { return .move(to: d) }
        if missed.type == "long" { return .drop(reason: "No free day this week without stacking it on a hard one. Skip it: next week's long run builds from the last one you did.") }
        if missed.isQuality { return .drop(reason: "Let it go: squeezing a hard session in costs more than missing one.") }
        return .drop(reason: "No room this week. One easy run missed changes nothing.")
    }

    /// How much of a week to run after `daysOff` without running: 1 is the full week.
    public static func easeBack(daysOff: Int) -> Double {
        switch daysOff {
        case ..<10: return 1
        case ..<21: return 0.8
        case ..<43: return 0.6
        default: return 0.5
        }
    }

    /// The week scaled for coming back: shorter runs, and after three weeks off, no hard sessions.
    public static func eased(_ sessions: [PlanSession], daysOff: Int) -> [PlanSession] {
        let f = easeBack(daysOff: daysOff)
        guard f < 1 else { return sessions }
        return sessions.map { s in
            guard s.isRun else { return s }
            var e = s
            if let m = e.minutes { e.minutes = (m * f / 5).rounded() * 5 }
            if let k = e.km { e.km = (k * f * 2).rounded() / 2 }
            if daysOff >= 21, s.isQuality {
                e.type = "easy"; e.title = "Easy run"; e.structure = nil; e.workout = nil
            }
            return e
        }
    }

    /// Re-place the week's sessions from `today` on so none falls on an unavailable day.
    /// Returns the new sessions and the ones that no longer fit.
    public static func rearrange(_ sessions: [PlanSession], unavailable: Set<Int>, today: Int) -> (sessions: [PlanSession], dropped: [PlanSession]) {
        let fixed = sessions.filter { $0.day < today || (!unavailable.contains($0.day) && !$0.isRun) }
        let toPlace = sessions.filter { $0.day >= today && $0.isRun }
        let rank: (PlanSession) -> Int = { $0.type == "long" ? 0 : $0.isQuality ? 1 : 2 }
        var placed: [Int: PlanSession] = [:]
        for s in fixed where s.day >= today && !s.isRun && !unavailable.contains(s.day) { placed[s.day] = s }
        var dropped: [PlanSession] = []
        let open = (today...6).filter { !unavailable.contains($0) }
        for s in toPlace.sorted(by: { (rank($0), $0.day) < (rank($1), $1.day) }) {
            let isHard = hard(s)
            func ok(_ d: Int) -> Bool {
                if let p = placed[d], p.isRun { return false }
                if isHard, hard(placed[d - 1]) || hard(placed[d + 1]) { return false }
                return true
            }
            // Keep its day if it can; the long run then prefers the weekend; others the nearest day.
            let order = open.sorted { a, b in
                if s.type == "long" { return (a >= 5 ? 0 : 1, abs(a - s.day)) < (b >= 5 ? 0 : 1, abs(b - s.day)) }
                return abs(a - s.day) < abs(b - s.day)
            }
            if let d = order.first(where: ok) {
                var m = s; m.day = d; placed[d] = m
            } else {
                dropped.append(s)
            }
        }
        let before = fixed.filter { $0.day < today }
        return ((before + placed.values).sorted { $0.day < $1.day }, dropped)
    }
}
