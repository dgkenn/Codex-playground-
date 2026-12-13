// The run on the watch: a HealthKit workout session (so the app keeps running with the screen off),
// heart rate from the Polar armband over Bluetooth (HeartBand) with the wrist sensor as the fallback
// (CoachCore.HrFusion), pace from Apple's running speed or GPS Doppler (SpeedFilter), cadence from the
// pedometer, running power, distance from the watch, height from the barometer, a GPS route, and
// CoachCore.RunCoach deciding everything once a second. This file only reads sensors, plays taps and
// the voice, and publishes state for the screen.

import CoreLocation
import CoreMotion
import Foundation
import HealthKit
import WatchKit
import CoachCore

final class WorkoutManager: NSObject, ObservableObject {
    static let shared = WorkoutManager()

    /// The optical sensor's reporting delay the block calls allow for (hr-blocks.js lagS).
    static let sensorDelayS = 10.0
    /// A reading older than this is not today's heart rate.
    static let freshS = 10.0

    let store = HKHealthStore()
    private var session: HKWorkoutSession?
    private var builder: HKLiveWorkoutBuilder?
    private var routeBuilder: HKWorkoutRouteBuilder?
    private let location = CLLocationManager()
    private let altimeter = CMAltimeter()
    private let pedometer = CMPedometer()
    private var fusion = HrFusion()
    /// Spikes, cadence lock, a Kalman blend and a quality for every second (CoachCore.HrCleaner).
    private var cleaner = HrCleaner()
    private var speedFilter = SpeedFilter()
    /// Metres per step, learned on good GPS (CoachCore.StrideModel): pace and distance under trees.
    private var strideModel = StrideStore.load()
    private var appleSpeed: (v: Double, at: Double)?
    private var cadence: (spm: Double, at: Date)?
    /// Beat-to-beat intervals from a chest strap: (run time, ms), the last few minutes.
    private var rrBuffer: [(t: Double, ms: Double)] = []
    private var lastDfaT: Double = 0
    private var power: (w: Double, at: Date)?
    private var coach: RunCoach?
    private var timer: Timer?
    private var startDate: Date?
    private var pausedAt: Date?
    private var pausedTotal: Double = 0
    private var lastHrAt: Date?
    private var distanceM: Double = 0
    private var altitudeM: Double?
    private var demoT: Double = 0
    private var fixes = 0

    @Published var running = false
    @Published var paused = false
    @Published var heartRate: Double?
    /// Where the heart rate on the face came from.
    @Published var hrSource: HrSource?
    @Published var cadenceSpm: Double?
    /// Out-and-back: how far the rest reaches, when to turn, how long home is.
    @Published var home: HomeGuide.Status?
    /// No heart rate at all this run: the face shows the block clock big instead.
    @Published var noSensor = false
    /// This run is on a treadmill (set at start from `treadmill`).
    private(set) var indoor = false
    static let treadmillKey = "zonetwo.treadmill"
    /// Indoors on a treadmill: no GPS, no turn-for-home, distance from the watch's motion sensors.
    static var treadmill: Bool {
        get { UserDefaults.standard.bool(forKey: treadmillKey) }
        set { UserDefaults.standard.set(newValue, forKey: treadmillKey) }
    }
    static let batterySaverKey = "zonetwo.batterySaver"
    /// Long runs: GPS to ~10 m and a fix every 10 m instead of every metre, for hours more battery.
    static var batterySaver: Bool {
        get { UserDefaults.standard.bool(forKey: batterySaverKey) }
        set { UserDefaults.standard.set(newValue, forKey: batterySaverKey) }
    }
    static let outAndBackKey = "zonetwo.outAndBack"
    static var outAndBack: Bool {
        get { UserDefaults.standard.object(forKey: outAndBackKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: outAndBackKey) }
    }
    @Published var elapsed: Double = 0
    @Published var phase: BlockPhase = .warmup
    @Published var rep = 0
    @Published var reps = 0
    @Published var phaseElapsed: Double = 0
    @Published var distance: Double = 0
    @Published var paceMps: Double?
    @Published var gradePct: Int?
    /// What the face shows (CoachCore.RunDisplay), refreshed every second and on pause.
    @Published var display: RunDisplay?
    @Published var plannedReps = 0
    @Published var banner: String?
    /// The finished run, waiting for the athlete's rating before it goes to the iPhone.
    @Published var lastSession: CompactSession?
    @Published var message: String?

