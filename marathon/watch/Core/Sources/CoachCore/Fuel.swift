// Fuelling on the run. Nobody else reminds runners to eat mid-run, and bonking on a long run is the
// classic avoidable failure. The runner says how many grams of carbohydrate an hour they aim for
// (30-60 is the usual range for runs of 1-2.5 hours; up to 90 for trained guts) and how much one gel
// or chew serving holds; the first reminder comes after `startMin` (default 40), then every
// `grams / (g/h)` hours. Only runs expected to last `minRunMin` or more get reminders.

import Foundation

public struct FuelSettings: Codable, Equatable, Sendable {
    public var on: Bool = false
    public var carbsPerHour: Double = 45
    public var gramsPerServing: Double = 25
    public var startMin: Double = 40
    /// Runs planned shorter than this get no reminders.
    public var minRunMin: Double = 60

    public init() {}

    /// Minutes between servings (at least 10).
    public var everyMin: Double { max(10, (gramsPerServing / max(1, carbsPerHour) * 60).rounded()) }

    /// Fuel the plan, if the run is long enough to need it.
    public func apply(to plan: RunPlan, expectedMinutes: Double) -> RunPlan {
        var p = plan
        guard on, expectedMinutes >= minRunMin else { p.fuelEveryMin = nil; p.fuelStartMin = nil; p.fuelGrams = nil; return p }
        p.fuelEveryMin = everyMin
        p.fuelStartMin = startMin
        p.fuelGrams = Int(gramsPerServing.rounded())
        return p
    }

    /// Servings for a run of `minutes`.
    public func servings(forMinutes minutes: Double) -> Int {
        guard on, minutes >= minRunMin, minutes > startMin else { return 0 }
        return Int(((minutes - startMin) / everyMin).rounded(.down)) + 1
    }
}

/// When the next serving is due, during the run.
public struct FuelWatch: Sendable {
    public let everyS: Double
    public let startS: Double
    public private(set) var count = 0

    public init(everyMin: Double, startMin: Double) {
        everyS = everyMin * 60
        startS = startMin * 60
    }

    /// Feed active seconds; returns the serving number when one falls due.
    public mutating func update(t: Double) -> Int? {
        let due = startS + Double(count) * everyS
        guard t >= due else { return nil }
        count += 1
        return count
    }
}

extension RunPlan {
    /// Minutes the session should take: warm-up, blocks and walks, a five-minute cool-down.
    public var expectedMinutes: Double { warmupMin + Double(reps) * (runMin + walkMin) + 5 }
}

extension StructuredWorkout {
    /// For sessions run in the Apple Watch's own Workout app, which has no timed reminders: the
    /// steady part is split into timed steps that end when a serving is due, so the step change (a
    /// haptic and the step's label on screen) is the reminder. Only single-step steady sessions long
    /// enough to need fuel are split; anything else comes back unchanged.
    public func fuelled(_ fs: FuelSettings, paceSecKm: Double) -> StructuredWorkout {
        guard fs.on else { return self }
        let main = mainBlocks
        guard main.count == 1, main[0].repeats == 1, main[0].steps.count == 1 else { return self }
        let step = main[0].steps[0]
        let total = step.seconds ?? step.meters.map { $0 / 1000 * paceSecKm } ?? 0
        let before = (warmup?.seconds ?? 0) / 60
        guard (total / 60) + before >= fs.minRunMin else { return self }
        var parts: [WorkoutStep] = [], at = 0.0, n = 0
        var cut = max(60, fs.startMin * 60 - before * 60)
        while at + cut < total - 120 {
            n += 1
            parts.append(WorkoutStep(step.kind, seconds: cut, target: step.target, label: n == 1 ? step.label : "Fuel: gel \(n - 1) done"))
            at += cut
            cut = fs.everyMin * 60
        }
        parts.append(WorkoutStep(step.kind, seconds: total - at, target: step.target, label: n > 0 ? "Fuel: gel \(n)" : step.label))
        // Each later step opens with its fuel label: the moment it appears is the moment to eat.
        for i in parts.indices where i > 0 { parts[i].label = "Fuel now: gel \(i)" }
        var b: [WorkoutBlock] = []
        if let w = warmup { b.append(WorkoutBlock(1, [w])) }
        b += parts.map { WorkoutBlock(1, [$0]) }
        if let c = cooldown { b.append(WorkoutBlock(1, [c])) }
        return StructuredWorkout(name: name, blocks: b, purpose: purpose + " Each new step is a fuel reminder.")
    }
}
