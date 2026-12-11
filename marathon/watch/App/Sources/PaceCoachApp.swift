// The iPhone side: the plan the watch runs, the runs the watch sends back (each one copyable as the
// same JSON the web app exports, for the audit), and the Diagnostics console.

import SwiftUI
import UIKit
import CoachCore

@main
struct PaceCoachApp: App {
    @StateObject private var sync = Connectivity.shared

    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        DiagnosticsLog.shared.persist(to: base.appendingPathComponent("diagnostics.log"))
        let args = ProcessInfo.processInfo.arguments.dropFirst().joined(separator: " ")
        DiagnosticsLog.shared.record("app", "launch \(AppInfo.versionString) args=[\(args)]")
        CrashDiagnostics.shared.start()
        Connectivity.shared.activate()
    }

    var body: some Scene {
        WindowGroup {
            ContentView().environmentObject(sync)
        }
    }
}

struct ContentView: View {
    var body: some View {
        TabView {
            NavigationStack { RunsView() }
                .tabItem { Label("Runs", systemImage: "figure.run") }
            NavigationStack { PlanView() }
                .tabItem { Label("Plan", systemImage: "list.number") }
            NavigationStack { DiagnosticsView() }
                .tabItem { Label("Diagnostics", systemImage: "stethoscope") }
        }
    }
}

// MARK: - runs

struct RunsView: View {
    @EnvironmentObject var sync: Connectivity
    @State private var runs: [CompactSession] = []

    var body: some View {
        List {
            if runs.isEmpty {
                Section {
                    Text("No runs yet. Start one on the watch; it arrives here when it ends (keep the phone nearby).")
                        .foregroundStyle(.secondary)
                }
            }
            ForEach(runs, id: \.startedAt) { s in
                NavigationLink { RunDetailView(session: s) } label: { RunRow(session: s) }
            }
            .onDelete { idx in
                for i in idx { Sessions.store.delete(runs[i]) }
                reload()
            }
        }
        .navigationTitle("Runs")
        .onAppear(perform: reload)
        .onChange(of: sync.sessionsChanged) { _ in reload() }
        .refreshable { reload() }
    }

    private func reload() {
        runs = AppInfo.isDemo ? DemoData.sessions : Sessions.store.all()
    }
}