    var plan: RunPlan { Connectivity.shared.plan }

    override init() {
        super.init()
        location.delegate = self
        location.desiredAccuracy = kCLLocationAccuracyBest
        location.activityType = .fitness
    }

    // MARK: - permissions

    func requestAuthorization() {
        guard !AppInfo.isDemo, HKHealthStore.isHealthDataAvailable() else { return }
        // Motion & Fitness (barometer hills, step rate): ask now, on the start screen, not mid-run.
        if CMMotionActivityManager.authorizationStatus() == .notDetermined, CMPedometer.isStepCountingAvailable() {
            pedometer.queryPedometerData(from: Date().addingTimeInterval(-60), to: Date()) { _, error in
                if let error { DiagnosticsLog.shared.record("motion", "permission ask: \(error.localizedDescription)") }
            }
        }
        let read: Set<HKObjectType> = [
            HKQuantityType(.heartRate),
            HKQuantityType(.distanceWalkingRunning),
            HKQuantityType(.activeEnergyBurned),
            HKQuantityType(.runningSpeed),
            HKQuantityType(.runningPower),
            HKQuantityType(.stepCount),
            HKObjectType.workoutType(),
        ]
        let share: Set<HKSampleType> = [HKObjectType.workoutType(), HKSeriesType.workoutRoute(),
                                        HKQuantityType(.runningSpeed), HKQuantityType(.runningPower)]
        store.requestAuthorization(toShare: share, read: read) { ok, error in
            DiagnosticsLog.shared.record("health", "authorization ok=\(ok) \(error?.localizedDescription ?? "")")
            if let error { DispatchQueue.main.async { self.message = error.localizedDescription } }
        }
        if location.authorizationStatus == .notDetermined { location.requestWhenInUseAuthorization() }
    }

    // MARK: - run

    func start() {
        let now = Date()
        var p = plan
        indoor = Self.treadmill
        if indoor { p.treadmill = true }
        coach = RunCoach(plan: p, startedAt: now, lagS: Self.sensorDelayS)
        if Self.outAndBack && !indoor { coach?.homeGuide = HomeGuide() }
        home = nil
        startDate = now
        pausedAt = nil
        pausedTotal = 0
        paused = false
        lastHrAt = nil
        heartRate = nil
        hrSource = nil
        cadenceSpm = nil
        fusion = HrFusion()
        cleaner = HrCleaner()
        speedFilter = SpeedFilter()
        strideModel = StrideStore.load()
        appleSpeed = nil
        cadence = nil
        power = nil
        rrBuffer = []
        lastDfaT = 0
        distanceM = 0
        altitudeM = nil
        demoT = 0
        fixes = 0
        distance = 0
        paceMps = nil
        gradePct = nil
        rep = 0
        reps = p.reps
        phase = coach!.phase
        plannedReps = p.reps
        display = nil
        lastSession = nil
        message = nil
        banner = p.warmupMin > 0 ? "Walk \(RunPlan.minutesText(p.warmupMin)) min to warm up" : nil
        DiagnosticsLog.shared.record("run", "start \(p.summary)\(AppInfo.isDemo ? " (demo)" : "")")

        if !AppInfo.isDemo {
            let config = HKWorkoutConfiguration()
            config.activityType = .running
            config.locationType = indoor ? .indoor : .outdoor
            do {
                let s = try HKWorkoutSession(healthStore: store, configuration: config)
                let b = s.associatedWorkoutBuilder()
                let source = HKLiveWorkoutDataSource(healthStore: store, workoutConfiguration: config)
                for type in [HKQuantityType(.runningSpeed), HKQuantityType(.runningPower)] {
                    source.enableCollection(for: type, predicate: nil)
                }
                b.dataSource = source
                s.delegate = self
                b.delegate = self
                session = s
                builder = b
                routeBuilder = indoor ? nil : HKWorkoutRouteBuilder(healthStore: store, device: nil)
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
            startSensors()
        }
        running = true
        WKInterfaceDevice.current().play(.start)
        if p.warmupMin > 0 { Voice.shared.say("Walk \(RunPlan.minutesText(p.warmupMin)) minutes to warm up.") }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
    }

    private func startSensors() {
        guard !AppInfo.isDemo else { return }
        if CMAltimeter.isRelativeAltitudeAvailable() {
            altimeter.startRelativeAltitudeUpdates(to: .main) { [weak self] data, error in
                if let data { self?.altitudeM = data.relativeAltitude.doubleValue }
                if let error { DiagnosticsLog.shared.record("altimeter", error.localizedDescription) }
            }
            DiagnosticsLog.shared.record("altimeter", "started")
        } else {
            DiagnosticsLog.shared.record("altimeter", "not available")
        }
        location.desiredAccuracy = Self.batterySaver ? kCLLocationAccuracyNearestTenMeters : kCLLocationAccuracyBest
        location.distanceFilter = Self.batterySaver ? 10 : kCLDistanceFilterNone
        if !indoor { location.startUpdatingLocation() }
        DiagnosticsLog.shared.record("gps", "started, authorization \(location.authorizationStatus.rawValue)")
        if CMPedometer.isCadenceAvailable() {
            pedometer.startUpdates(from: Date()) { [weak self] data, _ in
                guard let c = data?.currentCadence?.doubleValue, c > 0 else { return }
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.cadence = (c * 60, Date())
                    self.fusion.cadence(c * 60, at: self.activeT())
                }
            }
        }
        let band = HeartBand.shared
        band.onReading = { [weak self] bpm, rr in
            guard let self, self.running, !self.paused else { return }
            let t = self.activeT()
            self.fusion.band(bpm, at: t)
            for ms in rr { self.rrBuffer.append((t, ms)) }
            self.rrBuffer.removeAll { t - $0.t > 150 }
        }
        band.connect()
        if band.rememberedId != nil { DiagnosticsLog.shared.record("band", "asking for \(band.rememberedName ?? "the band")") }
    }

