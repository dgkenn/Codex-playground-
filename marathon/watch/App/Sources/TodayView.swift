// The Today tab, the web app's first screen: the week, today's session (run/walk days run the ladder
// step) with Start on watch, the morning check, the light for the next step, the goal, and the last
// run's verdict.

import SwiftUI
import CoachCore

struct TodayView: View {
    @EnvironmentObject var coach: CoachStore
    @State private var selected = TrainingPlan.dayIndex(Date())
    @State private var showCheckIn = false
    @State private var showNiggle = false
    @State private var startMessage: String?
    @State private var starting = false
    @State private var adjusting = false
    @State private var phoneRun = false

    private let dayLetters = ["M", "T", "W", "T", "F", "S", "S"]
    private var today: Int { TrainingPlan.dayIndex(Date()) }

    var body: some View {
        List {
            Section {
                hero
            }
            .listRowBackground(Color.clear).listRowInsets(EdgeInsets())
            if let e = coach.easierToday, let pos = Optional(coach.position) {
                Section {
                    Label(e.why, systemImage: "heart.text.square.fill").font(.subheadline).foregroundStyle(Theme.coral)
                    Button {
                        coach.replaceSession(phase: pos.phase, week: pos.week, day: today, with: e.session.type == "rest" ? nil : e.session)
                    } label: { Label("Swap to: \(e.session.displayName(miles: coach.miles))", systemImage: "arrow.down.heart") }
                    Text("Or run it as planned: it's your call, and your body's.").font(.caption).foregroundStyle(Theme.muted)
                } header: { Text("Listen to your heart") }
            }
            if coach.heatAdvice != nil || !coach.missedThisWeek.isEmpty || coach.easeBackOffer != nil || !coach.shoes.wearing(runs: coach.runs).isEmpty {
                Section {
                    TodayHeatCard()
                    MissedSessionsCard()
                }
            }
            Section {
                weekStrip
                if let s = coach.session(day: selected) {
                    sessionCard(s)
                } else {
                    Text("No plan session for this day.").foregroundStyle(Theme.muted)
                }
            } header: {
                Text(weekHeader)
            }

            if coach.hasBuiltPlan, let s = coach.session(day: today), s.isRun, !coach.isDone(day: today) {
                Section {
                    Button { adjusting = true } label: { Label("Not feeling 100%? Adjust today", systemImage: "heart.slash") }
                }
            }

            Section("Morning") { readinessCard }

            Section("Next step") { lightCard }

            if let meta = coach.plan?.meta {
                Section("Goal: \(meta.request.goal.label)") { planGoalCard(meta) }
            }
            if coach.book.state.ladder.rung < GoalEstimate.goalRung || coach.plan?.meta == nil {
                Section("Run/walk: 30 minutes without stopping") { goalCard }
            }

            if let r = coach.latest {
                Section("Last run") {
                    if let s = coach.runs.first(where: { $0.startedAt == r.startedAt }) {
                        NavigationLink { RunDetailView(session: s) } label: { LastRunRow(session: s, miles: coach.miles) }
                    }
                    Text(r.reason).font(.subheadline)
                    Text(r.stepWhy.sentence).font(.footnote).foregroundStyle(Theme.muted)
                }
            }

            Section {
                Button { showNiggle = true } label: { Label("Log a niggle", systemImage: "bandage") }
            } footer: {
                Text("Thirty seconds after a run beats a fortnight of guessing. A single point you can press on is a stop, however mild.")
            }
        }
        .dawnList()
        .navigationTitle("Today")
        .refreshable { await coach.refreshHealth() }
        .task { await coach.refreshHealth(); await coach.refreshWeather() }
        .sheet(isPresented: $showCheckIn) { CheckInSheet().environmentObject(coach) }
        .confirmationDialog("Adjust today", isPresented: $adjusting, titleVisibility: .visible) {
            Button("Short on time: 30 minutes") { coach.adjustToday(.shortOnTime(minutes: 30)) }
            Button("Short on time: 45 minutes") { coach.adjustToday(.shortOnTime(minutes: 45)) }
            Button("Tired or sore: go easier") { coach.adjustToday(.tired) }
            Button("Hot or humid: run by heart rate") { coach.adjustToday(.hot) }
            Button("Feeling ill: rest today", role: .destructive) { coach.adjustToday(.ill) }
        } message: {
            Text("The rest of the plan stays as it is. Below the neck and mild, an easy run is usually fine; a fever or chest symptoms mean rest.")
        }
        .sheet(isPresented: $showNiggle) { NiggleSheet().environmentObject(coach) }
        .fullScreenCover(isPresented: $phoneRun) { PhoneRunView().environmentObject(coach) }
        .alert("Start on watch", isPresented: Binding(get: { startMessage != nil }, set: { if !$0 { startMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(startMessage ?? "") }
    }

    /// The day's headline: today's session on the sunrise, readiness beside it.
    private var hero: some View {
        let s = coach.session(day: today)
        let r = coach.book.readiness()
        let title: String = {
            guard let s else { return "Rest day" }
            if s.isRunWalk { return "Run-walk · \(coach.book.rung.label)" }
            return s.displayName(miles: coach.miles)
        }()
        return VStack(alignment: .leading, spacing: 10) {
            Text(Date().formatted(.dateTime.weekday(.wide).month(.wide).day()).uppercased())
                .font(.caption.weight(.bold)).tracking(1.2).foregroundStyle(Theme.inkDeep.opacity(0.7))
            Text(title).font(Theme.display(30, .heavy)).foregroundStyle(Theme.inkDeep)
                .lineLimit(2).minimumScaleFactor(0.7)
            HStack(spacing: 8) {
                if let m = s?.minutes, s?.isRun == true { chip("\(Int(m)) min") }
                if s?.isRunWalk == true { chip("cap \(Int(coach.outgoingPlan.ceilingBpm)) bpm") }
                else if let c = s?.hrCeilingBpm { chip("Zone 2 · under \(Int(c))") }
                if r.band != .unknown { chip("readiness \(r.score)") }
            }
            if let s, s.isRun, coach.isDone(day: today) == false {
                if s.isRunWalk || s.workout == nil {
                    Button {
                        starting = true
                        Task {
                            let err = await coach.startOnWatch()
                            starting = false
                            if err == nil {
                                let pl = coach.outgoingPlan
                                LiveRun.start(.init(phase: pl.warmupMin > 0 ? "warmup" : "run", rep: pl.warmupMin > 0 ? 0 : 1, reps: pl.reps,
                                                    blockEnds: Date().addingTimeInterval(pl.warmupMin > 0 ? pl.warmupMin * 60 : pl.runMin * 60),
                                                    hr: nil, distanceM: 0, ceiling: Int(pl.ceilingBpm), floor: Int(pl.floorBpm), miles: coach.miles))
                            }
                            startMessage = err ?? "Zone Two is opening on your watch with \(coach.outgoingPlan.summary). Tap Start there."
                        }
                    } label: {
                        Label(starting ? "Opening on the watch…" : "Start on watch", systemImage: "applewatch.radiowaves.left.and.right")
                            .font(Theme.display(17, .bold)).foregroundStyle(Theme.sand)
                            .padding(.horizontal, 18).padding(.vertical, 12)
                            .background(Capsule().fill(Theme.inkDeep))
                    }
                    .buttonStyle(.plain)
                    .disabled(starting)
                    Button { phoneRun = true } label: {
                        Label("No Apple Watch? Run with iPhone", systemImage: "iphone.radiowaves.left.and.right")
                            .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.inkDeep)
                    }
                    .buttonStyle(.plain)
                } else if let plan = coach.plan, let monday = plan.weekStart(coach.position.phase, coach.position.week) {
                    NavigationLink {
                        WorkoutDetailView(session: s, phase: coach.position.phase, week: coach.position.week,
                                          date: Calendar.current.date(byAdding: .day, value: s.day, to: monday) ?? Date())
                    } label: {
                        Label("See the steps", systemImage: "list.number")
                            .font(Theme.display(17, .bold)).foregroundStyle(Theme.sand)
                            .padding(.horizontal, 18).padding(.vertical, 12)
                            .background(Capsule().fill(Theme.inkDeep))
                    }
                    .buttonStyle(.plain)
                }
            } else if coach.isDone(day: today) {
                Label("Done. Nice work.", systemImage: "checkmark.seal.fill").font(Theme.display(17, .bold)).foregroundStyle(Theme.inkDeep)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).fill(s?.isRun == true ? AnyShapeStyle(Theme.sunrise) : AnyShapeStyle(Theme.sand)))
        .padding(.horizontal, 16)
    }

    private func chip(_ t: String) -> some View {
        Text(t).font(.caption.weight(.semibold)).foregroundStyle(Theme.inkDeep)
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(Capsule().fill(Theme.inkDeep.opacity(0.1)))
    }

    private func planGoalCard(_ meta: PlanMeta) -> some View {
        let toGo = Calendar.current.dateComponents([.day], from: Calendar.current.startOfDay(for: Date()), to: Calendar.current.startOfDay(for: meta.raceDate)).day ?? 0
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text("\(max(0, toGo))").font(Theme.display(34, .heavy))
                Text("days to \(meta.request.goal == .startRunning ? "the end of the plan" : "race day")").foregroundStyle(Theme.muted)
            }
            if let p = meta.paces, let d = meta.request.goal.distanceM, meta.request.recentRace != nil {
                Text("Predicted today: \(TrainingPaces.clock(Daniels.raceSeconds(vdot: p.vdot, distanceM: d)))").font(.subheadline)
            }
        }
    }

