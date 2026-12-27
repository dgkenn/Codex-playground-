// The iPhone side: the coach (ladder, verdicts, the plan the watch runs), the runs the watch sends
// back (each copyable as the web app's JSON, for the audit), trends, and the Diagnostics console.

import SwiftUI
import UIKit
import CoachCore

@main
struct PaceCoachApp: App {
    @StateObject private var sync = Connectivity.shared
    @StateObject private var coach = CoachStore.shared
    @Environment(\.scenePhase) private var scenePhase

    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        DiagnosticsLog.shared.persist(to: base.appendingPathComponent("diagnostics.log"))
        let args = ProcessInfo.processInfo.arguments.dropFirst().joined(separator: " ")
        DiagnosticsLog.shared.record("app", "launch \(AppInfo.versionString) args=[\(args)]")
        CrashDiagnostics.shared.start()
        Connectivity.shared.activate()
        Theme.applyAppearance()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(sync)
                .environmentObject(coach)
                .onChange(of: sync.sessionsChanged) { coach.reload(); DataSync.shared.sync(coach, force: true); StravaSync.shared.uploadPending(coach) }
                .onChange(of: sync.logsChanged) { DataSync.shared.sync(coach, force: true) }
                .onChange(of: scenePhase) { _, p in if p == .active { DataSync.shared.sync(coach); RunCompanion.shared.foreground() } }
                .onOpenURL { url in _ = GarminLink.shared.handle(url) }
                .task { GarminLink.shared.setUp() }
        }
    }
}

struct ContentView: View {
    @EnvironmentObject var coach: CoachStore
    /// `--tab=progress` (CI screenshots) opens on that tab.
    @State private var tab: String = ProcessInfo.processInfo.arguments
        .first { $0.hasPrefix("--tab=") }.map { String($0.dropFirst(6)) } ?? "today"
    /// First launch with nothing here yet (or `--onboarding` for screenshots): build a plan.
    @State private var onboarding = ProcessInfo.processInfo.arguments.contains("--onboarding")
    /// A new watch run just arrived: its summary opens by itself (or `--summary` for screenshots).
    @State private var newRun: NewRun?
    @ObservedObject private var live = RunCompanion.shared

    struct NewRun: Identifiable { let session: CompactSession; var id: String { session.startedAt } }

    var body: some View {
        TabView(selection: $tab) {
            NavigationStack { TodayView() }
                .tabItem { Label("Today", systemImage: "heart") }.tag("today")
            NavigationStack { PlanView() }
                .tabItem { Label("Plan", systemImage: "calendar") }.tag("plan")
            NavigationStack { RunsView() }
                .tabItem { Label("Runs", systemImage: "figure.run") }.tag("runs")
            NavigationStack { TrendsView() }
                .tabItem { Label("Progress", systemImage: "chart.xyaxis.line") }.tag("progress")
            NavigationStack { MoreView() }
                .tabItem { Label("More", systemImage: "ellipsis.circle") }.tag("more")
        }
        .tint(Theme.coral)
        .onAppear {
            if !AppInfo.isDemo, !coach.hasBuiltPlan, coach.runs.isEmpty, !UserDefaults.standard.bool(forKey: "zonetwo.onboarded") {
                onboarding = true
            }
        }
        .fullScreenCover(isPresented: $onboarding, onDismiss: { UserDefaults.standard.set(true, forKey: "zonetwo.onboarded") }) {
            OnboardingView().environmentObject(coach)
        }
        .onChange(of: coach.latest?.startedAt) { _, new in
            guard let new, let s = coach.runs.first(where: { $0.startedAt == new }) else { return }
            if let d = DateText.date(new) { live.sessionArrived(d) }
            newRun = NewRun(session: s)
        }
        .fullScreenCover(isPresented: $live.open) { CompanionView().environmentObject(coach) }
        .task {
            if ProcessInfo.processInfo.arguments.contains("--companion") { live.demo() }
            if ProcessInfo.processInfo.arguments.contains("--summary"), let s = coach.runs.first { newRun = NewRun(session: s) }
        }
        .fullScreenCover(item: $newRun) { r in
            RunDetailView(session: r.session, presented: true)
                .environmentObject(coach)
        }
    }
}

// MARK: - runs

struct RunsView: View {
    @EnvironmentObject var coach: CoachStore
    @State private var importMessage: String?