    private func stopSensors() {
        altimeter.stopRelativeAltitudeUpdates()
        location.stopUpdatingLocation()
        pedometer.stopUpdates()
        HeartBand.shared.onReading = nil
        HeartBand.shared.disconnect()
    }

    /// Seconds of running time: wall time minus pauses.
    private func activeT(_ now: Date = Date()) -> Double {
        guard let startDate else { return 0 }
        let pausedNow = pausedAt.map { now.timeIntervalSince($0) } ?? 0
        return now.timeIntervalSince(startDate) - pausedTotal - pausedNow
    }

    func skipWarmup() {
        guard let coach, coach.skipWarmup() else { return }
        DiagnosticsLog.shared.record("run", "warm-up skipped")
        tick()
    }

    func togglePause() {
        guard running else { return }
        if paused {
            if let at = pausedAt { pausedTotal += Date().timeIntervalSince(at) }
            pausedAt = nil
            paused = false
            session?.resume()
            coach?.recorder.gps.breakSegment()          // where you walked while paused is not distance
            coach?.note(activeT(), "resumed")
            banner = "Resumed"
            WKInterfaceDevice.current().play(.start)
        } else {
            pausedAt = Date()
            paused = true
            session?.pause()
            coach?.note(activeT(), "paused")
            banner = "Paused"
            WKInterfaceDevice.current().play(.stop)
        }
        refreshDisplay()
        DiagnosticsLog.shared.record("run", paused ? "paused" : "resumed")
    }

