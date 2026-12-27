// Run with the iPhone alone, for runners without an Apple Watch. The phone keeps the same coach
// (RunCoach): GPS for distance and route, spoken cues (music ducks, then comes back), and heart rate
// from any Bluetooth heart-rate sensor: a chest strap, an armband, or a Garmin, Coros, Polar, Suunto,
// Whoop or Amazfit watch with heart-rate broadcast on. With no sensor the run is by time and feel
// (RunCoach's no-sensor mode), switched automatically after a minute without a reading.
// It keeps running with the screen locked (background location and audio), and shows on the lock
// screen through the Live Activity.

import AVFoundation
import CoreLocation
import CoreMotion
import SwiftUI
import UIKit
import CoachCore

@MainActor
final class PhoneRun: NSObject, ObservableObject, CLLocationManagerDelegate {
    static let shared = PhoneRun()

    @Published private(set) var running = false
    @Published private(set) var paused = false
    @Published private(set) var phase: BlockPhase = .warmup
    @Published private(set) var rep = 0
    @Published private(set) var phaseElapsed: Double = 0
    @Published private(set) var heartRate: Double?
    @Published private(set) var distanceM: Double = 0
    @Published private(set) var paceMps: Double?
    @Published private(set) var banner: String?
    @Published private(set) var noSensor = false
    @Published private(set) var finished: CompactSession?

    private(set) var plan = RunPlan.standard
    private var coach: RunCoach?
    private var timer: Timer?
    private var t: Double = 0
    private var lastFix: CLLocation?
    private let location = CLLocationManager()
    private let pedometer = CMPedometer()
    private var cadence: Double?
    private var lastLive = Date.distantPast
    // The same signal chain as the watch: heart rate cleaned (spikes held, Kalman blend, a quality per
    // second), every GPS fix into the Kalman filter, pace fused from the filter, Doppler and stride.
    private var fusion = HrFusion()
    private var cleaner = HrCleaner()
    private var speedFilter = SpeedFilter()
    private var strideModel = StrideStore.load()
    private var pedometerM: Double?
    private var lastBandAt: Date?

    override init() {
        super.init()
        location.delegate = self
        location.activityType = .fitness
        location.desiredAccuracy = kCLLocationAccuracyBest
    }

    func prepare() {
        if location.authorizationStatus == .notDetermined { location.requestWhenInUseAuthorization() }
        if HeartBand.shared.rememberedId != nil { HeartBand.shared.connect() }
    }