struct RunRow: View {
    let session: CompactSession

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(DateText.day(session.startedAt)).font(.headline)
            Text(session.title).font(.subheadline)
            if let hb = session.stats.hrBlocks {
                Text("\(hb.blocksFull)/\(hb.runBlocks) blocks full · \(hb.runningS / 60) min running · "
                     + "\(AppInfo.fmtMiles(Double(session.stats.distanceM))) mi")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

struct RunDetailView: View {
    let session: CompactSession
    @State private var copied = false

    var body: some View {
        List {
            Section {
                Button(copied ? "Copied — paste it into Claude" : "Copy run for Claude") {
                    UIPasteboard.general.string = session.json()
                    copied = true
                    DiagnosticsLog.shared.record("runs", "copied \(session.startedAt)")
                }
                ShareLink("Share run", item: session.json())
            }
            Section("Run") {
                row("Started", DateText.full(session.startedAt))
                row("Duration", AppInfo.fmtClock(Double(session.stats.durationS)))
                row("Distance", "\(AppInfo.fmtMiles(Double(session.stats.distanceM))) mi")
                row("Average pace", session.stats.avgPaceSecKm.map { AppInfo.fmtClock($0 * 1.609344) + " /mi" } ?? "—")
                row("Average heart rate", session.stats.avgHr.map { "\($0)" } ?? "—")
                row("Heart-rate coverage", "\(session.stats.hrCoveragePct)%")
            }
            if let hb = session.stats.hrBlocks {
                Section("Blocks") {
                    row("Full blocks", "\(hb.blocksFull) of \(hb.runBlocks) (planned \(hb.blocksPlanned ?? 0))")
                    row("Cut by the ceiling", "\(hb.blocksCut)")
                    row("Running", "\(hb.runningS / 60) of \((hb.runningTargetS ?? 0) / 60) min")
                    row("Peak in blocks", hb.peakRunHr.map { "\($0) (ceiling \(hb.ceilingBpm))" } ?? "—")
                    row("Ended by", hb.endedBy ?? "—")
                    if let w = hb.warmupSkippedAtS { row("Warm-up skipped at", AppInfo.fmtClock(Double(w))) }
                }
            }
            Section("What the coach did") {
                ForEach(Array(session.log.enumerated()), id: \.offset) { _, l in
                    HStack(alignment: .top) {
                        Text(AppInfo.fmtClock(Double(l.t))).monospacedDigit().foregroundStyle(.secondary)
                        Text(l.msg)
                    }
                    .font(.caption)
                }
            }
        }
        .navigationTitle(DateText.day(session.startedAt))
    }

    private func row(_ k: String, _ v: String) -> some View {
        LabeledContent(k, value: v)
    }
}

// MARK: - plan

struct PlanView: View {
    @EnvironmentObject var sync: Connectivity
    @State private var plan = RunPlan.standard
    @State private var loaded = false

    var body: some View {
        Form {
            Section {
                Text(plan.summary).font(.headline)
                Text("Set this to the step the web app shows. The watch uses it from its next run.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section("Blocks") {
                Stepper("\(plan.reps) blocks", value: $plan.reps, in: 1...20)
                Stepper("Run up to \(RunPlan.minutesText(plan.runMin)) min", value: $plan.runMin, in: 0.5...40, step: 0.5)
                Stepper("Walk up to \(RunPlan.minutesText(plan.walkMin)) min", value: $plan.walkMin, in: 0.5...10, step: 0.5)
                Stepper("Warm-up \(RunPlan.minutesText(plan.warmupMin)) min", value: $plan.warmupMin, in: 0...15)
            }
            Section("Heart rate") {
                Stepper("Ceiling \(Int(plan.ceilingBpm)) bpm", value: $plan.ceilingBpm, in: 110...200)
                Stepper("Floor \(Int(plan.floorBpm)) bpm", value: $plan.floorBpm, in: 80...190)
            }
            Section {
                Button("Send to watch") { sync.setPlan(plan) }
                    .disabled(plan == sync.plan)
                LabeledContent("Watch link", value: sync.status)
            }
        }
        .navigationTitle("Plan")
        .onAppear { if !loaded { plan = sync.plan; loaded = true } }
    }
}

// MARK: - helpers

enum DateText {
    private static func date(_ iso: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: iso) ?? ISO8601DateFormatter().date(from: iso)
    }

    static func day(_ iso: String) -> String {
        guard let d = date(iso) else { return iso }
        return d.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().hour().minute())
    }

    static func full(_ iso: String) -> String {
        guard let d = date(iso) else { return iso }
        return d.formatted(date: .abbreviated, time: .shortened)
    }
}

/// Screenshots (`--demo`): two plausible runs made by the real coach, no files touched.
enum DemoData {
    static let sessions: [CompactSession] = [make(days: 0, reps: 5, runMin: 4), make(days: 2, reps: 5, runMin: 4)]

    private static func make(days: Double, reps: Int, runMin: Double) -> CompactSession {
        let plan = RunPlan(ceilingBpm: 165, floorBpm: 133, runMin: runMin, reps: reps, walkMin: 2, warmupMin: 5)
        let coach = RunCoach(plan: plan, startedAt: Date().addingTimeInterval(-days * 86_400 - 3_600))
        var hr = 105.0, dist = 0.0
        for s in 0...2400 {
            let run = coach.phase == .run
            hr = run ? min(158, 128 + coach.phaseElapsed / 8) : max(118, hr - 0.5)
            dist += run ? 2.2 : 1.5
            _ = coach.tick(t: Double(s), hr: hr, distanceM: dist)
        }
        return coach.finish(t: 2400)
    }
}
