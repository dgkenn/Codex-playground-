// The watch screens. Readable at a glance mid-stride: one big number, one colour per phase, and the
// taps on the wrist doing the talking (see WorkoutManager.play).

import SwiftUI
import CoachCore

@main
struct PaceCoachWatchApp: App {
    @StateObject private var workout = WorkoutManager()
    @StateObject private var sync = Connectivity.shared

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
                SummaryView(session: s)
            } else {
                StartView()
            }
        }
        .onAppear {
            workout.requestAuthorization()
            if AppInfo.isDemo && !workout.running { workout.startDemoRun() }
        }
    }
}

// MARK: - start

struct StartView: View {
    @EnvironmentObject var workout: WorkoutManager
    @EnvironmentObject var sync: Connectivity

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 8) {
                    Text(sync.plan.summary)
                        .font(.headline)
                        .multilineTextAlignment(.center)
                    Text("warm-up \(RunPlan.minutesText(sync.plan.warmupMin)) min · walks \(RunPlan.minutesText(sync.plan.walkMin)) min")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Button {
                        workout.start()
                    } label: {
                        Text("Start").font(.title3.bold()).frame(maxWidth: .infinity)
                    }
                    .tint(.green)
                    NavigationLink("Plan") { PlanEditView() }
                    NavigationLink("Runs & diagnostics") { WatchDiagnosticsView() }
                    if let m = workout.message {
                        Text(m).font(.caption2).foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("Pace Coach")
        }
    }
}

struct PlanEditView: View {
    @EnvironmentObject var sync: Connectivity
    @State private var plan = RunPlan.standard

    var body: some View {
        Form {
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

// MARK: - run

struct RunView: View {
    @EnvironmentObject var workout: WorkoutManager
    @State private var confirmEnd = false

    var body: some View {
        TabView {
            metrics
            controls
        }
        .tabViewStyle(.verticalPage)
    }

    private var phaseName: String {
        switch workout.phase {
        case .warmup: return "WARM-UP"
        case .run: return workout.rep > workout.reps ? "RUN +\(workout.rep - workout.reps)" : "RUN \(workout.rep)/\(workout.reps)"
        case .walk: return "WALK"
        case .cooldown: return "COOL-DOWN"
        case .done: return "DONE"
        }
    }

    private var phaseColor: Color {
        switch workout.phase {
        case .run: return .green
        case .walk, .cooldown: return .blue
        default: return .orange
        }
    }

    private var metrics: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(phaseName).font(.headline).foregroundStyle(phaseColor)
                Spacer()
                Text(AppInfo.fmtClock(workout.phaseElapsed)).font(.headline.monospacedDigit())
                    .padding(.trailing, 10)   // clear of the page dots
            }
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(workout.heartRate.map { String(Int($0)) } ?? "--")
                    .font(.system(size: 52, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(heartColor)
                Text("bpm").font(.caption2).foregroundStyle(.secondary)
            }
            HeartBar(hr: workout.heartRate, floor: workout.plan.floorBpm, ceiling: workout.plan.ceilingBpm)
                .frame(height: 6)
            HStack {
                Text("\(AppInfo.fmtMiles(workout.distance)) mi")
                Spacer()
                Text("\(AppInfo.fmtPace(workout.paceMps))/mi")
            }
            .font(.footnote.monospacedDigit())
            if workout.phase == .warmup {
                Button("Skip warm-up") { workout.skipWarmup() }
                    .tint(.green)
            } else if let b = workout.banner {
                Text(b).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
            }
        }
        .padding(.horizontal, 2)
    }

    private var heartColor: Color {
        guard let hr = workout.heartRate else { return .secondary }
        if hr >= workout.plan.ceilingBpm { return .red }
        if hr >= workout.plan.ceilingBpm - 5 { return .orange }
        return .primary
    }

    private var controls: some View {
        VStack(spacing: 10) {
            Text(AppInfo.fmtClock(workout.elapsed)).font(.title2.monospacedDigit())
            if workout.phase == .warmup {
                Button("Skip warm-up") { workout.skipWarmup() }.tint(.green)
            }
            Button("End run", role: .destructive) { confirmEnd = true }
                .tint(.red)
        }
        .alert("End this run?", isPresented: $confirmEnd) {
            Button("End", role: .destructive) { workout.end() }
            Button("Keep going", role: .cancel) {}
        }
    }
}

/// Where heart rate sits between the floor and the ceiling.
struct HeartBar: View {
    let hr: Double?
    let floor: Double
    let ceiling: Double

    var body: some View {
        GeometryReader { g in
            let lo = floor - 20, hi = ceiling + 10
            let x = hr.map { CGFloat(($0 - lo) / (hi - lo)) } ?? 0
            ZStack(alignment: .leading) {
                Capsule().fill(Color.gray.opacity(0.3))
                Capsule().fill(Color.blue.opacity(0.5))
                    .frame(width: g.size.width * CGFloat((floor - lo) / (hi - lo)))
                Rectangle().fill(Color.red)
                    .frame(width: 2)
                    .offset(x: g.size.width * CGFloat((ceiling - lo) / (hi - lo)))
                if hr != nil {
                    Circle().fill(Color.white)
                        .frame(width: 8, height: 8)
                        .offset(x: max(0, min(g.size.width - 8, g.size.width * x - 4)))
                }
            }
        }
    }
}

// MARK: - after

struct SummaryView: View {
    @EnvironmentObject var workout: WorkoutManager
    let session: CompactSession

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                Text("Run saved").font(.headline)
                if let hb = session.stats.hrBlocks {
                    row("Blocks", "\(hb.blocksFull) full of \(hb.runBlocks)")
                    row("Running", "\(hb.runningS / 60) min")
                    row("Peak in blocks", hb.peakRunHr.map { "\($0)" } ?? "—")
                }
                row("Distance", "\(AppInfo.fmtMiles(Double(session.stats.distanceM))) mi")
                row("Avg HR", session.stats.avgHr.map { "\($0)" } ?? "—")
                row("HR coverage", "\(session.stats.hrCoveragePct)%")
                Text("Sent to the iPhone app: open it to copy the run.")
                    .font(.caption2).foregroundStyle(.secondary)
                Button("Done") { workout.lastSession = nil }
            }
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
