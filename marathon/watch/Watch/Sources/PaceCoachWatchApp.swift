// The watch screens. Readable at a glance mid-stride: one big number, one colour per phase, and the
// taps on the wrist (and, if on, the voice) doing the talking (see WorkoutManager.play).

import HealthKit
import SwiftUI
import WatchKit
import CoachCore

/// The iPhone's "Start on watch" (HKHealthStore.startWatchApp) arrives here.
final class WatchAppDelegate: NSObject, WKApplicationDelegate {
    func handle(_ workoutConfiguration: HKWorkoutConfiguration) {
        DiagnosticsLog.shared.record("watch", "started from the iPhone")
        DispatchQueue.main.async {
            if !WorkoutManager.shared.running { WorkoutManager.shared.start() }
        }
    }

    /// watchOS reopened the app because it stopped during a run.
    func handleActiveWorkoutRecovery() {
        DiagnosticsLog.shared.record("watch", "reopened after stopping mid-run")
        DispatchQueue.main.async { WorkoutManager.shared.recoverIfNeeded() }
    }
}

@main
struct PaceCoachWatchApp: App {
    @WKApplicationDelegateAdaptor private var delegate: WatchAppDelegate
    @StateObject private var workout = WorkoutManager.shared
    @StateObject private var sync = Connectivity.shared
    @Environment(\.scenePhase) private var scenePhase

    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        DiagnosticsLog.shared.persist(to: base.appendingPathComponent("diagnostics.log"))
        DiagnosticsLog.shared.record("watch", "launch \(AppInfo.versionString)")
        Connectivity.shared.activate()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(workout)
                .environmentObject(sync)
                .onChange(of: scenePhase, initial: true) { _, p in
                    workout.scene(p == .active ? "active" : p == .inactive ? "inactive" : "background")
                }
        }
    }
}

struct ContentView: View {
    @EnvironmentObject var workout: WorkoutManager

    var body: some View {
        Group {
            if workout.running {
                RunView()
            } else if let s = workout.lastSession {
                RatingView(session: s)
            } else {
                StartView()
            }
        }
        .onAppear {
            workout.requestAuthorization()
            // Not every watchOS version announces a recovery: look for an unfinished run ourselves.
            workout.recoverIfNeeded()
            if AppInfo.isDemo && !workout.running { workout.startDemoRun() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { workout.flushOutbox() }
        }
    }
}

// MARK: - start

struct StartView: View {
    @EnvironmentObject var workout: WorkoutManager
    @EnvironmentObject var sync: Connectivity
    @State private var voiceOn = Voice.shared.enabled
    @State private var outAndBack = WorkoutManager.outAndBack
    @State private var treadmill = WorkoutManager.treadmill
    @State private var batterySaver = WorkoutManager.batterySaver
    @ObservedObject private var band = HeartBand.shared
    @ObservedObject private var voice = Voice.shared

    private var stepText: String {
        if let i = Ladder.index(of: sync.plan) { return "Step \(i + 1) of \(Ladder.rungs.count)" }
        return "Custom plan"
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 8) {
                    Text(stepText).font(.caption2).foregroundStyle(.secondary)
                    Text(sync.plan.summary)
                        .font(.headline)
                        .multilineTextAlignment(.center)
                    Text("warm-up \(RunPlan.minutesText(sync.plan.warmupMin)) min · walks to \(Int(sync.plan.floorBpm))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Button {
                        workout.start()
                    } label: {
                        Text("Start").font(.title3.bold()).frame(maxWidth: .infinity)
                    }
                    .tint(Theme.coral)
                    Toggle("Sounds and voice", isOn: $voiceOn)
                    Button {
                        WorkoutManager.buzz(1)
                        workout.say("Run. This is how a cue sounds.", chime: .run, force: true)
                    } label: {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Test the sound")
                            Text(voice.status.isEmpty ? "A buzz, a chime, then the voice" : voice.status)
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Toggle(isOn: $treadmill) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Treadmill")
                            Text("Indoors: no GPS, distance from your stride").font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    .onChange(of: treadmill) { WorkoutManager.treadmill = treadmill }
                    Toggle(isOn: $batterySaver) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Battery saver")
                            Text("Long runs: lighter GPS, more hours").font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    .onChange(of: batterySaver) { WorkoutManager.batterySaver = batterySaver }
                    Toggle(isOn: $outAndBack) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Out and back")
                            Text("Tells you when to turn for home").font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    .onChange(of: outAndBack) { WorkoutManager.outAndBack = outAndBack }
                        .onChange(of: voiceOn) { Voice.shared.enabled = voiceOn }
                    NavigationLink { SensorView() } label: {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Heart-rate sensor")
                            Text(band.rememberedName ?? "Watch (wrist)")
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    NavigationLink("Plan") { PlanEditView() }
                    NavigationLink("Runs & diagnostics") { WatchDiagnosticsView() }
                    if let m = workout.message {
                        Text(m).font(.caption2).foregroundStyle(Theme.bad)
                    }
                }
            }
            .navigationTitle("Zone Two")
        }
    }
}

struct PlanEditView: View {
    @EnvironmentObject var sync: Connectivity
    @State private var plan = RunPlan.standard

