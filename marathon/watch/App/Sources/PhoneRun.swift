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
        running = true; paused = false
        phase = c.phase; rep = c.rep
        location.allowsBackgroundLocationUpdates = true
        location.pausesLocationUpdatesAutomatically = false
        location.showsBackgroundLocationIndicator = true
        location.startUpdatingLocation()
        if CMPedometer.isCadenceAvailable() {
            pedometer.startUpdates(from: Date()) { [weak self] d, _ in
                guard let c = d?.currentCadence?.doubleValue else { return }
                Task { @MainActor in self?.cadence = c * 60 }
            }
        }
        Voice.shared.say(p.warmupMin > 0 ? "Walk \(RunPlan.minutesText(p.warmupMin)) minutes to warm up." : "Run.")
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in Task { @MainActor in self?.tick() } }
        LiveRun.start(liveState(miles: miles))
        DiagnosticsLog.shared.record("phone-run", "start \(p.summary), sensor \(HeartBand.shared.rememberedName ?? "none")")
    }

    func togglePause() {
        paused.toggle()
        Voice.shared.say(paused ? "Paused." : "Resumed.")
        coach?.note(t, paused ? "paused" : "resumed")
    }

    func skipWarmup() { coach?.skipWarmup() }

    func end() {
        guard let c = coach else { return }
        timer?.invalidate(); timer = nil
        location.stopUpdatingLocation()
        location.allowsBackgroundLocationUpdates = false
        pedometer.stopUpdates()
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
        let fresh = band.lastAt.map { Date().timeIntervalSince($0) <= 10 } ?? false
        heartRate = fresh ? band.bpm : nil
        for cue in c.tick(t: t, hr: heartRate, distanceM: distanceM, speedMps: paceMps, cadence: cadence) { play(cue) }
        phase = c.phase; rep = c.rep; phaseElapsed = c.phaseElapsed; noSensor = c.noSensor
        if Date().timeIntervalSince(lastLive) >= 5 {
            lastLive = Date()
            let st = liveState(miles: CoachStore.shared.miles)
            LiveRun.update(st)
            LiveTrackSender.shared.update(phase: st.phase, rep: st.rep, reps: st.reps, distanceM: distanceM, hr: st.hr,
                                          lat: lastFix?.coordinate.latitude, lon: lastFix?.coordinate.longitude, miles: st.miles)
        }
    }

    private func play(_ cue: Cue) {
        Voice.shared.say(cue.spoken)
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
            for f in locations where f.horizontalAccuracy >= 0 && f.horizontalAccuracy <= 25 {
                if let last = lastFix {
                    let d = f.distance(from: last)
                    if d >= 2 && d < 100 { distanceM += d }
                }
                lastFix = f
                if f.speed >= 0 { paceMps = f.speed }
                coach?.location(t: t, lat: f.coordinate.latitude, lon: f.coordinate.longitude, accuracyM: f.horizontalAccuracy)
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

    var body: some View {
        ZStack {
            Theme.night.ignoresSafeArea()
            if let s = run.finished { rating(s) } else if run.running { face } else { ready }
        }
        .foregroundStyle(Theme.sand)
        .onAppear { run.prepare() }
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
                Text("The phone coaches out loud: keep it in a pocket or armband. Heart rate comes from any Bluetooth sensor: a chest strap, an armband, or a Garmin, Coros, Polar, Suunto, Whoop or Amazfit watch with heart-rate broadcast switched on. No sensor? It runs by time and feel instead.")
                    .font(.subheadline).foregroundStyle(Theme.sand.opacity(0.75))
                sensorCard
                Toggle("Out and back: tell me when to turn", isOn: $outAndBack)
                    .onChange(of: outAndBack) { WorkoutManagerSettings.outAndBack = outAndBack }
                Button {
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
