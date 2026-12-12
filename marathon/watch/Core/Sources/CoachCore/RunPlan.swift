// The session the athlete runs today: the ladder rung (blocks x minutes) and the heart-rate limits.
// Set on the iPhone (or on the watch), carried to the watch, and stored with every run.

import Foundation

public struct RunPlan: Codable, Equatable, Sendable {
    /// Run blocks end here (the athlete's own ceiling; 165 since 24 October, see coach-template.html).
    public var ceilingBpm: Double
    /// Walks end here (heart-rate reserve floor, as the web app computes it for resting 67).
    public var floorBpm: Double
    /// The rung: blocks of up to `runMin` minutes, `reps` of them.
    public var runMin: Double
    public var reps: Int
    /// The prescribed walk; heart rate usually ends it sooner (see HrBlocks).
    public var walkMin: Double
    /// The walk warm-up before the first block. Skippable on the watch.
    public var warmupMin: Double
    /// Running power (W) that settles at the ceiling, learned from past runs (PowerGuide); nil until known.
    public var ceilingWatts: Double? = nil
    /// Fuelling reminders (FuelSettings): every `fuelEveryMin` from `fuelStartMin`, `fuelGrams` a serving.
    public var fuelEveryMin: Double? = nil
    public var fuelStartMin: Double? = nil
    public var fuelGrams: Int? = nil
    /// Indoors on a treadmill: no GPS, distance from the watch's motion sensors.
    public var treadmill: Bool? = nil

    public static let standard = RunPlan(ceilingBpm: 165, floorBpm: 133, runMin: 4, reps: 5, walkMin: 2, warmupMin: 5)

    public init(ceilingBpm: Double, floorBpm: Double, runMin: Double, reps: Int, walkMin: Double, warmupMin: Double = 5) {
        self.ceilingBpm = ceilingBpm
        self.floorBpm = floorBpm
        self.runMin = runMin
        self.reps = reps
        self.walkMin = walkMin
        self.warmupMin = warmupMin
    }

    /// Held inside limits a person could mean: a typo must not become a 300 bpm ceiling or 0 blocks.
    public func clamped() -> RunPlan {
        var p = self
        p.ceilingBpm = min(200, max(110, ceilingBpm.rounded()))
        p.floorBpm = min(p.ceilingBpm - 10, max(80, floorBpm.rounded()))
        p.runMin = min(40, max(0.5, (runMin * 2).rounded() / 2))
        p.reps = min(20, max(1, reps))
        p.walkMin = min(10, max(0.5, (walkMin * 2).rounded() / 2))
        p.warmupMin = min(15, max(0, warmupMin.rounded()))
        return p
    }

    /// "5 × 4 min · 165 / 133"
    public var summary: String {
        "\(reps) × \(Self.minutesText(runMin)) min · \(Int(ceilingBpm)) / \(Int(floorBpm))"
    }

    /// The web app's session title, so a watch run reads like a phone run in an audit.
    public var title: String { "Run-walk: \(reps) blocks of up to \(Self.minutesText(runMin)) min" }

    public var runningTargetS: Double { runMin * 60 * Double(reps) }

    public static func minutesText(_ m: Double) -> String {
        m == m.rounded() ? String(Int(m)) : String(format: "%.1f", m)
    }

    /// The controller for this plan.
    public func makeBlocks(lagS: Double) -> HrBlocks {
        var cfg = HrBlockConfig()
        cfg.lagS = lagS
        cfg.warmupS = warmupMin * 60
        return HrBlocks(ceilingBpm: ceilingBpm, floorBpm: floorBpm, runBlockS: runMin * 60, walkS: walkMin * 60,
                        reps: reps, runningTargetS: runningTargetS, config: cfg)
    }
}
