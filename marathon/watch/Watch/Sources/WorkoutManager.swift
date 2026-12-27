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
    /// The barometer counts from where it was started: after a recovery, from the last height known.
    private var altitudeBase: Double?
    private var demoT: Double = 0
    private var fixes = 0
    /// Distance from workout sessions before the current one (another app can end ours mid-run).
    private var distanceBase: Double = 0
    /// watchOS ended our workout session while the run was on: start another as soon as it lets us.
    private var sessionLost = false
    private var ending = false
    private var lastTickWall: Date?

    /// The run as it happens, so a closed or killed app picks it up again (CoachCore.RunJournal).
    static let journalURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("run.journal")

    private static let recoverTriesKey = "zonetwo.recoverTries"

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

    /// The run's own plan while one is on (a new one from the iPhone is for the next run), else today's.
    var plan: RunPlan { coach?.plan ?? Connectivity.shared.plan }

    override init() {
        super.init()
        WKInterfaceDevice.current().isBatteryMonitoringEnabled = true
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
        // A run that was cut off comes first: carry on with it rather than start over.
        if !AppInfo.isDemo, recoverIfNeeded() { return }
        let now = Date()
        var p = plan
        indoor = Self.treadmill
        if indoor { p.treadmill = true }
        coach = RunCoach(plan: p, startedAt: now, lagS: Self.sensorDelayS)
        if Self.outAndBack && !indoor { coach?.homeGuide = HomeGuide() }
        home = nil
        resetSensors()
        startDate = now
        pausedAt = nil
        pausedTotal = 0
        paused = false
        distanceM = 0
        distanceBase = 0
        demoT = 0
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
            if let problem = beginWorkout(at: now) {
                message = "Could not start the workout: \(problem)"
                coach = nil
                return
            }
            startSensors()
            do {
                coach?.journal = try RunJournal(url: Self.journalURL, header: JournalHeader(
                    startedAt: now, plan: p, lagS: Self.sensorDelayS, outAndBack: Self.outAndBack && !indoor, indoor: indoor))
            } catch { DiagnosticsLog.shared.record("run", "no journal: \(error.localizedDescription)") }
        }
        running = true
        WKInterfaceDevice.current().play(.start)
        if p.warmupMin > 0 { say("Walk \(RunPlan.minutesText(p.warmupMin)) minutes to warm up.", chime: .walk) }
        startTimer()
    }

    private func startTimer() {
        timer?.invalidate()
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
        // .common: keeps the coach ticking while a finger is on the screen.
        RunLoop.main.add(t, forMode: .common)
        timer = t
        lastTickWall = nil
    }

    private func resetSensors() {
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
        altitudeM = nil
        altitudeBase = nil
        fixes = 0
        ending = false
        sessionLost = false
        lastLivePhase = nil
        lastLiveAt = .distantPast
    }

    // MARK: - the workout session (what keeps this app on the screen and running)

    /// Start a HealthKit workout session. The problem, if there is one.
    private func beginWorkout(at date: Date) -> String? {
        let config = HKWorkoutConfiguration()
        config.activityType = .running
        config.locationType = indoor ? .indoor : .outdoor
        do {
            let s = try HKWorkoutSession(healthStore: store, configuration: config)
            adopt(s)
            routeBuilder = indoor ? nil : HKWorkoutRouteBuilder(healthStore: store, device: nil)
            s.startActivity(with: date)
            builder?.beginCollection(withStart: date) { ok, error in
                DiagnosticsLog.shared.record("health", "collection ok=\(ok) \(error?.localizedDescription ?? "")")
            }
            return nil
        } catch {
            DiagnosticsLog.shared.record("health", "workout failed to start: \(error.localizedDescription)")
            return error.localizedDescription
        }
    }

    /// Take a session (new, or handed back after a crash) with its builder, data source and delegates.
    private func adopt(_ s: HKWorkoutSession) {
        let b = s.associatedWorkoutBuilder()
        let source = HKLiveWorkoutDataSource(healthStore: store, workoutConfiguration: s.workoutConfiguration)
        for type in [HKQuantityType(.runningSpeed), HKQuantityType(.runningPower)] {
            source.enableCollection(for: type, predicate: nil)
        }
        b.dataSource = source
        s.delegate = self
        b.delegate = self
        session = s
        builder = b
    }

    /// watchOS ended our session mid-run (another workout app started one, or an error): without a
    /// session this app loses the screen and is put to sleep, so save that piece and start another.
    private func workoutSessionEnded(_ why: String) {
        guard running, !ending, !sessionLost else { return }
        sessionLost = true
        DiagnosticsLog.shared.record("health", "SESSION LOST mid-run: \(why)")
        coach?.note(activeT(), "watchOS ended the workout session (\(why)); starting another")
        closeWorkout(builder, routeBuilder, at: Date())
        distanceBase = distanceM
        // In front: carry on at once. Behind another app: starting ours would end theirs, and watchOS
        // refuses it anyway, so say so now and restore when the runner comes back here.
        if sceneName == "active" {
            restoreSession()
        } else {
            Self.buzz(3, .failure)
            say("Another app stopped this run. Open Zone Two to carry on.", chime: .warn)
        }
    }

    /// Try again now, and every time the app comes to the front, until there is a session.
    func restoreSession() {
        guard running, sessionLost else { return }
        if beginWorkout(at: Date()) == nil {
            sessionLost = false
            if paused { session?.pause() }
            banner = "Workout session restored"
            DiagnosticsLog.shared.record("health", "session restored")
        }
    }

    private func closeWorkout(_ b: HKLiveWorkoutBuilder?, _ route: HKWorkoutRouteBuilder?, at end: Date) {
        b?.endCollection(withEnd: end) { _, _ in
            b?.finishWorkout { workout, error in
                DiagnosticsLog.shared.record("health", "workout saved=\(workout != nil) \(error?.localizedDescription ?? "")")
                if let workout, let route {
                    route.finishRoute(with: workout, metadata: nil) { _, error in
                        DiagnosticsLog.shared.record("gps", "route saved \(error?.localizedDescription ?? "ok")")
                    }
                }
            }
        }
    }

    // MARK: - picking a run up again

    /// The app was closed or killed during a run: feed its journal back to a coach and carry on (or,
    /// long after, save what there was). True when a run is on afterwards.
    @discardableResult
    func recoverIfNeeded() -> Bool {
        guard !AppInfo.isDemo, !running else { return running }
        guard FileManager.default.fileExists(atPath: Self.journalURL.path) else { return false }
        // A journal that brings the app down with it must not do so at every launch: two tries, then aside.
        let tries = UserDefaults.standard.integer(forKey: Self.recoverTriesKey)
        guard tries < 2 else {
            DiagnosticsLog.shared.record("run", "RECOVERY given up after \(tries) tries; journal set aside")
            let aside = Self.journalURL.appendingPathExtension("bad")
            try? FileManager.default.removeItem(at: aside)
            try? FileManager.default.moveItem(at: Self.journalURL, to: aside)
            UserDefaults.standard.set(0, forKey: Self.recoverTriesKey)
            return false
        }
        UserDefaults.standard.set(tries + 1, forKey: Self.recoverTriesKey)
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { UserDefaults.standard.set(0, forKey: Self.recoverTriesKey) }
        guard let r = RunJournal.recover(Self.journalURL) else {
            DiagnosticsLog.shared.record("run", "journal unreadable, dropped")
            try? FileManager.default.removeItem(at: Self.journalURL)
            return false
        }
        let away = Int(Date().timeIntervalSince(r.lastSeen))
        let verdict = RunJournal.verdict(r)
        DiagnosticsLog.shared.record("run", "RECOVERY: run from \(r.startedAt), last heard \(away) s ago at \(AppInfo.fmtClock(r.lastT)): \(verdict)")
        switch verdict {
        case .discard:
            try? FileManager.default.removeItem(at: Self.journalURL)
            endOrphanSession()
            return false
        case .salvage:
            r.coach.note(r.lastT, "the app stopped here; saved from its journal")
            if r.distanceM > 0 { r.coach.recorder.independentDistanceM = r.distanceM }
            save(r.coach.finish(t: r.lastT))
            try? FileManager.default.removeItem(at: Self.journalURL)
            endOrphanSession()
            return false
        case .resume:
            break
        }
        resetSensors()
        let c = r.coach
        coach = c
        indoor = r.header.indoor
        startDate = r.startedAt
        pausedTotal = r.pausedS
        pausedAt = r.pausedAt
        paused = r.pausedAt != nil
        distanceM = r.distanceM
        distanceBase = r.distanceM
        altitudeBase = r.altitudeM
        distance = r.distanceM
        phase = c.phase; rep = c.rep; reps = c.plan.reps; plannedReps = c.plan.reps; phaseElapsed = c.phaseElapsed
        home = c.home; noSensor = c.noSensor; elapsed = r.lastT
        lastSession = nil; message = nil
        c.journal = try? RunJournal(continuing: Self.journalURL)
        c.note(activeT(), "the app restarted; \(away) s missed")
        banner = "Picked your run back up"
        running = true
        refreshDisplay()
        startSensors()
        startTimer()
        WKInterfaceDevice.current().play(.retry)
        store.recoverActiveWorkoutSession { [weak self] s, error in
            DispatchQueue.main.async {
                guard let self, self.running else { return }
                if let s, s.state == .running || s.state == .paused {
                    // Its builder still counts the whole run's distance.
                    self.adopt(s)
                    self.distanceBase = 0
                    self.routeBuilder = self.indoor ? nil : HKWorkoutRouteBuilder(healthStore: self.store, device: nil)
                    DiagnosticsLog.shared.record("health", "session recovered")
                } else {
                    DiagnosticsLog.shared.record("health", "no session to recover (\(error?.localizedDescription ?? "none")); starting another")
                    self.sessionLost = true
                    self.restoreSession()
                }
            }
        }
        return true
    }

    /// After a crash watchOS may still hold a workout session nobody is running: end it.
    private func endOrphanSession() {
        store.recoverActiveWorkoutSession { s, _ in s?.end() }
    }

    private func startSensors() {
        guard !AppInfo.isDemo else { return }
        if CMAltimeter.isRelativeAltitudeAvailable() {
            altimeter.startRelativeAltitudeUpdates(to: .main) { [weak self] data, error in
                if let self, let data { self.altitudeM = (self.altitudeBase ?? 0) + data.relativeAltitude.doubleValue }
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
            coach?.resumed()          // where you walked while paused is not distance
            coach?.note(activeT(), "resumed")
            banner = "Resumed"
            WKInterfaceDevice.current().play(.start)
        } else {
            pausedAt = Date()
            paused = true
            session?.pause()
            coach?.paused()
            coach?.note(activeT(), "paused")
            banner = "Paused"
            WKInterfaceDevice.current().play(.stop)
        }
        refreshDisplay()
        if let coach { pushLive(coach, force: true) }
        DiagnosticsLog.shared.record("run", paused ? "paused" : "resumed")
    }

    func end() {
        ending = true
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
        let journal = coach.journal
        self.coach = nil
        if !AppInfo.isDemo {
            var end: [String: Any] = ["kind": "live-end", "distanceM": distanceM, "t": t]
            if let s = startDate { end["started"] = s.timeIntervalSince1970 }
            if let c = lastCoordinate { end["lat"] = c.latitude; end["lon"] = c.longitude }
            Connectivity.shared.sendLive(end)
        }
        stopSensors()
        session?.end()
        closeWorkout(builder, routeBuilder, at: now)
        session = nil; builder = nil; routeBuilder = nil
        running = false
        paused = false
        banner = nil
        WKInterfaceDevice.current().play(.stop)
        if save(result) { journal?.close() }
        if !AppInfo.isDemo { Connectivity.shared.sendLog() }
    }

    /// Store the finished run and ask for the rating. The journal is kept until this has worked.
    @discardableResult
    private func save(_ result: CompactSession) -> Bool {
        var ok = true
        do {
            let url = try Sessions.store.save(result)
            Outbox.add(url.lastPathComponent)
            DiagnosticsLog.shared.record("run", "saved \(url.lastPathComponent): \(result.stats.hrBlocks?.runBlocks ?? 0) blocks, "
                                                + "\(result.stats.distanceM) m, hr \(result.stats.hrCoveragePct)%, "
                                                + "grade \(result.stats.gradeKnownPct ?? 0)%, route \(result.route.count) pts")
        } catch {
            DiagnosticsLog.shared.record("run", "could not save the session: \(error.localizedDescription)")
            message = "The run could not be saved: \(error.localizedDescription)"
            ok = false
        }
        lastSession = result
        return ok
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
        // Ticks that stopped mean watchOS put the app to sleep: the log then says when and for how long.
        let wall = Date()
        if !AppInfo.isDemo, let last = lastTickWall, wall.timeIntervalSince(last) > 5 {
            let gap = Int(wall.timeIntervalSince(last))
            DiagnosticsLog.shared.record("run", "ASLEEP \(gap) s (session \(session?.state.rawValue ?? -1), screen \(sceneName))")
            coach.note(activeT(), "watchOS held the app for \(gap) s")
        }
        lastTickWall = wall
        if paused {
            pushLive(coach, force: false)
            return
        }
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
            coach.gpsStill(at: t)
        } else if fixAge > 3, let c = spm, let sv = strideModel.speed(cadence: c) {
            coach.gpsHint(sv, sigma: SpeedFilter.strideSigma, at: t)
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
        guard let startDate else { return }
        let p = coach.plan
        var m = LiveSnapshot(startedAt: startDate.timeIntervalSince1970, sentAt: Date().timeIntervalSince1970,
                             t: activeT(), phase: coach.phase)
        m.paused = paused
        m.rep = coach.rep; m.reps = p.reps; m.phaseElapsed = coach.phaseElapsed
        m.phaseTargetS = coach.phase == .run ? p.runMin * 60 : coach.phase == .walk ? p.walkMin * 60 : coach.phase == .warmup ? p.warmupMin * 60 : nil
        m.hr = heartRate.map { Int($0) }; m.fromBand = hrSource == .band; m.noSensor = coach.noSensor
        m.distanceM = distanceM; m.paceMps = paceMps
        m.cadence = cadenceSpm.map { Int($0.rounded()) }
        m.powerW = power.flatMap { Date().timeIntervalSince($0.at) <= 10 ? Int($0.w.rounded()) : nil }
        m.ascentM = coach.grade.ascentM
        m.ceiling = Int(p.ceilingBpm); m.floor = Int(p.floorBpm)
        m.remainingS = coach.remainingS; m.turnInS = coach.home?.turnInS; m.fuelInS = coach.fuelInS
        m.lat = lastCoordinate?.latitude; m.lon = lastCoordinate?.longitude
        let bat = WKInterfaceDevice.current().batteryLevel
        m.battery = bat >= 0 ? Double(bat) : nil
        m.done = coach.blocks.blocks.filter { $0.kind == .run }.map { DoneBlock(seconds: Int($0.durationS), peakHr: $0.peakHr.map { Int($0) }, cut: $0.cut) }
        Connectivity.shared.sendLive(m.dictionary)
    }

    /// The iPhone joined late or was out of range: the trail so far.
    func sendTrail() {
        guard running, let coach, let data = try? JSONEncoder().encode(coach.recorder.liveTrail()) else { return }
        DiagnosticsLog.shared.record("live", "sent the iPhone the run so far (\(data.count / 1024) KB)")
        pushLive(coach, force: true)
        Connectivity.shared.sendLive(["kind": "live-trail", "trail": data])
    }

    /// Pause, resume or skip the warm-up, asked for on the iPhone.
    func phoneAsked(_ what: String) {
        DiagnosticsLog.shared.record("live", "the iPhone asked: \(what)")
        switch what {
        case "trail": sendTrail()
        case "pause": if running && !paused { togglePause() }
        case "resume": if running && paused { togglePause() }
        case "skip": skipWarmup()
        default: break
        }
    }

    // MARK: - on the screen or not

    private(set) var sceneName = "?"

    /// Every time the run leaves the screen or comes back, with the session's state: this is how a real
    /// run shows what took the screen.
    func scene(_ name: String) {
        guard name != sceneName else { return }
        sceneName = name
        if running {
            DiagnosticsLog.shared.record("screen", "\(name) at \(AppInfo.fmtClock(elapsed)) (session \(session?.state.rawValue ?? -1))")
            if name == "background" { coach?.note(activeT(), "the watch showed something else") }
        }
        if name == "active" { restoreSession() }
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
        say(cue.spoken, chime: cue.chime, urgent: cue.urgent)
        DiagnosticsLog.shared.record("cue", cue.spoken)
    }

    /// Say it where the runner is listening: the iPhone when it is along and has the headphones (or was
    /// asked to use its speaker), else this watch. No answer from the phone in 1.5 s: the watch.
    func say(_ text: String, chime: Chime, urgent: Bool = true, force: Bool = false) {
        guard Voice.shared.enabled || force else { return }
        final class Once { var done = false }
        let once = Once()
        let here = {
            guard !once.done else { return }
            once.done = true
            Voice.shared.say(text, chime: chime, urgent: urgent, force: force)
        }
        guard !AppInfo.isDemo, Connectivity.shared.phoneReachable else { here(); return }
        Connectivity.shared.askPhoneToSay(text, chime: chime, urgent: urgent) { spoke in
            DispatchQueue.main.async { if spoke, !once.done { once.done = true } else { here() } }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { here() }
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
        Connectivity.shared.sendLog()          // what happened last time, even when a run never got its rating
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
        DispatchQueue.main.async {
            guard workoutSession === self.session, workoutSession.state == toState, self.running, !self.ending else { return }
            switch toState {
            case .ended, .stopped: self.workoutSessionEnded("state \(toState.rawValue)")
            // The Ultra's side + Action buttons pause the workout from outside the app: follow it.
            case .paused: if !self.paused { self.togglePause() }
            case .running: if self.paused, fromState == .paused { self.togglePause() }
            default: break
            }
        }
    }

    func workoutSession(_ workoutSession: HKWorkoutSession, didFailWithError error: Error) {
        DiagnosticsLog.shared.record("health", "session failed: \(error.localizedDescription)")
        DispatchQueue.main.async {
            guard workoutSession === self.session else { return }
            self.message = error.localizedDescription
            self.workoutSessionEnded(error.localizedDescription)
        }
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
            guard self.running, workoutBuilder === self.builder else { return }
            let t = self.activeT()
            if let bpm { self.fusion.wrist(bpm, at: t) }
            if let metres { self.distanceM = max(self.distanceM, self.distanceBase + metres) }
            if let mps { self.speedFilter.apple(mps, at: t); self.appleSpeed = (mps, t) }
            if let watts { self.power = (watts, Date()) }
        }
    }
}