    private var weekHeader: String {
        let p = coach.position
        let label = coach.plan?.phase(p.phase)?.label ?? p.phase
        if coach.hasBuiltPlan {
            return "Week \(coach.absoluteWeek(p.phase, p.week)) · \(label)" + (coach.week()?.cutback == true ? " · lighter week" : "")
        }
        return "\(label) · week \(p.week)" + (coach.week()?.cutback == true ? " · cutback" : "")
    }

    private var weekStrip: some View {
        HStack(spacing: 4) {
            ForEach(0..<7, id: \.self) { d in
                let s = coach.session(day: d)
                Button { selected = d } label: {
                    VStack(spacing: 3) {
                        Text(dayLetters[d]).font(.caption2.weight(d == today ? .bold : .regular))
                        Image(systemName: coach.isDone(day: d) ? "checkmark.circle.fill" : (s?.symbol ?? "circle.dashed"))
                            .font(.system(size: 17))
                            .foregroundStyle(coach.isDone(day: d) ? Theme.good : (s?.isRun == true ? .primary : Theme.muted))
                        Text(s?.shortName ?? "—").font(.system(size: 9)).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: Theme.Radius.tile, style: .continuous).fill(d == selected ? Theme.coral.opacity(0.18) : .clear))
                    .overlay(RoundedRectangle(cornerRadius: Theme.Radius.tile, style: .continuous).stroke(d == today ? Theme.coral : .clear, lineWidth: 1))
                }
                .buttonStyle(.plain)
            }
        }
    }

    @ViewBuilder
    private func sessionCard(_ s: PlanSession) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label(s.isRunWalk ? "Run-walk: \(coach.book.rung.label)" : s.title, systemImage: s.symbol)
                    .font(.title3.bold())
                Spacer()
                if let m = s.minutes { Text("\(Int(m)) min").foregroundStyle(Theme.muted) }
            }
            if s.isRunWalk {
                Text("Step \(coach.book.state.ladder.rung + 1) of \(Ladder.rungs.count) · ceiling \(Int(coach.outgoingPlan.ceilingBpm)) · walks to \(Int(coach.outgoingPlan.floorBpm)) · warm-up \(RunPlan.minutesText(coach.book.state.profile.warmupMin)) min")
                    .font(.subheadline)
            }
            if let st = s.structure, !st.isEmpty {
                DisclosureGroup("What to do") {
                    Text(st.replacingOccurrences(of: "; ", with: "\n• ")).font(.footnote)
                }
                .font(.subheadline)
            }
        }
        if s.isRun, !s.isRunWalk, s.workout != nil, let plan = coach.plan, let monday = plan.weekStart(coach.position.phase, coach.position.week) {
            NavigationLink {
                WorkoutDetailView(session: s, phase: coach.position.phase, week: coach.position.week,
                                  date: Calendar.current.date(byAdding: .day, value: s.day, to: monday) ?? Date())
            } label: { Label("Steps, paces and Send to Apple Watch", systemImage: "applewatch.and.arrow.forward") }
        } else if s.isRun {
            Button {
                starting = true
                Task {
                    let err = await coach.startOnWatch()
                    starting = false
                    startMessage = err ?? "Zone Two is opening on your watch with \(coach.outgoingPlan.summary). Tap Start there."
                }
            } label: {
                Label(starting ? "Opening on the watch…" : "Start on watch", systemImage: "applewatch.radiowaves.left.and.right")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .disabled(starting)
        }
        Toggle(isOn: Binding(get: { coach.isDone(day: selected) }, set: { _ in coach.toggleDone(day: selected) })) {
            Text("Done")
        }
    }

    private var readinessCard: some View {
        let r = coach.book.readiness()
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(bandText(r.band)).font(.headline).foregroundStyle(bandColor(r.band))
                Spacer()
                if r.band != .unknown { Text("\(r.score)").font(.title2.bold().monospacedDigit()) }
            }
            Text(r.band.advice).font(.subheadline)
            ForEach(r.reasons, id: \.self) { Text("• " + $0).font(.footnote).foregroundStyle(Theme.muted) }
            if let o = r.override { Text("Because: \(o)").font(.footnote).foregroundStyle(Theme.muted) }
            Button(coach.checkedInToday ? "Update this morning's check-in" : "Morning check-in (30 s)") { showCheckIn = true }
            Text(coach.healthStatus).font(.caption2).foregroundStyle(Theme.muted)
        }
    }

    private var lightCard: some View {
        let lw = coach.book.lightWhy()
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Circle().fill(lw.light == .green ? Theme.good : lw.light == .amber ? Theme.caution : Theme.bad).frame(width: 12, height: 12)
                Text(lw.light == .green ? "Fast track: one good run moves a step"
                     : lw.light == .amber ? "Steady track: two good runs in a row, six days apart"
                     : "Holding: no step up until this clears").font(.subheadline.weight(.semibold))
            }
            ForEach(lw.why, id: \.self) { Text("• " + $0).font(.footnote).foregroundStyle(Theme.muted) }
        }
    }

    private var goalCard: some View {
        let rung = coach.book.state.ladder.rung
        let goal = GoalEstimate.goalRung
        return VStack(alignment: .leading, spacing: 6) {
            ProgressView(value: Double(min(rung, goal)), total: Double(goal)) {
                Text(rung >= goal ? "Thirty minutes continuous: the Foundation gate" : "Step \(rung + 1) of \(goal + 1) to 30 minutes continuous")
                    .font(.subheadline)
            }
            if let d = GoalEstimate.dates(fromRung: rung) {
                Text("Earliest, every run going well: \(d.fast.formatted(.dateTime.month(.abbreviated).day())). On the steady track: \(d.steady.formatted(.dateTime.month(.abbreviated).day())).")
                    .font(.footnote).foregroundStyle(Theme.muted)
            }
        }
    }

    private func bandText(_ b: ReadinessBand) -> String {
        switch b {
        case .primed: return "Primed"
        case .normal: return "Normal"
        case .suppressed: return "Suppressed"
        case .strained: return "Strained"
        case .unknown: return "Readiness: building a baseline"
        }
    }

    private func bandColor(_ b: ReadinessBand) -> Color {
        switch b {
        case .primed, .normal: return Theme.good
        case .suppressed: return Theme.caution
        case .strained: return Theme.bad
        case .unknown: return .secondary
        }
    }
}