    func end() {
        timer?.invalidate()
        timer = nil
        if paused, let at = pausedAt { pausedTotal += Date().timeIntervalSince(at) }
        guard let coach else { running = false; return }
        let now = Date()
        let t = AppInfo.isDemo ? demoT : activeT(now)
        coach.recorder.hrBandPct = fusion.bandPct
        coach.recorder.hrGoodPct = cleaner.goodPct
        if distanceM > 0 { coach.recorder.independentDistanceM = distanceM }   // Apple's own (GPS + motion)
        if let pct = fusion.bandPct { coach.note(t, "heart rate from the armband \(pct)% of the time, the wrist the rest") }
        if let g = cleaner.goodPct {
            coach.note(t, "heart-rate quality \(g)% good; \(cleaner.spikes) spike\(cleaner.spikes == 1 ? "" : "s") held"
                       + (cleaner.locks > 0 ? ", cadence lock \(cleaner.locks)× (\(Int(cleaner.lockS)) s held)" : ""))
        }
        if let r = strideModel.runM { coach.note(t, String(format: "stride %.2f m running", r) + (strideModel.walkM.map { String(format: ", %.2f m walking", $0) } ?? "")) }
        StrideStore.save(strideModel)
        let result = coach.finish(t: t)
        self.coach = nil
        if !AppInfo.isDemo {
            var end: [String: Any] = ["kind": "live-end", "distanceM": distanceM]
            if let c = lastCoordinate { end["lat"] = c.latitude; end["lon"] = c.longitude }
            Connectivity.shared.sendLive(end)
        }
        stopSensors()
        session?.end()
        let route = routeBuilder
        builder?.endCollection(withEnd: now) { [weak self] _, _ in
            self?.builder?.finishWorkout { workout, error in
                DiagnosticsLog.shared.record("health", "workout saved=\(workout != nil) \(error?.localizedDescription ?? "")")
                if let workout, let route {
                    route.finishRoute(with: workout, metadata: nil) { _, error in
                        DiagnosticsLog.shared.record("gps", "route saved \(error?.localizedDescription ?? "ok")")
                    }
                }
            }
        }
        running = false
        paused = false
        banner = nil
        WKInterfaceDevice.current().play(.stop)
        do {
            let url = try Sessions.store.save(result)
            Outbox.add(url.lastPathComponent)
            DiagnosticsLog.shared.record("run", "saved \(url.lastPathComponent): \(result.stats.hrBlocks?.runBlocks ?? 0) blocks, "
                                                + "\(result.stats.distanceM) m, hr \(result.stats.hrCoveragePct)%, "
                                                + "grade \(result.stats.gradeKnownPct ?? 0)%, route \(result.route.count) pts")
        } catch {
            DiagnosticsLog.shared.record("run", "could not save the session: \(error.localizedDescription)")
            message = "The run could not be saved: \(error.localizedDescription)"
        }
        lastSession = result
    }

    /// The athlete's rating, then off to the iPhone.
    func finishRating(_ effort: Effort?) {
        guard var s = lastSession else { return }
        s.effort = effort
        do {
            let url = try Sessions.store.save(s)
            if !AppInfo.isDemo {
                Connectivity.shared.sendSession(at: url)
                Connectivity.shared.sendLog()
            }
            Outbox.remove(url.lastPathComponent)
            DiagnosticsLog.shared.record("run", "rated rpe=\(effort?.rpe.map(String.init) ?? "-") talk=\(effort?.talk?.rawValue ?? "-"); sent")
        } catch {
            DiagnosticsLog.shared.record("run", "could not save the rating: \(error.localizedDescription)")
        }
        lastSession = nil
    }

