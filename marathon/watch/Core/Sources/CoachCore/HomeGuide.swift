// Out and back from the front door: when to turn around so the session ends at home.
//
// The rest of the session will cover:  running still owed × running speed
//                                      + walks still to come × walking speed
//                                      + the cool-down walk home × walking speed
// "Running still owed" is the plan's running target minus what's been run, so blocks cut at the
// ceiling (which the controller makes up with extra blocks) push the turn later by themselves.
// Speeds are this run's own, once there is enough of each. Turn when what's left would carry you
// as far as you've come (retracing the route); "turn soon" about two minutes before.

import Foundation

public struct HomeGuide: Sendable {
    /// The walk home after the blocks (the cool-down), seconds.
    public var cooldownS: Double = 300
    public private(set) var turned = false
    public private(set) var warned = false

    private var runDist = 0.0, runTime = 0.0, walkDist = 0.0, walkTime = 0.0
    private var lastT: Double?, lastD: Double?

    public init(cooldownS: Double = 300) { self.cooldownS = cooldownS }

    public var runSpeed: Double { runTime >= 60 ? max(1.6, runDist / runTime) : 2.3 }
    public var walkSpeed: Double { walkTime >= 60 ? max(0.8, walkDist / walkTime) : 1.4 }

    public struct Status: Equatable, Sendable {
        /// Metres the rest of the session would cover.
        public let reach: Double
        /// Metres covered so far (the way back, if you retrace it).
        public let out: Double
        /// Seconds until the turn (0 once it is time); nil after turning.
        public let turnInS: Double?
        /// Seconds the rest of the session should take.
        public let remainingS: Double
    }

    /// One second of the run. Returns a cue when it is time ("soon" first).
    public mutating func update(t: Double, distanceM: Double?, phase: BlockPhase, phaseElapsed: Double,
                                ranS: Double, runningTargetS: Double, rep: Int, plan: RunPlan,
                                meanWalkS: Double?, meanRunS: Double? = nil) -> (status: Status, cue: Cue?) {
        if let d = distanceM, let lt = lastT, let ld = lastD, t > lt, d >= ld {
            let dd = d - ld, dt = t - lt
            if phase == .run { runDist += dd; runTime += dt } else if phase != .cooldown { walkDist += dd; walkTime += dt }
        }
        if let d = distanceM { lastD = d }
        lastT = t

        let runBlock = plan.runMin * 60
        let walk = max(45, meanWalkS ?? plan.walkMin * 60)
        let owed = max(0, runningTargetS - ranS)
        // Blocks last what they have been lasting (cut ones are short), never more than the plan's.
        let blockLen = min(runBlock, max(30, meanRunS ?? runBlock))
        let current = phase == .run ? max(0, blockLen - phaseElapsed) : 0
        let owedAfter = max(0, owed - current)
        // Blocks not started yet: enough to owe the running, at least the planned number, at most 3 extra.
        let maxBlocks = plan.reps + 3
        let atLeast = max(0, plan.reps - rep)
        let future = max(0, min(maxBlocks - rep, max(atLeast, Int(ceil(owedAfter / blockLen)))))
        let runLeft = phase == .cooldown ? 0
            : current + max(Double(atLeast) * blockLen, min(owedAfter, Double(future) * blockLen))
        var walksLeft = Double(future) * walk
        if phase == .walk { walksLeft = max(0, walksLeft - min(walk, phaseElapsed)) }
        let warmLeft = phase == .warmup ? max(0, plan.warmupMin * 60 - phaseElapsed) : 0
        let cool = phase == .cooldown ? max(0, cooldownS - phaseElapsed) : cooldownS

        let reach = runLeft * runSpeed + (walksLeft + warmLeft + cool) * walkSpeed
        let out = distanceM ?? 0
        let remainingS = runLeft + walksLeft + warmLeft + cool
        let gap = reach - out
        let mix = phase == .run ? runSpeed : walkSpeed
        // Going out the gap closes at about twice your speed: you add distance and use up time.
        let turnIn = turned ? nil : max(0, gap / (2 * mix))
        let status = Status(reach: reach, out: out, turnInS: turnIn, remainingS: remainingS)

        guard !turned, out > 200 else { return (status, nil) }
        if gap <= 0 {
            turned = true
            return (status, .turnAround(soon: false))
        }
        if !warned, let s = turnIn, s <= 120 {
            warned = true
            return (status, .turnAround(soon: true))
        }
        return (status, nil)
    }
}