/// Hooper-style morning check: soreness, fatigue, stress (1 very good ... 7 very bad), illness, and
/// sleep if Health has none.
struct CheckInSheet: View {
    @EnvironmentObject var coach: CoachStore
    @Environment(\.dismiss) private var dismiss
    @State private var soreness = 2
    @State private var fatigue = 2
    @State private var stress = 2
    @State private var ill = false
    @State private var sleep = 7.5
    @State private var enterSleep = false

    var body: some View {
        NavigationStack {
            Form {
                Section(footer: Text("1 is very good, 7 is very bad. Above 3 lowers today's score; 6 or 7 is flagged.")) {
                    Stepper("Soreness \(soreness)", value: $soreness, in: 1...7)
                    Stepper("Tiredness \(fatigue)", value: $fatigue, in: 1...7)
                    Stepper("Stress \(stress)", value: $stress, in: 1...7)
                    Toggle("Feeling ill", isOn: $ill)
                }
                Section(footer: Text("Only if the watch did not record last night's sleep.")) {
                    Toggle("Enter sleep myself", isOn: $enterSleep)
                    if enterSleep { Stepper(String(format: "Slept %.1f h", sleep), value: $sleep, in: 0...14, step: 0.5) }
                }
            }
            .navigationTitle("Morning check-in")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        coach.checkIn(soreness: soreness, fatigue: fatigue, stress: stress, illness: ill,
                                      sleepHours: enterSleep ? sleep : nil)
                        dismiss()
                    }
                }
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
    }
}