    private func tick() {
        guard let coach else { return }
        if paused { return }
        let t: Double
        var hr: Double?
        var hrQuality: Double?
        var speed: Double?
        if AppInfo.isDemo {
            demoT += 1
            t = demoT
            hr = demoHeartRate(coach)
            hrQuality = 1
            heartRate = hr
            hrSource = .band
            distanceM += coach.phase == .run ? 2.2 : 1.5
            altitudeM = 4 + 3 * sin(distanceM / 150)
            speed = coach.phase == .run ? 2.2 : 1.5
        } else {
            t = activeT()
            let spmNow = cadence.flatMap { Date().timeIntervalSince($0.at) <= 10 ? $0.spm : nil }
            let (reading, note) = fusion.read(at: t)
            let (clean, cleanNote) = cleaner.step(t: t, reading: reading, cadence: spmNow)
            hr = clean?.bpm
            hrQuality = clean?.quality
            heartRate = clean?.bpm
            if let cleanNote {
                coach.note(t, cleanNote)
                DiagnosticsLog.shared.record("hr", cleanNote)
            }
            if let reading {
                if hrSource != reading.source {
                    if hrSource != nil { coach.note(t, "heart rate now from the \(reading.source == .band ? "armband" : "wrist")") }
                    DiagnosticsLog.shared.record("hr", "source \(reading.source.rawValue)")
                }
                hrSource = reading.source
                lastHrAt = Date()
            }
            if let note {
                coach.note(t, note)
                DiagnosticsLog.shared.record("hr", note)
            }
            feedGpsFilter(coach, t: t, spm: spmNow)
            speed = speedFilter.value(at: t, fallback: coach.recorder.currentSpeed())
        }
        let now = Date()
        let spm = cadence.flatMap { now.timeIntervalSince($0.at) <= 10 ? $0.spm : nil }
        let watts = power.flatMap { now.timeIntervalSince($0.at) <= 10 ? $0.w : nil }
        cadenceSpm = spm
        // Every 30 s with a chest strap: DFA-α1 over the last two minutes of beats.
        if t - lastDfaT >= 30, let h = hr {
            lastDfaT = t
            let window = rrBuffer.filter { t - $0.t <= 120 }.map(\.ms)
            if window.count >= 100, let a = Dfa.alpha1(window) {
                coach.dfa(t: t, hr: h, alpha1: a, artifactPct: Dfa.artifactPct(window), optical: HeartBand.shared.isOptical)
            }
        }
        elapsed = t
        for cue in coach.tick(t: t, hr: hr, distanceM: distanceM, altitudeM: altitudeM,
                              speedMps: speed, cadence: spm, powerW: watts, hrQuality: hrQuality) { play(cue) }
        phase = coach.phase
        rep = coach.rep
        phaseElapsed = coach.phaseElapsed
        distance = distanceM
        paceMps = speed
        home = coach.home
        noSensor = coach.noSensor
        gradePct = coach.currentGrade.map { Int(($0 * 100).rounded()) }
        refreshDisplay()
        pushLive(coach, force: coach.phase != lastLivePhase)
    }

    /// The GPS filter between fixes: stopped (no steps, Apple says still) holds it in place; under trees
    /// the learned stride carries the pace; on good GPS the stride keeps learning. Its speed feeds the face.
    private func feedGpsFilter(_ coach: RunCoach, t: Double, spm: Double?) {
        let gps = coach.recorder.gps
        if let c = spm, let sv = strideModel.speed(cadence: c) { speedFilter.stride(sv, at: t) }
        guard !indoor, gps.hasState else { return }
        let fixAge = gps.lastFixT.map { t - $0 } ?? .infinity
        let apple = appleSpeed.flatMap { t - $0.at <= 6 ? $0.v : nil }
        if (spm ?? 0) < 20, let a = apple, a < 0.3, (gps.speed ?? 0) < 1 {
            gps.still(at: t)
        } else if fixAge > 3, let c = spm, let sv = strideModel.speed(cadence: c) {
            gps.speedHint(sv, sigma: SpeedFilter.strideSigma, at: t)
        }
        if let v = gps.speed, let sg = gps.speedSigma {
            if fixAge <= 3 { speedFilter.kalman(v, sigma: sg, at: t) }
            if fixAge <= 2, sg < 0.2, let c = spm { strideModel.learn(speed: v, cadence: c) }
        }
    }

    private var lastLiveAt = Date.distantPast
    private var lastLivePhase: BlockPhase?
    private var lastCoordinate: CLLocationCoordinate2D?

    /// The run's state for the iPhone's lock screen (Live Activity): every 5 s, and at once on a change of phase.
    private func pushLive(_ coach: RunCoach, force: Bool) {
        guard !AppInfo.isDemo, force || Date().timeIntervalSince(lastLiveAt) >= 5 else { return }
        lastLiveAt = Date(); lastLivePhase = coach.phase
        let p = coach.plan
        let target: Double? = coach.phase == .run ? p.runMin * 60 : coach.phase == .walk ? p.walkMin * 60 : coach.phase == .warmup ? p.warmupMin * 60 : nil
        var m: [String: Any] = [
            "kind": "live", "phase": paused ? "paused" : coach.phase.rawValue, "rep": coach.rep, "reps": p.reps,
            "distanceM": distanceM, "ceiling": Int(p.ceilingBpm), "floor": Int(p.floorBpm),
        ]
        if let target, !paused { m["blockEnds"] = Date().addingTimeInterval(max(0, target - coach.phaseElapsed)).timeIntervalSince1970 }
        if let hr = heartRate { m["hr"] = Int(hr) }
        if let c = lastCoordinate { m["lat"] = c.latitude; m["lon"] = c.longitude }
        Connectivity.shared.sendLive(m)
    }

