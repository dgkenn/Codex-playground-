// What the watch face shows, decided here so it is testable: the phase title, the countdown (or the
// heart-rate target that ends a walk), how full the edge ring is, the block pills, and the zone the
// heart rate is in. The watch view only lays these out.

import Foundation

public enum HrZone: String, Sendable {
    /// Under the floor: recovered.
    case recovered
    /// Between floor and the warning band: where running belongs.
    case steady
    /// Within `warnBpm` of the ceiling.
    case near
    /// At or over the ceiling.
    case over
    case unknown
}

public struct RunDisplay: Equatable, Sendable {
    public enum Tone: String, Sendable { case warmup, run, walk, cooldown, paused }
    public enum Pill: String, Sendable { case done, current, todo }

    public let tone: Tone
    /// "RUN 2 of 5", "WALK", "WARM-UP", "COOL-DOWN", "PAUSED"
    public let title: String
    /// The big line: "2:14" (time left in a run block or the warm-up) or "0:48" (time walked).
    public let clock: String
    /// What the clock means: "left", "walking · to 133", "warm-up left", "cool-down".
    public let clockCaption: String
    /// 0...1, how full the edge ring is.
    public let progress: Double
    public let pills: [Pill]
    public let zone: HrZone

    public static let warnBpm = 5.0

    public static func zone(hr: Double?, floor: Double, ceiling: Double) -> HrZone {
        guard let hr else { return .unknown }
        if hr >= ceiling { return .over }
        if hr >= ceiling - warnBpm { return .near }
        if hr <= floor { return .recovered }
        return .steady
    }

    public static func make(phase: BlockPhase, rep: Int, phaseElapsed: Double, hr: Double?,
                            plan: RunPlan, paused: Bool) -> RunDisplay {
        let z = zone(hr: hr, floor: plan.floorBpm, ceiling: plan.ceilingBpm)
        // Pills: one per planned block (extra blocks add to the end as they happen).
        let count = max(plan.reps, rep)
        let pills: [Pill] = (1...max(1, count)).map { i in
            switch phase {
            case .warmup: return .todo
            case .run: return i < rep ? .done : i == rep ? .current : .todo
            default: return i <= rep ? .done : .todo
            }
        }
        let el = max(0, phaseElapsed)
        func clock(_ s: Double) -> String {
            let n = max(0, Int(s.rounded(.up)))
            return String(format: "%d:%02d", n / 60, n % 60)
        }
        let blockTitle = rep > plan.reps ? "EXTRA \(rep - plan.reps)" : "RUN \(rep) of \(plan.reps)"
        if paused {
            return RunDisplay(tone: .paused, title: "PAUSED", clock: clock(el), clockCaption: "paused in \(phase.rawValue)",
                              progress: 0, pills: pills, zone: z)
        }
        switch phase {
        case .warmup:
            let w = plan.warmupMin * 60
            if el < w {
                return RunDisplay(tone: .warmup, title: "WARM-UP", clock: clock(w - el), clockCaption: "warm-up left",
                                  progress: el / w, pills: pills, zone: z)
            }
            return RunDisplay(tone: .warmup, title: "WARM-UP", clock: "\(Int(plan.floorBpm))", clockCaption: "first block at",
                              progress: 1, pills: pills, zone: z)
        case .run:
            let b = plan.runMin * 60
            return RunDisplay(tone: .run, title: blockTitle, clock: clock(b - el), clockCaption: "left in block",
                              progress: min(1, el / b), pills: pills, zone: z)
        case .walk:
            // A walk ends when heart rate is back at the floor: the ring fills as it falls.
            let p: Double
            if let hr { p = min(1, max(0, (plan.ceilingBpm - hr) / max(1, plan.ceilingBpm - plan.floorBpm))) }
            else { p = min(1, el / max(1, plan.walkMin * 60)) }
            return RunDisplay(tone: .walk, title: "WALK", clock: clock(el), clockCaption: "walking · to \(Int(plan.floorBpm))",
                              progress: p, pills: pills, zone: z)
        case .cooldown, .done:
            return RunDisplay(tone: .cooldown, title: "COOL-DOWN", clock: clock(el), clockCaption: "blocks done · End when ready",
                              progress: 1, pills: pills, zone: z)
        }
    }
}