    func start(_ p: RunPlan, miles: Bool) {
        guard !running else { return }
        plan = p
        let c = RunCoach(plan: p, startedAt: Date(), lagS: 10, device: "iPhone")
        if WorkoutManagerSettings.outAndBack { c.homeGuide = HomeGuide() }
        coach = c
        t = 0; distanceM = 0; lastFix = nil; heartRate = nil; paceMps = nil; finished = nil; noSensor = false
        fusion = HrFusion(); cleaner = HrCleaner(); speedFilter = SpeedFilter(); strideModel = StrideStore.load()
        pedometerM = nil; lastBandAt = nil
        running = true; paused = false
        phase = c.phase; rep = c.rep
        location.allowsBackgroundLocationUpdates = true
        location.pausesLocationUpdatesAutomatically = false
        location.showsBackgroundLocationIndicator = true
        location.startUpdatingLocation()
        if CMPedometer.isCadenceAvailable() {
            pedometer.startUpdates(from: Date()) { [weak self] d, _ in
                let c = d?.currentCadence?.doubleValue, m = d?.distance?.doubleValue
                Task { @MainActor in
                    self?.cadence = c.map { $0 * 60 }
                    if let m { self?.pedometerM = m }
                }
            }
        }
        Voice.shared.say(p.warmupMin > 0 ? "Walk \(RunPlan.minutesText(p.warmupMin)) minutes to warm up." : "Run.")
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in Task { @MainActor in self?.tick() } }
        LiveRun.start(liveState(miles: miles))
        DiagnosticsLog.shared.record("phone-run", "start \(p.summary), sensor \(HeartBand.shared.rememberedName ?? "none")")
    }

    func togglePause() {
        paused.toggle()
        if paused { coach?.paused() } else { coach?.resumed() }
        Voice.shared.say(paused ? "Paused." : "Resumed.")
        coach?.note(t, paused ? "paused" : "resumed")
    }

    func skipWarmup() { coach?.skipWarmup() }

    func end() {
        guard let c = coach else { return }
        stopSensors()
        c.recorder.hrBandPct = fusion.bandPct
        c.recorder.hrGoodPct = cleaner.goodPct
        // The pedometer's distance is the independent check on the GPS line (σ ~4%).
        if let m = pedometerM, m > 0 { c.recorder.independentDistanceM = m; c.recorder.independentSigma = 0.04 }
        StrideStore.save(strideModel)
        let s = c.finish(t: t)
        coach = nil
        running = false
        LiveRun.end()
        LiveTrackSender.shared.update(phase: "done", rep: 0, reps: 0, distanceM: distanceM, hr: nil,
                                      lat: lastFix?.coordinate.latitude, lon: lastFix?.coordinate.longitude, miles: CoachStore.shared.miles)
        _ = try? Sessions.store.save(s)
        finished = s
        DiagnosticsLog.shared.record("phone-run", "saved \(s.startedAt): \(s.stats.distanceM) m, HR coverage \(s.stats.hrCoveragePct)%")
    }

    /// The rating goes on the run, then the coach judges it.
    func rate(_ effort: Effort?) {
        guard var s = finished else { return }
        s.effort = effort
        _ = try? Sessions.store.save(s)
        finished = nil
        CoachStore.shared.reload()
    }

    private func tick() {
        guard let c = coach, !paused else { return }
        t += 1
        let band = HeartBand.shared
        if let at = band.lastAt, at != lastBandAt, let bpm = band.bpm {
            lastBandAt = at
            fusion.band(bpm, at: t - max(0, Date().timeIntervalSince(at)))
        }
        let (clean, note) = cleaner.step(t: t, reading: fusion.read(at: t).reading, cadence: cadence)
        heartRate = clean?.bpm
        if let note { c.note(t, note) }
        // GPS filter between fixes, stride, and the fused pace.
        let gps = c.recorder.gps
        if let cad = cadence, let sv = strideModel.speed(cadence: cad) { speedFilter.stride(sv, at: t) }
        let fixAge = gps.lastFixT.map { t - $0 } ?? .infinity
        if gps.hasState {
            if (cadence ?? 0) < 20, (gps.speed ?? 0) < 0.6 { c.gpsStill(at: t) }
            else if fixAge > 3, let cad = cadence, let sv = strideModel.speed(cadence: cad) { c.gpsHint(sv, sigma: SpeedFilter.strideSigma, at: t) }
            if let v = gps.speed, let sg = gps.speedSigma {
                if fixAge <= 3 { speedFilter.kalman(v, sigma: sg, at: t) }
                if fixAge <= 2, sg < 0.2, let cad = cadence { strideModel.learn(speed: v, cadence: cad) }
            }
            distanceM = max(distanceM, gps.distanceM)
        } else if let m = pedometerM {
            distanceM = max(distanceM, m)
        }
        paceMps = speedFilter.value(at: t, fallback: c.recorder.currentSpeed())
        for cue in c.tick(t: t, hr: heartRate, distanceM: distanceM, speedMps: paceMps, cadence: cadence,
                          hrQuality: clean?.quality) { play(cue) }
        phase = c.phase; rep = c.rep; phaseElapsed = c.phaseElapsed; noSensor = c.noSensor
        if Date().timeIntervalSince(lastLive) >= 5 {
            lastLive = Date()
            let st = liveState(miles: CoachStore.shared.miles)
            LiveRun.update(st)
            LiveTrackSender.shared.update(phase: st.phase, rep: st.rep, reps: st.reps, distanceM: distanceM, hr: st.hr,
                                          lat: lastFix?.coordinate.latitude, lon: lastFix?.coordinate.longitude, miles: st.miles)
        }
    }

    /// A watch run is on too: it does the coaching, this recording is the back-up and stays silent. If the
    /// watch goes quiet for 45 s (battery, out of range) this phone speaks up again.
    var watchLeads: Bool { RunCompanion.shared.run.watchLeads() }

    /// The watch finished the same run: keep one copy, the watch's unless it missed a good part.
    func watchFinished(watchS: Double) {
        guard running else { return }
        if RunDevices.keepPhoneCopy(phoneS: t, watchS: watchS) {
            DiagnosticsLog.shared.record("phone-run", "watch stopped after \(Int(watchS)) s; carrying on here")
            return
        }
        DiagnosticsLog.shared.record("phone-run", "the watch has the whole run; back-up dropped")
        stopSensors()
        coach = nil
        running = false
        LiveRun.end()
    }

    private func stopSensors() {
        timer?.invalidate(); timer = nil
        location.stopUpdatingLocation()
        location.allowsBackgroundLocationUpdates = false
        pedometer.stopUpdates()
    }

    private func play(_ cue: Cue) {
        banner = cue.spoken
        guard !watchLeads else { return }
        Voice.shared.say(cue.spoken, chime: cue.chime, urgent: cue.urgent)
        banner = cue.spoken
        let g = UINotificationFeedbackGenerator()
        switch cue {
        case .run, .walk, .cooldown, .turnAround: g.notificationOccurred(.warning)
        default: g.notificationOccurred(.success)
        }
        LiveRun.update(liveState(miles: CoachStore.shared.miles))
        DiagnosticsLog.shared.record("cue", cue.spoken)
    }

    func liveState(miles: Bool) -> LiveRunAttributes.ContentState {
        let target: Double? = phase == .run ? plan.runMin * 60 : phase == .walk ? plan.walkMin * 60 : phase == .warmup ? plan.warmupMin * 60 : nil
        return .init(phase: paused ? "paused" : phase.rawValue, rep: rep, reps: plan.reps,
                     blockEnds: target.map { Date().addingTimeInterval(max(0, $0 - phaseElapsed)) },
                     hr: heartRate.map { Int($0) }, distanceM: distanceM,
                     ceiling: Int(plan.ceilingBpm), floor: Int(plan.floorBpm), miles: miles)
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        Task { @MainActor in
            guard running, !paused else { return }
            let now = Date()
            for f in locations where f.horizontalAccuracy >= 0 && f.horizontalAccuracy <= GpsKalman.maxAccuracyM {
                lastFix = f
                let ft = t - max(0, now.timeIntervalSince(f.timestamp))
                if f.speed >= 0 { speedFilter.gps(f.speed, accuracy: f.speedAccuracy, at: ft) }
                coach?.location(GpsFix(t: ft, lat: f.coordinate.latitude, lon: f.coordinate.longitude, accuracyM: f.horizontalAccuracy,
                                       speed: f.speed, speedAccuracy: f.speedAccuracy, course: f.course, courseAccuracy: f.courseAccuracy))
            }
        }
    }
}