    var body: some View {
        List {
            if coach.runs.isEmpty {
                Section {
                    Text("No runs yet. Start one on the watch; it arrives here when you finish rating it (keep the phone nearby).")
                        .foregroundStyle(Theme.muted)
                }
            }
            ForEach(coach.runs, id: \.startedAt) { s in
                NavigationLink { RunDetailView(session: s) } label: { RunRow(session: s, record: coach.record(for: s)) }
            }
            .onDelete { idx in
                for i in idx { coach.delete(coach.runs[i]) }
            }
        }
        .dawnList()
        .navigationTitle("Runs")
        .refreshable { coach.reload() }
        .toolbar {
            Menu {
                Button("Paste runs from the web app") {
                    importMessage = UIPasteboard.general.string.map { coach.importData(Data($0.utf8)) } ?? "The clipboard is empty."
                }
                Button("Bring in runs from Health (other apps)") {
                    Task {
                        let m = await coach.importFromHealth(all: true)
                        await MainActor.run { importMessage = m ?? "Nothing new." }
                    }
                }
                NavigationLink("Import a backup file…") { BackupView() }
            } label: { Image(systemName: "square.and.arrow.down") }
        }
        .alert("Import", isPresented: Binding(get: { importMessage != nil }, set: { if !$0 { importMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(importMessage ?? "") }
    }
}

struct RunRow: View {
    let session: CompactSession
    let record: CoachRecord?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(DateText.day(session.startedAt)).font(.headline)
                Spacer()
                if let r = record {
                    Image(systemName: r.to > r.from ? "arrow.up.circle.fill" : r.to < r.from ? "arrow.down.circle" : "equal.circle")
                        .foregroundStyle(r.to > r.from ? Theme.good : r.to < r.from ? Theme.caution : Theme.muted)
                }
            }
            HStack(spacing: 4) {
                Image(systemName: session.fromWatch ? "applewatch" : session.fromHealth ? "heart.text.square" : "iphone")
                    .font(.caption).foregroundStyle(Theme.muted)
                Text(session.title).font(.subheadline)
            }
            if let hb = session.stats.hrBlocks {
                Text("\(hb.blocksFull)/\(hb.runBlocks) blocks full · \(hb.runningS / 60) min running · "
                     + "\(AppInfo.fmtMiles(Double(session.stats.distanceM))) mi"
                     + (hb.peakRunHr.map { " · peak \($0)" } ?? ""))
                    .font(.caption).foregroundStyle(Theme.muted)
            } else if session.fromHealth {
                Text("\(AppInfo.fmtMiles(Double(session.stats.distanceM))) mi · \((session.stats.runningS ?? 0) / 60) min running"
                     + (session.stats.avgHr.map { " · avg \($0)" } ?? ""))
                    .font(.caption).foregroundStyle(Theme.muted)
            }
        }
    }
}

// MARK: - helpers

enum DateText {
    static func date(_ iso: String) -> Date? {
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

/// Screenshots (`--demo`): runs made by the real coach on a loop near the river, judged by the real
/// coach book. No files touched.
enum DemoData {
    /// Ten runs over four weeks, getting fitter (screenshots only).
    static let sessions: [CompactSession] = (0..<10).map { i in
        make(daysAgo: Double(27 - i * 3), rung: 2 + i / 3, fitness: Double(i) / 9)
    }.reversed()

    /// A half-marathon plan five weeks in, for screenshots.
    static let plan: TrainingPlan = PlanBuilder.build(PlanRequest(
        goal: .half, raceDate: Date().addingTimeInterval(9 * 7 * 86_400), startDate: Date().addingTimeInterval(-5 * 7 * 86_400),
        continuousMinutes: 45, recentRace: RecentRace(distanceM: 10000, seconds: 55 * 60), weeklyKm: 20,
        runDays: [1, 3, 5, 6], longRunDay: 6, strengthDays: [0, 3], age: 30, restingHr: 62))

    /// Apple's cardio fitness creeping up over two months.
    static let vo2: [HealthPoint] = (0..<9).map { (i: Int) -> HealthPoint in
        let daysAgo: Double = Double(56 - i * 7)
        let wobble: Double = i % 2 == 0 ? 0.2 : -0.1
        let value: Double = 38.2 + Double(i) * 0.35 + wobble
        return HealthPoint(date: Date().addingTimeInterval(-daysAgo * 86_400), value: value)
    }

    static let book: CoachBook = {
        let b = CoachBook()
        b.setRung(3, now: Date().addingTimeInterval(-12 * 86_400))
        for s in sessions.reversed() {
            if let d = DateText.date(s.startedAt) { b.apply(s, now: d.addingTimeInterval(3_000)) }
        }
        return b
    }()

    private static func make(daysAgo: Double, rung: Int, fitness: Double) -> CompactSession {
        let r = Ladder.rungs[rung]
        let plan = RunPlan(ceilingBpm: 165, floorBpm: 133, runMin: r.runMin, reps: r.reps, walkMin: r.walkMin, warmupMin: 5)
        let coach = RunCoach(plan: plan, startedAt: Date().addingTimeInterval(-daysAgo * 86_400 - 3_600))
        var hr = 105.0, dist = 0.0
        for s in 0...2400 {
            let run = coach.phase == .run
            hr = run ? min(160 - 6 * fitness, 128 + coach.phaseElapsed / (8 + 3 * fitness)) : max(112, hr - 0.4 - 0.2 * fitness)
            dist += run ? 2.1 + 0.4 * fitness : 1.5
            let here = DemoRoute.at(dist)
            coach.location(t: Double(s), lat: here.lat, lon: here.lon)
            _ = coach.tick(t: Double(s), hr: hr, distanceM: dist, altitudeM: 4 + 3 * sin(dist / 180),
                           cadence: run ? 160 + 10 * fitness : 112, powerW: run ? 205 + 20 * fitness : 95)
        }
        var session = coach.finish(t: 2400)
        session.effort = Effort(rpe: 6, talk: nil)
        return session
    }
}