    var body: some View {
        Form {
            Text("The iPhone sets this from your ladder; change it here only for today.")
                .font(.caption2).foregroundStyle(.secondary)
            Stepper("\(plan.reps) blocks", value: $plan.reps, in: 1...20)
            Stepper("run \(RunPlan.minutesText(plan.runMin)) min", value: $plan.runMin, in: 0.5...40, step: 0.5)
            Stepper("ceiling \(Int(plan.ceilingBpm))", value: $plan.ceilingBpm, in: 110...200, step: 1)
            Stepper("floor \(Int(plan.floorBpm))", value: $plan.floorBpm, in: 80...190, step: 1)
            Stepper("walk \(RunPlan.minutesText(plan.walkMin)) min", value: $plan.walkMin, in: 0.5...10, step: 0.5)
            Stepper("warm-up \(RunPlan.minutesText(plan.warmupMin)) min", value: $plan.warmupMin, in: 0...15, step: 1)
        }
        .navigationTitle("Plan")
        .onAppear { plan = sync.plan }
        .onDisappear { if plan != sync.plan { sync.setPlan(plan) } }
    }
}

// MARK: - after

/// The summary, then two quick questions: how hard (1-10), and -- when heart rate ended blocks --
/// could you still talk then. The answers move the ceiling and the pace of the ladder on the iPhone.
struct RatingView: View {
    @EnvironmentObject var workout: WorkoutManager
    let session: CompactSession
    @State private var rpe = 5
    @State private var talk: TalkAnswer?

    private var askTalk: Bool { Progression.talkTestApplies(session.stats.hrBlocks) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                Text("Run saved").font(.headline)
                if let hb = session.stats.hrBlocks {
                    row("Blocks", "\(hb.blocksFull) full of \(hb.runBlocks)")
                    row("Running", "\(hb.runningS / 60) min")
                    row("Peak in blocks", hb.peakRunHr.map { "\($0)" } ?? "—")
                }
                row("Distance", "\(AppInfo.fmtMiles(Double(session.stats.distanceM))) mi")
                row("Climb", "\(session.stats.ascentM ?? 0) m")
                Divider()
                Text("How hard was it?").font(.footnote)
                Stepper(value: $rpe, in: 1...10) {
                    Text("\(rpe) · \(Self.rpeWord(rpe))").font(.headline.monospacedDigit())
                }
                if askTalk {
                    Text("At the walk calls, could you still talk?").font(.footnote)
                    HStack {
                        ForEach(TalkAnswer.allCases, id: \.self) { a in
                            Button { talk = a } label: {
                                Text(Self.talkWord(a)).font(.footnote.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
                            }
                            .tint(talk == a ? Theme.good : .gray)
                        }
                    }
                }
                Button("Save") { workout.finishRating(Effort(rpe: rpe, talk: talk)) }
                    .tint(Theme.good)
                Button("Skip") { workout.finishRating(nil) }
                    .font(.footnote)
            }
        }
    }

    static func rpeWord(_ r: Int) -> String {
        switch r {
        case ...2: return "very easy"
        case 3...4: return "easy"
        case 5...6: return "moderate"
        case 7...8: return "hard"
        default: return "very hard"
        }
    }

    static func talkWord(_ a: TalkAnswer) -> String {
        switch a {
        case .easy: return "Easily"
        case .just: return "Just"
        case .hard: return "No"
        }
    }

    private func row(_ k: String, _ v: String) -> some View {
        HStack { Text(k).foregroundStyle(.secondary); Spacer(); Text(v).monospacedDigit() }.font(.footnote)
    }
}

struct WatchDiagnosticsView: View {
    @EnvironmentObject var sync: Connectivity
    @State private var runs = 0
    @State private var lines: [String] = []

    var body: some View {
        List {
            Text("\(AppInfo.versionString) · \(sync.status)").font(.caption2)
            Text("\(runs) runs on the watch").font(.caption2)
            Button("Send all runs to iPhone") { sync.resendAll() }
            Button("Send log to iPhone") { sync.sendLog() }
            ForEach(Array(lines.suffix(60).reversed().enumerated()), id: \.offset) { _, l in
                Text(l).font(.system(size: 10, design: .monospaced))
            }
        }
        .onAppear {
            runs = Sessions.store.all().count
            lines = DiagnosticsLog.shared.snapshot()
        }
    }
}


// MARK: - heart-rate sensor

/// Choose the Polar armband (or any Bluetooth heart-rate sensor) for runs; the wrist fills any gap.
struct SensorView: View {
    @ObservedObject var band = HeartBand.shared
    @State private var testing = false

    var body: some View {
        List {
            Section {
                if let name = band.rememberedName {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(name).font(.headline)
                        Text(band.state).font(.caption2).foregroundStyle(.secondary)
                        if let b = band.bpm { Text("\(Int(b)) bpm").font(.title3.bold()).foregroundStyle(Theme.coral) }
                    }
                    Button(testing ? "Stop test" : "Test the link") {
                        testing.toggle()
                        if testing { band.connect() } else { band.disconnect() }
                    }
                    Button("Forget", role: .destructive) { testing = false; band.forget() }
                } else {
                    Text("Using the watch's own sensor. Add the armband for steadier readings while running: the upper arm moves less than the wrist.")
                        .font(.caption2)
                }
            }
            Section(band.scanning ? "Looking… (switch the band on)" : "Choose a sensor") {
                Button(band.scanning ? "Stop" : "Find sensors") { band.scanning ? band.stopScan() : band.scan() }
                ForEach(band.found) { f in
                    Button { band.choose(f); testing = true } label: {
                        VStack(alignment: .leading) {
                            Text(f.name)
                            Text("signal \(f.rssi) dBm").font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            Section {
                Text("Do not also pair the band in the watch's Settings → Bluetooth, and close Polar Flow and the web app on the iPhone during a run, so the watch has the band to itself.")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Sensor")
        .onDisappear {
            band.stopScan()
            if testing && !WorkoutManager.shared.running { band.disconnect() }
        }
    }
}