/// The out-and-back choice is the watch's setting; the phone keeps its own.
enum WorkoutManagerSettings {
    static var outAndBack: Bool {
        get { UserDefaults.standard.object(forKey: "zonetwo.phone.outAndBack") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "zonetwo.phone.outAndBack") }
    }
}

// MARK: - the screens

/// Before the run: the plan, the heart-rate sensor (any Bluetooth one), then Start.
struct PhoneRunView: View {
    @EnvironmentObject var coach: CoachStore
    @ObservedObject var run = PhoneRun.shared
    @ObservedObject var band = HeartBand.shared
    @Environment(\.dismiss) private var dismiss
    @State private var outAndBack = WorkoutManagerSettings.outAndBack
    @State private var rpe = 5
    @State private var talk: TalkAnswer?
    @ObservedObject private var launcher = RunLauncher.shared
    @State private var countdown = 10

    var body: some View {
        ZStack {
            Theme.night.ignoresSafeArea()
            if let s = run.finished { rating(s) } else if run.running { face } else { ready }
        }
        .foregroundStyle(Theme.sand)
        .onAppear { run.prepare() }
        .onChange(of: run.running) { was, on in if was, !on, run.finished == nil { dismiss() } }   // the watch kept this run
        .task(id: launcher.handover) {
            guard launcher.handover != nil, !run.running else { return }
            countdown = 10
            while countdown > 0 {
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled || launcher.handover == nil { return }
                // The watch answered after all: leave it to it.
                if RunCompanion.shared.run.watchLeads() { launcher.clearHandover(); dismiss(); RunCompanion.shared.open = true; return }
                countdown -= 1
            }
            launcher.clearHandover()
            if !run.running { run.start(coach.outgoingPlan, miles: coach.miles) }
        }
    }

