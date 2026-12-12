// Structured workouts to the Apple Watch's own Workout app (WorkoutKit): each session's warm-up,
// repeats with pace or heart-rate alerts, and cool-down, scheduled on its day. The watch guides the
// steps; the finished workout lands in Health, and Zone Two brings it back in (HealthImport).
// Run/walk days are not sent: Zone Two's watch app runs those, governed by heart rate.

import Foundation
import HealthKit
import WorkoutKit
import CoachCore

enum WatchWorkouts {
    static var supported: Bool { WorkoutScheduler.isSupported }

    static func authorize() async -> Bool {
        let state = await WorkoutScheduler.shared.requestAuthorization()
        DiagnosticsLog.shared.record("workoutkit", "authorization \(state)")
        return state == .authorized
    }

    static func custom(_ w: StructuredWorkout) -> CustomWorkout {
        let warm = w.warmup.map { WorkoutKit.WorkoutStep(goal: goal($0), alert: alert($0)) }
        let cool = w.cooldown.map { WorkoutKit.WorkoutStep(goal: goal($0), alert: alert($0)) }
        let blocks = w.mainBlocks.map { b in
            IntervalBlock(steps: b.steps.map { s in
                IntervalStep(s.kind == .recovery ? .recovery : .work, goal: goal(s), alert: alert(s))
            }, iterations: max(1, b.repeats))
        }
        return CustomWorkout(activity: .running, location: .outdoor, displayName: w.name, warmup: warm, blocks: blocks, cooldown: cool)
    }

    private static func goal(_ s: CoachCore.WorkoutStep) -> WorkoutGoal {
        if let m = s.meters { return .distance(m, .meters) }
        if let t = s.seconds { return .time(t, .seconds) }
        return .open
    }

    private static func alert(_ s: CoachCore.WorkoutStep) -> (any WorkoutAlert)? {
        guard let t = s.target else { return nil }
        if let fast = t.paceFast, let slow = t.paceSlow, fast > 0, slow > 0 {
            let a: SpeedRangeAlert = .speed((1000 / slow)...(1000 / fast), unit: .metersPerSecond, metric: .current)
            return a
        }
        if let lo = t.hrLow, let hi = t.hrHigh {
            let a: HeartRateRangeAlert = .heartRate(lo...hi)
            return a
        }
        return nil
    }

    /// Put a session on the watch for its day, at 6 am.
    static func schedule(_ s: PlanSession, on day: Date) async -> Bool {
        guard let raw = s.workout, !s.isRunWalk else { return false }
        // Long steady runs get a step per gel when fuelling reminders are on (the step change is the reminder).
        let w = raw.fuelled(CoachStore.shared.fuel, paceSecKm: CoachStore.shared.plan?.meta?.paces?.easy ?? 360)
        var comps = Calendar.current.dateComponents([.year, .month, .day], from: day)
        comps.hour = 6
        await WorkoutScheduler.shared.schedule(WorkoutPlan(.custom(custom(w))), at: comps)
        DiagnosticsLog.shared.record("workoutkit", "scheduled \(w.name) for \(CoachBook.day(day))")
        return true
    }

    /// Every structured session left in a week (today on), sent to the watch. Returns how many.
    static func scheduleWeek(_ week: PlanWeek, starting monday: Date, skipping: (Int) -> Bool) async -> Int {
        guard await authorize() else { return -1 }
        let today = Calendar.current.startOfDay(for: Date())
        var n = 0
        for s in week.sessions where s.workout != nil && !s.isRunWalk && !skipping(s.day) {
            guard let d = Calendar.current.date(byAdding: .day, value: s.day, to: monday), d >= today else { continue }
            if await schedule(s, on: d) { n += 1 }
        }
        return n
    }
}