    func refreshDisplay() {
        guard let coach else { return }
        let fresh = lastHrAt.map { Date().timeIntervalSince($0) <= Self.freshS } ?? AppInfo.isDemo
        display = RunDisplay.make(phase: coach.phase, rep: coach.rep, phaseElapsed: coach.phaseElapsed,
                                  hr: fresh ? heartRate : nil, plan: coach.plan, paused: paused)
    }

    /// Strong, unmistakable taps: the notification haptic (the watch's strongest), repeated with a
    /// gap the wrist can count, so a run or walk change is felt mid-stride without looking.
    static func buzz(_ times: Int, _ type: WKHapticType = .notification) {
        for i in 0..<times {
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(i) * 0.6) { WKInterfaceDevice.current().play(type) }
        }
    }

    private func play(_ cue: Cue) {
        let device = WKInterfaceDevice.current()
        switch cue {
        case let .run(rep, of, extra):
            banner = extra ? "Run — extra block \(rep - of)" : "Run — block \(rep) of \(of)"
            Self.buzz(2)
        case let .walk(reason):
            banner = reason == "ceiling" ? "Walk — heart rate at the ceiling" : "Walk"
            Self.buzz(2)
        case .cooldown:
            banner = "Blocks done — walk to cool down, then End"
            Self.buzz(3)
        case let .turnAround(soon):
            banner = soon ? "Turn around in about 2 minutes" : "Turn around — head home"
            if soon { Self.buzz(1) } else { Self.buzz(3) }
        case let .easeOff(hr):
            banner = "Ease off — \(hr)"
            device.play(.directionDown)
        case let .easeOffPower(watts, target):
            banner = "Ease off — \(watts) W, aim under \(target)"
            device.play(.directionDown)
        case .hrLost:
            banner = "No heart rate — blocks on the clock"
            device.play(.failure)
        case .hrBack:
            banner = "Heart rate back"
            device.play(.click)
        case .uphill:
            banner = "Uphill — shorter steps"
            device.play(.directionUp)
        case .downhill:
            banner = "Downhill — short, quick steps"
            device.play(.directionDown)
        case let .fuel(n, grams):
            banner = "Fuel — gel \(n)" + (grams.map { " (\($0) g)" } ?? "")
            Self.buzz(2, .success)
        case .noSensor:
            banner = "No heart rate — by time and feel"
            device.play(.retry)
        case .talkCheck:
            banner = "Talk check — say a sentence"
            device.play(.click)
        }
        Voice.shared.say(cue.spoken)
        DiagnosticsLog.shared.record("cue", cue.spoken)
    }

    /// The simulator has no heart: a plausible one for screenshots.
    private func demoHeartRate(_ coach: RunCoach) -> Double {
        switch coach.phase {
        case .run: return min(158, 132 + coach.phaseElapsed / 8)
        default: return max(118, (heartRate ?? 120) - 0.5)
        }
    }

    /// Demo mode: start, skip the warm-up and run 90 s of block 1, so the screenshot shows a run.
    /// CI screenshots: `--watch=<screen>` puts the demo where that screenshot needs it
    /// (start, warmup, run, walk, turn, home, cooldown, controls, rating).
    static var demoScreen: String {
        ProcessInfo.processInfo.arguments.first { $0.hasPrefix("--watch=") }.map { String($0.dropFirst(8)) } ?? "run"
    }

    func startDemoRun() {
        Voice.shared.enabled = false
        let screen = Self.demoScreen
        guard screen != "start" else { return }
        start()
        if screen == "warmup" { for _ in 0..<40 { tick() }; return }
        skipWarmup()
        func until(_ done: () -> Bool) { var n = 0; while !done() && n < 8000 { tick(); n += 1 } }
        switch screen {
        case "walk": until { phase == .walk }; for _ in 0..<25 { tick() }
        case "turn": until { (home?.turnInS ?? .infinity) < 100 }
        case "home": until { home != nil && home?.turnInS == nil }; for _ in 0..<60 { tick() }
        case "cooldown": until { phase == .cooldown }; for _ in 0..<20 { tick() }
        case "rating": for _ in 0..<600 { tick() }; end()
        default: for _ in 0..<90 { tick() }
        }
    }

    /// Runs not yet handed to the iPhone (the watch was closed before the rating): send them now.
    func flushOutbox() {
        guard !AppInfo.isDemo else { return }
        for name in Outbox.names {
            let url = Sessions.store.directory.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: url.path) { Connectivity.shared.sendSession(at: url) }
            Outbox.remove(name)
        }
    }
}