    private var ready: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Button { dismiss() } label: { Image(systemName: "xmark") }.buttonStyle(FloatingButton())
                    Spacer()
                }
                Text("Run with your iPhone").font(Theme.display(32, .heavy))
                Text(coach.outgoingPlan.summary).font(.title3.weight(.semibold)).foregroundStyle(Theme.coral)
                if let why = launcher.handover {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(why).font(.subheadline)
                        HStack {
                            Text("Starting in \(countdown) s").font(.headline.monospacedDigit())
                            Spacer()
                            Button("Wait") { launcher.clearHandover() }.buttonStyle(.bordered).tint(Theme.sand)
                        }
                    }
                    .padding(16)
                    .background(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).fill(Theme.coral.opacity(0.18)))
                }
                Text("The phone coaches out loud: keep it in a pocket or armband. Heart rate comes from any Bluetooth sensor: a chest strap, an armband, or a Garmin, Coros, Polar, Suunto, Whoop or Amazfit watch with heart-rate broadcast switched on. No sensor? It runs by time and feel instead.")
                    .font(.subheadline).foregroundStyle(Theme.sand.opacity(0.75))
                sensorCard
                Toggle("Out and back: tell me when to turn", isOn: $outAndBack)
                    .onChange(of: outAndBack) { WorkoutManagerSettings.outAndBack = outAndBack }
                Button {
                    launcher.clearHandover()
                    run.start(coach.outgoingPlan, miles: coach.miles)
                } label: {
                    Text("Start").font(Theme.display(20, .bold)).foregroundStyle(Theme.inkDeep)
                        .frame(maxWidth: .infinity).padding(.vertical, 16).background(Capsule().fill(Theme.sunrise))
                }
                .buttonStyle(.plain)
            }
            .padding(24)
        }
    }

    private var sensorCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: "heart.fill").foregroundStyle(Theme.coral)
                Text(band.rememberedName ?? "No heart-rate sensor").font(.headline)
                Spacer()
                if let b = band.bpm, band.connected { Text("\(Int(b)) bpm").font(.headline.monospacedDigit()).foregroundStyle(Theme.coral) }
            }
            if band.rememberedName != nil { Text(band.state).font(.caption).foregroundStyle(Theme.sand.opacity(0.6)) }
            Button(band.scanning ? "Looking… (start broadcasting on your watch or strap)" : "Find a sensor") {
                band.scanning ? band.stopScan() : band.scan()
            }
            .font(.subheadline.weight(.semibold))
            ForEach(band.found) { f in
                Button { band.choose(f) } label: {
                    HStack { Text(f.name); Spacer(); Text("\(f.rssi) dB").font(.caption).foregroundStyle(Theme.sand.opacity(0.5)) }
                }
            }
            if band.rememberedName != nil { Button("Run without it", role: .destructive) { band.forget() }.font(.caption) }
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).fill(Theme.sand.opacity(0.07)))
    }

    private var face: some View {
        let tone: Color = run.paused ? Theme.caution : run.phase == .run ? Theme.good : run.phase == .walk ? Theme.sky : run.phase == .warmup ? Theme.caution : Theme.sand
        let target = run.phase == .run ? run.plan.runMin * 60 : run.phase == .walk ? run.plan.walkMin * 60 : run.phase == .warmup ? run.plan.warmupMin * 60 : 0
        let left = max(0, target - run.phaseElapsed)
        return VStack(spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text(run.paused ? "PAUSED" : run.phase == .run ? "RUN" : run.phase == .walk ? "WALK" : run.phase == .warmup ? "WARM-UP" : "COOL-DOWN")
                    .font(Theme.display(34, .black)).foregroundStyle(tone)
                if run.phase == .run { Text(run.rep > run.plan.reps ? "+\(run.rep - run.plan.reps)" : "\(run.rep)/\(run.plan.reps)").font(Theme.display(22, .bold)).opacity(0.7) }
                Spacer()
                Text(AppInfo.fmtClock(left)).font(Theme.display(34, .bold).monospacedDigit())
            }
            Spacer()
            if run.noSensor {
                Text(AppInfo.fmtClock(left)).font(Theme.display(120, .heavy).monospacedDigit()).foregroundStyle(tone)
                    .minimumScaleFactor(0.5).lineLimit(1)
                Text("by time and feel: easy enough to talk").font(.headline).opacity(0.7)
            } else {
                Text(run.heartRate.map { "\(Int($0))" } ?? "--").font(Theme.display(140, .heavy).monospacedDigit())
                    .foregroundStyle(hrColor).minimumScaleFactor(0.5).lineLimit(1)
                Text(run.phase == .walk ? "run again at \(Int(run.plan.floorBpm))" : "ceiling \(Int(run.plan.ceilingBpm))").font(.headline).opacity(0.7)
            }
            Spacer()
            HStack {
                Text(AppInfo.fmtPace(run.paceMps) + " /mi").font(Theme.display(26, .bold).monospacedDigit())
                Spacer()
                Text(AppInfo.fmtMiles(run.distanceM) + " mi").font(Theme.display(26, .bold).monospacedDigit())
            }
            if run.watchLeads {
                Label("Your watch is coaching. This is the back-up.", systemImage: "applewatch").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.sky)
            }
            if let b = run.banner { Text(b).font(.subheadline).opacity(0.75).multilineTextAlignment(.center) }
            HStack(spacing: 12) {
                if run.phase == .warmup { Button("Skip warm-up") { run.skipWarmup() }.buttonStyle(.bordered).tint(Theme.good) }
                Button(run.paused ? "Resume" : "Pause") { run.togglePause() }.buttonStyle(.bordered).tint(Theme.caution)
                Button("End") { run.end() }.buttonStyle(.borderedProminent).tint(Theme.bad)
            }
            .font(.headline)
        }
        .padding(24)
    }

    private var hrColor: Color {
        guard let hr = run.heartRate else { return Theme.sand.opacity(0.5) }
        if hr > run.plan.ceilingBpm { return Theme.bad }
        if hr >= run.plan.ceilingBpm - 5 { return Theme.caution }
        if hr <= run.plan.floorBpm { return Theme.sky }
        return Theme.sand
    }

    private func rating(_ s: CompactSession) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Run saved").font(Theme.display(32, .heavy))
            Text("\(AppInfo.fmtMiles(Double(s.stats.distanceM))) mi · \(AppInfo.fmtClock(Double(s.stats.durationS)))").font(.title3)
            Text("How hard was it?").font(.headline)
            Stepper("\(rpe) of 10", value: $rpe, in: 1...10)
            Text("Could you talk in full sentences?").font(.headline)
            Picker("Talk", selection: $talk) {
                Text("Easily").tag(TalkAnswer?.some(.easy)); Text("Just").tag(TalkAnswer?.some(.just)); Text("No").tag(TalkAnswer?.some(.hard))
            }
            .pickerStyle(.segmented)
            Button {
                run.rate(Effort(rpe: rpe, talk: talk)); dismiss()
            } label: {
                Text("Save").font(Theme.display(20, .bold)).foregroundStyle(Theme.inkDeep)
                    .frame(maxWidth: .infinity).padding(.vertical, 16).background(Capsule().fill(Theme.sunrise))
            }
            .buttonStyle(.plain)
            Spacer()
        }
        .padding(24)
    }
}
