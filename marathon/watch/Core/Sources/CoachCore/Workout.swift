// Structured workouts: warm-up, the work (repeats of run / recover steps with pace or heart-rate
// targets), cool-down. The plan builder writes them; the iPhone shows them and sends them to the
// Apple Watch's Workout app (WorkoutKit); a run/walk day is run by Zone Two's own watch app instead.

import Foundation

public enum StepKind: String, Codable, Sendable {
    case warmup, work, recovery, cooldown, steady
}

public struct StepTarget: Codable, Equatable, Sendable {
    /// Pace range, seconds per km: `fast` is the smaller number.
    public var paceFast: Double?
    public var paceSlow: Double?
    /// Heart-rate range, bpm.
    public var hrLow: Double?
    public var hrHigh: Double?
    /// Words for effort when there is no number ("hard uphill", "relaxed and quick").
    public var effort: String?

    public init(paceFast: Double? = nil, paceSlow: Double? = nil, hrLow: Double? = nil, hrHigh: Double? = nil, effort: String? = nil) {
        self.paceFast = paceFast; self.paceSlow = paceSlow; self.hrLow = hrLow; self.hrHigh = hrHigh; self.effort = effort
    }

    public func text(miles: Bool) -> String {
        var parts: [String] = []
        if let f = paceFast, let s = paceSlow {
            let a = TrainingPaces.text(f, miles: miles), b = TrainingPaces.text(s, miles: miles)
            parts.append(a == b ? a : "\(a.split(separator: "/")[0])–\(b)")
        }
        if let lo = hrLow, let hi = hrHigh { parts.append("\(Int(lo))–\(Int(hi)) bpm") }
        else if let hi = hrHigh { parts.append("under \(Int(hi)) bpm") }
        if let e = effort { parts.append(e) }
        return parts.joined(separator: " · ")
    }
}

public struct WorkoutStep: Codable, Equatable, Sendable {
    public var kind: StepKind
    public var seconds: Double?
    public var meters: Double?
    public var target: StepTarget?
    public var label: String?

    public init(_ kind: StepKind, seconds: Double? = nil, meters: Double? = nil, target: StepTarget? = nil, label: String? = nil) {
        self.kind = kind; self.seconds = seconds; self.meters = meters; self.target = target; self.label = label
    }

    /// Estimated seconds, using the target pace (or `paceGuess`) for distance steps.
    func estSeconds(paceGuess: Double) -> Double {
        if let s = seconds { return s }
        let pace = target?.paceSlow.flatMap { slow in target?.paceFast.map { (slow + $0) / 2 } } ?? paceGuess
        return (meters ?? 0) / 1000 * pace
    }

    func estMeters(paceGuess: Double) -> Double {
        if let m = meters { return m }
        let pace = target?.paceSlow.flatMap { slow in target?.paceFast.map { (slow + $0) / 2 } } ?? paceGuess
        return (seconds ?? 0) / pace * 1000
    }

    public func text(miles: Bool) -> String {
        var amount = ""
        if let m = meters {
            amount = miles && m >= 1000 && m.truncatingRemainder(dividingBy: 200) != 0 || miles && m >= 1600 ? String(format: "%.1f mi", m / 1609.344)
                : m >= 1000 ? String(format: m.truncatingRemainder(dividingBy: 1000) == 0 ? "%.0f km" : "%.1f km", m / 1000)
                : "\(Int(m)) m"
        } else if let s = seconds {
            amount = s >= 60 && s.truncatingRemainder(dividingBy: 60) == 0 ? "\(Int(s / 60)) min" : s >= 60 ? "\(Int(s) / 60):\(String(format: "%02d", Int(s) % 60))" : "\(Int(s)) s"
        }
        let name = label ?? kind.rawValue.capitalized
        let t = target.map { $0.text(miles: miles) } ?? ""
        return [name, amount, t].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

/// A group of steps done `repeats` times (1 for a plain warm-up or cool-down).
public struct WorkoutBlock: Codable, Equatable, Sendable {
    public var repeats: Int
    public var steps: [WorkoutStep]
    public init(_ repeats: Int = 1, _ steps: [WorkoutStep]) { self.repeats = repeats; self.steps = steps }
}

public struct StructuredWorkout: Codable, Equatable, Sendable {
    public var name: String
    public var blocks: [WorkoutBlock]
    /// Why this session, in one sentence (shown above the steps).
    public var purpose: String

    public init(name: String, blocks: [WorkoutBlock], purpose: String) {
        self.name = name; self.blocks = blocks; self.purpose = purpose
    }

    public func estSeconds(easyPace: Double) -> Double {
        blocks.reduce(0) { $0 + Double($1.repeats) * $1.steps.reduce(0) { $0 + $1.estSeconds(paceGuess: easyPace) } }
    }

    public func estMeters(easyPace: Double) -> Double {
        blocks.reduce(0) { $0 + Double($1.repeats) * $1.steps.reduce(0) { $0 + $1.estMeters(paceGuess: easyPace) } }
    }

    /// The warm-up and cool-down, when the workout has them as single steps at either end.
    public var warmup: WorkoutStep? { blocks.first.flatMap { $0.repeats == 1 && $0.steps.count == 1 && $0.steps[0].kind == .warmup ? $0.steps[0] : nil } }
    public var cooldown: WorkoutStep? { blocks.last.flatMap { $0.repeats == 1 && $0.steps.count == 1 && $0.steps[0].kind == .cooldown ? $0.steps[0] : nil } }
    /// Everything between them.
    public var mainBlocks: [WorkoutBlock] {
        var b = blocks
        if warmup != nil { b.removeFirst() }
        if cooldown != nil, !b.isEmpty { b.removeLast() }
        return b
    }
}

extension String {
    /// "Easy 6.5 km" → "Easy 4 mi" when the athlete reads miles (track reps in metres stay as they are).
    public func inUnits(miles: Bool) -> String {
        guard miles, let re = try? NSRegularExpression(pattern: "(\\d+(?:\\.\\d+)?) km") else { return self }
        var out = self
        for m in re.matches(in: self, range: NSRange(startIndex..., in: self)).reversed() {
            guard let r = Range(m.range, in: out), let nr = Range(m.range(at: 1), in: self), let km = Double(self[nr]) else { continue }
            let mi = km / 1.609344
            out.replaceSubrange(r, with: (mi >= 10 || abs(mi - mi.rounded()) < 0.05 ? String(Int(mi.rounded())) : String(format: "%.1f", mi)) + " mi")
        }
        return out
    }
}

extension PlanSession {
    /// The name to show: the workout's (in the athlete's units) or the session title.
    public func displayName(miles: Bool) -> String { (workout?.name ?? title).inUnits(miles: miles) }
}