/// File names of finished runs not yet sent (UserDefaults).
enum Outbox {
    private static let key = "pacecoach.outbox"
    static var names: [String] { UserDefaults.standard.stringArray(forKey: key) ?? [] }
    static func add(_ n: String) { UserDefaults.standard.set(Array(Set(names + [n])), forKey: key) }
    static func remove(_ n: String) { UserDefaults.standard.set(names.filter { $0 != n }, forKey: key) }
}

extension WorkoutManager: CLLocationManagerDelegate {
    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        // Everything to ±65 m goes to the GPS filter, weighed by its own accuracy; the route builder for
        // Health gets the ±50 m ones.
        let usable = locations.filter { $0.horizontalAccuracy >= 0 && $0.horizontalAccuracy <= GpsKalman.maxAccuracyM }
        let good = usable.filter { $0.horizontalAccuracy <= 50 }
        guard !usable.isEmpty else { return }
        if let last = good.last, last.speed >= 0 {
            DispatchQueue.main.async {
                guard self.running, !self.paused else { return }
                self.speedFilter.gps(last.speed, accuracy: last.speedAccuracy, at: self.activeT())
            }
        }
        if !good.isEmpty {
            routeBuilder?.insertRouteData(good) { _, error in
                if let error { DiagnosticsLog.shared.record("gps", "route insert: \(error.localizedDescription)") }
            }
        }
        DispatchQueue.main.async {
            guard let coach = self.coach, !self.paused, let last = usable.last else { return }
            // Every fix at its own time, with its Doppler speed and course, into the GPS filter.
            self.lastCoordinate = last.coordinate
            let now = Date(), t = self.activeT()
            for f in usable {
                coach.location(GpsFix(t: t - max(0, now.timeIntervalSince(f.timestamp)), lat: f.coordinate.latitude,
                                      lon: f.coordinate.longitude, accuracyM: f.horizontalAccuracy,
                                      speed: f.speed, speedAccuracy: f.speedAccuracy,
                                      course: f.course, courseAccuracy: f.courseAccuracy))
            }
            self.fixes += 1
            if self.fixes == 1 { DiagnosticsLog.shared.record("gps", "first fix ±\(Int(last.horizontalAccuracy)) m") }
        }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        DiagnosticsLog.shared.record("gps", "error: \(error.localizedDescription)")
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        DiagnosticsLog.shared.record("gps", "authorization \(manager.authorizationStatus.rawValue)")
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
        let speedType = HKQuantityType(.runningSpeed)
        let powerType = HKQuantityType(.runningPower)
        var bpm: Double?
        var metres: Double?
        var mps: Double?
        var watts: Double?
        if collectedTypes.contains(speedType), let q = workoutBuilder.statistics(for: speedType)?.mostRecentQuantity() {
            mps = q.doubleValue(for: HKUnit.meter().unitDivided(by: .second()))
        }
        if collectedTypes.contains(powerType), let q = workoutBuilder.statistics(for: powerType)?.mostRecentQuantity() {
            watts = q.doubleValue(for: .watt())
        }
        if collectedTypes.contains(hrType), let q = workoutBuilder.statistics(for: hrType)?.mostRecentQuantity() {
            bpm = q.doubleValue(for: HKUnit.count().unitDivided(by: .minute()))
        }
        if collectedTypes.contains(distType), let q = workoutBuilder.statistics(for: distType)?.sumQuantity() {
            metres = q.doubleValue(for: .meter())
        }
        DispatchQueue.main.async {
            guard self.running else { return }
            let t = self.activeT()
            if let bpm { self.fusion.wrist(bpm, at: t) }
            if let metres { self.distanceM = metres }
            if let mps { self.speedFilter.apple(mps, at: t); self.appleSpeed = (mps, t) }
            if let watts { self.power = (watts, Date()) }
        }
    }
}
