// The run on the watch: a HealthKit workout session (so the app keeps running with the screen off),
// heart rate and distance from the watch, and CoachCore.RunCoach deciding everything once a second.
// This file only reads sensors, plays taps and publishes state for the screen.

import Foundation
import HealthKit
import WatchKit
import CoachCore

final class WorkoutManager: NSObject, ObservableObject {
    /// The optical sensor's reporting delay the block calls allow for (hr-blocks.js lagS).
    static let sensorDelayS = 10.0
    /// A reading older than this is not today's heart rate.
    static let freshS = 5.0

    let store = HKHealthStore()
    private var session: HKWorkoutSession?
    private var builder: HKLiveWorkoutBuilder?
    private var coach: RunCoach?
    private var timer: Timer?
    private var startDate: Date?
    private var lastHrAt: Date?
    private var distanceM: Double = 0
    private var demoT: Double = 0

    @Published var running = false
    @Published var heartRate: Double?
    @Published var elapsed: Double = 0
    @Published var phase: BlockPhase = .warmup
    @Published var rep = 0
    @Published var reps = 0
    @Published var phaseElapsed: Double = 0
    @Published var distance: Double = 0
    @Published var paceMps: Double?
    @Published var banner: String?
    @Published var lastSession: CompactSession?
    @Published var message: String?

    var plan: RunPlan { Connectivity.shared.plan }

    // MARK: - permissions

    func requestAuthorization() {
        guard !AppInfo.isDemo, HKHealthStore.isHealthDataAvailable() else { return }
        let read: Set<HKObjectType> = [
            HKQuantityType(.heartRate),
            HKQuantityType(.distanceWalkingRunning),
            HKQuantityType(.activeEnergyBurned),
            HKObjectType.workoutType(),
        ]
        let share: Set<HKSampleType> = [HKObjectType.workoutType()]
        store.requestAuthorization(toShare: share, read: read) { ok, error in
            DiagnosticsLog.shared.record("health", "authorization ok=\(ok) \(error?.localizedDescription ?? "")")
            if let error { DispatchQueue.main.async { self.message = error.localizedDescription } }
        }
    }

    // MARK: - run

    func start() {
        let now = Date()
        let p = plan
        coach = RunCoach(plan: p, startedAt: now, lagS: Self.sensorDelayS)
        startDate = now
        lastHrAt = nil
        heartRate = nil
        distanceM = 0
        demoT = 0
        distance = 0
        paceMps = nil
        rep = 0
        reps = p.reps
        phase = coach!.phase
        lastSession = nil
        message = nil
        banner = p.warmupMin > 0 ? "Walk \(RunPlan.minutesText(p.warmupMin)) min to warm up" : nil
        DiagnosticsLog.shared.record("run", "start \(p.summary)\(AppInfo.isDemo ? " (demo)" : "")")

        if !AppInfo.isDemo {
            let config = HKWorkoutConfiguration()
            config.activityType = .running
            config.locationType = .outdoor
            do {
                let s = try HKWorkoutSession(healthStore: store, configuration: config)
                let b = s.associatedWorkoutBuilder()
                b.dataSource = HKLiveWorkoutDataSource(healthStore: store, workoutConfiguration: config)
                s.delegate = self
                b.delegate = self
                session = s
                builder = b
                s.startActivity(with: now)
                b.beginCollection(withStart: now) { ok, error in
                    DiagnosticsLog.shared.record("health", "collection ok=\(ok) \(error?.localizedDescription ?? "")")
                }
            } catch {
                DiagnosticsLog.shared.record("health", "workout failed to start: \(error.localizedDescription)")
                message = "Could not start the workout: \(error.localizedDescription)"
                coach = nil
                return
            }
        }
        running = true
        WKInterfaceDevice.current().play(.start)
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
    }

    func skipWarmup() {
        guard let coach, coach.skipWarmup() else { return }
        DiagnosticsLog.shared.record("run", "warm-up skipped")
        tick()
    }

    func end() {
        timer?.invalidate()
        timer = nil
        guard let coach, let startDate else { running = false; return }
        let now = Date()
        let t = AppInfo.isDemo ? demoT : now.timeIntervalSince(startDate)
        let result = coach.finish(t: t)
        self.coach = nil
        session?.end()
        builder?.endCollection(withEnd: now) { [weak self] _, _ in
            self?.builder?.finishWorkout { workout, error in
                DiagnosticsLog.shared.record("health", "workout saved=\(workout != nil) \(error?.localizedDescription ?? "")")
            }
        }
        running = false
        banner = nil
        lastSession = result
        WKInterfaceDevice.current().play(.stop)
        do {
            let url = try Sessions.store.save(result)
            DiagnosticsLog.shared.record("run", "saved \(url.lastPathComponent): \(result.stats.hrBlocks?.runBlocks ?? 0) blocks, "
                                                + "\(result.stats.distanceM) m, hr coverage \(result.stats.hrCoveragePct)%")
            if !AppInfo.isDemo { Connectivity.shared.sendSession(at: url) }
        } catch {
            DiagnosticsLog.shared.record("run", "could not save the session: \(error.localizedDescription)")
            message = "The run could not be saved: \(error.localizedDescription)"
        }
    }