struct NiggleSheet: View {
    @EnvironmentObject var coach: CoachStore
    @Environment(\.dismiss) private var dismiss
    @State private var site = "left shin"
    @State private var level = 2
    @State private var timing = PainTiming.afterRun
    @State private var focal = false
    @State private var worse = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Where") {
                    Picker("Site", selection: $site) {
                        ForEach(Niggles.commonSites, id: \.self) { Text($0) }
                    }
                    TextField("or type it", text: $site)
                }
                Section("How bad") {
                    Stepper("\(level) / 10", value: $level, in: 0...10)
                    Picker("When", selection: $timing) {
                        Text("During the run").tag(PainTiming.duringRun)
                        Text("After the run").tag(PainTiming.afterRun)
                        Text("Next morning").tag(PainTiming.nextMorning)
                        Text("All the time").tag(PainTiming.allTime)
                    }
                    Toggle("One specific point I can press on", isOn: $focal)
                    Toggle("Got worse as the run went on", isOn: $worse)
                }
            }
            .navigationTitle("Log a niggle")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Log it") {
                        coach.logPain(PainEntry(day: CoachBook.day(Date()), site: site.trimmingCharacters(in: .whitespaces).lowercased(),
                                                level: level, timing: timing, focal: focal, worsensDuringRun: worse))
                        dismiss()
                    }
                    .disabled(site.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
    }
}

/// The last run in one line: its name, then distance, time and average heart rate.
struct LastRunRow: View {
    let session: CompactSession
    let miles: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(RunLook.title(session)).font(.headline).foregroundStyle(Theme.ink)
            HStack(spacing: 14) {
                Text(miles ? AppInfo.fmtMiles(Double(session.stats.distanceM)) + " mi" : String(format: "%.2f km", Double(session.stats.distanceM) / 1000))
                Text(AppInfo.fmtClock(Double(session.stats.durationS)))
                if let h = session.stats.avgHr { Label("\(h)", systemImage: "heart.fill").foregroundStyle(Theme.coral) }
            }
            .font(.subheadline.weight(.semibold)).monospacedDigit().foregroundStyle(Theme.muted)
        }
        .padding(.vertical, 2)
    }
}