    private func tick() {
        guard let coach, let startDate else { return }
        let t: Double
        var hr: Double?
        if AppInfo.isDemo {
            demoT += 1
            t = demoT
            hr = demoHeartRate(coach)
            heartRate = hr
            distanceM += coach.phase == .run ? 2.2 : 1.5
        } else {
            t = Date().timeIntervalSince(startDate)
            if let at = lastHrAt, Date().timeIntervalSince(at) <= Self.freshS { hr = heartRate }
        }
        elapsed = t
        for cue in coach.tick(t: t, hr: hr, distanceM: distanceM) { play(cue) }
        phase = coach.phase
        rep = coach.rep
        phaseElapsed = coach.phaseElapsed
        distance = distanceM
        paceMps = coach.recorder.currentSpeed()
    }

    private func play(_ cue: Cue) {
        let device = WKInterfaceDevice.current()
        switch cue {
        case let .run(rep, of, extra):
            banner = extra ? "Run — extra block \(rep - of)" : "Run — block \(rep) of \(of)"
            device.play(.start)
        case let .walk(reason):
            banner = reason == "ceiling" ? "Walk — heart rate at the ceiling" : "Walk"
            device.play(.stop)
        case .cooldown:
            banner = "Blocks done — walk to cool down, then End"
            device.play(.success)
        case let .easeOff(hr):
            banner = "Ease off — \(hr)"
            device.play(.directionDown)
        case .hrLost:
            banner = "No heart rate — blocks on the clock"
            device.play(.failure)
        case .hrBack:
            banner = "Heart rate back"
            device.play(.click)
        }
        DiagnosticsLog.shared.record("cue", banner ?? "\(cue)")
    }

    /// The simulator has no heart: a plausible one for screenshots.
    private func demoHeartRate(_ coach: RunCoach) -> Double {
        switch coach.phase {
        case .run: return min(158, 132 + coach.phaseElapsed / 8)
        default: return max(118, (heartRate ?? 120) - 0.5)
        }
    }

    /// Demo mode: start, skip the warm-up and run 90 s of block 1, so the screenshot shows a run.
    func startDemoRun() {
        start()
        skipWarmup()
        for _ in 0..<90 { tick() }
    }
}

extension WorkoutManager: HKWorkoutSessionDelegate {
    func workoutSession(_ workoutSession: HKWorkoutSession, didChangeTo toState: HKWorkoutSessionState,
                        from fromState: HKWorkoutSessionState, date: Date) {
        DiagnosticsLog.shared.record("health", "session \(fromState.rawValue) -> \(toState.rawValue)")
    }

    func workoutSession(_ workoutSession: HKWorkoutSession, didFailWithError error: Error) {
        DiagnosticsLog.shared.record("health", "session failed: \(error.localizedDescription)")
        DispatchQueue.main.async { self.message = error.localizedDescription }
    }
}

extension WorkoutManager: HKLiveWorkoutBuilderDelegate {
    func workoutBuilderDidCollectEvent(_ workoutBuilder: HKLiveWorkoutBuilder) {}

    func workoutBuilder(_ workoutBuilder: HKLiveWorkoutBuilder, didCollectDataOf collectedTypes: Set<HKSampleType>) {
        let hrType = HKQuantityType(.heartRate)
        let distType = HKQuantityType(.distanceWalkingRunning)
        var bpm: Double?
        var metres: Double?
        if collectedTypes.contains(hrType), let q = workoutBuilder.statistics(for: hrType)?.mostRecentQuantity() {
            bpm = q.doubleValue(for: HKUnit.count().unitDivided(by: .minute()))
        }
        if collectedTypes.contains(distType), let q = workoutBuilder.statistics(for: distType)?.sumQuantity() {
            metres = q.doubleValue(for: .meter())
        }
        DispatchQueue.main.async {
            if let bpm {
                self.heartRate = bpm
                self.lastHrAt = Date()
            }
            if let metres { self.distanceM = metres }
        }
    }
}
