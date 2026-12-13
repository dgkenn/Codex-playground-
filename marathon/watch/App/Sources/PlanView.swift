// The Plan tab. A plan built in the app (onboarding): this week by date, browse other weeks, move,
// skip and complete sessions, each workout's steps with your paces, sending workouts to the Apple
// Watch, race predictions and recalibrating paces. The engine's bundled plan keeps the older view.

import SwiftUI
import CoachCore

struct PlanView: View {
    @EnvironmentObject var coach: CoachStore
    @State private var showBuilder = false

    var body: some View {
        Group {
            if coach.hasBuiltPlan { BuiltPlanView(showBuilder: $showBuilder) } else { EnginePlanView(showBuilder: $showBuilder) }
        }
        .fullScreenCover(isPresented: $showBuilder) { OnboardingView().environmentObject(coach) }
    }
}

struct BuiltPlanView: View {
    @EnvironmentObject var coach: CoachStore
    @Binding var showBuilder: Bool
    @State private var offset = 0
    @State private var sending = false
    @State private var message: String?
    @State private var showFitness = false
    @State private var editing = false
    @State private var picking: PickTarget?
    @State private var unavailable = false
    private let days = ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"]

    struct PickTarget: Identifiable {
        let phase: String
        let week: Int
        let day: Int
        let current: PlanSession?
        var id: String { "\(phase)|\(week)|\(day)" }
    }

    private var here: (phase: String, week: Int, abs: Int) {
        let base = coach.absoluteWeek(coach.position.phase, coach.position.week)
        let target = max(1, min(coach.plan?.totalWeeks ?? 1, base + offset))
        var n = 0
        for ph in coach.plan?.phases ?? [] {
            if target <= n + ph.weeks.count { return (ph.phase, target - n, target) }
            n += ph.weeks.count
        }
        return (coach.position.phase, coach.position.week, base)
    }

    var body: some View {
        let h = here
        List {
            if let plan = coach.plan, let meta = plan.meta, let ph = plan.phase(h.phase), h.week <= ph.weeks.count {
                let w = ph.weeks[h.week - 1]
                let monday = plan.weekStart(h.phase, h.week) ?? Date()
                Section { header(plan: plan, meta: meta) }
                    .listRowBackground(Color.clear).listRowInsets(EdgeInsets())
                if offset == 0 { ResponseCard() }
                if offset == 0, meta.request.goal.distanceM != nil {
                    Section {
                        NavigationLink { RacePlanView() } label: { Label("Race-day plan, paced by heart", systemImage: "flag.checkered") }
                    }
                }
                if offset == 0, let review = coach.lastWeekReview {
                    Section {
                        Label(review.text, systemImage: "heart.text.square").font(.subheadline)
                        Button { coach.rebuildFromHere() } label: { Label("Rebuild from this week", systemImage: "arrow.triangle.2.circlepath") }
                    }
                }
                Section {
                    HStack {
                        Button { offset -= 1 } label: { Image(systemName: "chevron.left") }.disabled(h.abs <= 1)
                        Spacer()
                        VStack(spacing: 2) {
                            Text("Week \(h.abs) · \(ph.label)").font(Theme.display(17, .bold))
                            Text(monday.formatted(.dateTime.month(.abbreviated).day()) + (w.km.map { " · " + dist($0) } ?? "") + (w.cutback == true ? " · lighter" : ""))
                                .font(.subheadline).foregroundStyle(Theme.muted)
                        }
                        Spacer()
                        Button { offset += 1 } label: { Image(systemName: "chevron.right") }.disabled(h.abs >= plan.totalWeeks)
                    }
                    .buttonStyle(.borderless)
                    if let f = w.focus { Text(f).font(.subheadline) }
                    if offset != 0 { Button("Back to this week") { offset = 0 } }
                    Button { coach.holidayWeek(phase: h.phase, week: h.week) } label: {
                        Label("Holiday or travel: make this week light", systemImage: "airplane")
                    }
                    .font(.subheadline)
                    if offset == 0 {
                        Button { unavailable = true } label: { Label("Can't run some days this week?", systemImage: "calendar.badge.minus") }
                            .font(.subheadline)
                    }
                }
                Section {
                    ForEach(w.sessions, id: \.day) { s in
                        NavigationLink {
                            WorkoutDetailView(session: s, phase: h.phase, week: h.week, date: Calendar.current.date(byAdding: .day, value: s.day, to: monday) ?? monday)
                        } label: {
                            SessionRow(session: s, date: Calendar.current.date(byAdding: .day, value: s.day, to: monday) ?? monday,
                                       done: offset == 0 && coach.isDone(day: s.day), skipped: coach.isSkipped(phase: h.phase, week: h.week, day: s.day))
                        }
                        .contextMenu { sessionMenu(s, phase: h.phase, week: h.week) }
                        .swipeActions(edge: .leading) {
                            Button("Change") { picking = PickTarget(phase: h.phase, week: h.week, day: s.day, current: s) }.tint(Theme.coral)
                        }
                        .swipeActions(edge: .trailing) {
                            Button(coach.isSkipped(phase: h.phase, week: h.week, day: s.day) ? "Unskip" : "Skip") {
                                coach.toggleSkip(phase: h.phase, week: h.week, day: s.day)
                            }.tint(Theme.muted)
                        }
                    }
                    ForEach((0..<7).filter { d in !w.sessions.contains { $0.day == d } }, id: \.self) { d in
                        Button { picking = PickTarget(phase: h.phase, week: h.week, day: d, current: nil) } label: {
                            Label("Add something on \(days[d])", systemImage: "plus.circle").font(.subheadline)
                        }
                    }
                } footer: {
                    Text("Touch and hold to move or change a session; swipe right to change it, left to skip.")
                }
                PlanShapeSection()
                if WatchWorkouts.supported {
                    Section {
                        Button {
                            sending = true
                            Task {
                                let n = await WatchWorkouts.scheduleWeek(w, starting: monday) { coach.isSkipped(phase: h.phase, week: h.week, day: $0) }
                                await MainActor.run {
                                    sending = false
                                    message = n < 0 ? "Allow Zone Two to add workouts in the Workout app to send them." : n == 0 ? "Nothing left to send this week (run/walk days run in Zone Two's own watch app)." : "\(n) workout\(n == 1 ? "" : "s") sent to your Apple Watch's Workout app, each on its day."
                                }
                            }
                        } label: { Label(sending ? "Sending…" : "Send this week to Apple Watch", systemImage: "applewatch.and.arrow.forward") }
                            .disabled(sending)
                        if let m = message { Text(m).font(.footnote).foregroundStyle(Theme.muted) }
                    }
                }
                if let paces = meta.paces { pacesSection(paces) }
                Section {
                    Button { editing = true } label: { Label("Edit plan: days, times, sessions, goal", systemImage: "slider.horizontal.3") }
                    Button { showFitness = true } label: { Label("Update fitness from a race or time trial", systemImage: "stopwatch") }
                    NavigationLink { PhasesView() } label: { Label("The whole plan", systemImage: "list.bullet.rectangle") }
                    NavigationLink { CoachView() } label: { Label("Run/walk ladder and limits", systemImage: "stairs") }
                    Button { showBuilder = true } label: { Label("Build a new plan", systemImage: "arrow.triangle.2.circlepath") }
                }
            }
        }
        .dawnList()
        .navigationTitle("Plan")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { editing = true } label: { Label("Edit plan", systemImage: "slider.horizontal.3") }
            }
        }
        .sheet(isPresented: $showFitness) { FitnessResultSheet().environmentObject(coach) }
        .sheet(isPresented: $editing) {
            if let r = coach.plan?.meta?.request { PlanEditorView(request: r).environmentObject(coach) }
        }
        .sheet(isPresented: $unavailable) { UnavailableDaysSheet().environmentObject(coach) }
        .sheet(item: $picking) { t in
            SessionPicker(current: t.current, phase: t.phase, week: t.week, day: t.day).environmentObject(coach)
        }
    }

    private func header(plan: TrainingPlan, meta: PlanMeta) -> some View {
        let toGo = Calendar.current.dateComponents([.day], from: Calendar.current.startOfDay(for: Date()), to: Calendar.current.startOfDay(for: meta.raceDate)).day ?? 0
        return VStack(alignment: .leading, spacing: 10) {
            Text(meta.request.goal.label.uppercased()).font(.caption.weight(.bold)).tracking(1.2).foregroundStyle(Theme.sand.opacity(0.8))
            HStack(alignment: .firstTextBaseline) {
                Text(toGo > 0 ? "\(toGo)" : "Today").font(Theme.display(52, .heavy))
                if toGo > 0 { Text(toGo == 1 ? "day to go" : "days to go").font(Theme.display(18, .semibold)) }
            }
            .foregroundStyle(Theme.sand)
            Text(meta.raceDate.formatted(date: .complete, time: .omitted)).font(.subheadline).foregroundStyle(Theme.sand.opacity(0.75))
            ProgressView(value: Double(coach.absoluteWeek(coach.position.phase, coach.position.week)), total: Double(plan.totalWeeks))
                .tint(Theme.coral)
            Text("Week \(coach.absoluteWeek(coach.position.phase, coach.position.week)) of \(plan.totalWeeks)").font(.caption).foregroundStyle(Theme.sand.opacity(0.75))
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).fill(Theme.night))
        .overlay(alignment: .topTrailing) {
            Image(systemName: "heart.fill").font(.system(size: 34)).foregroundStyle(Theme.sunrise).padding(18)
        }
        .padding(.horizontal, 16)
    }

    @ViewBuilder
    private func sessionMenu(_ s: PlanSession, phase: String, week: Int) -> some View {
        Button("Change session…") { picking = PickTarget(phase: phase, week: week, day: s.day, current: s) }
        Menu("Move to…") {
            ForEach(0..<7, id: \.self) { d in
                if d != s.day { Button(days[d]) { coach.moveSession(phase: phase, week: week, from: s.day, to: d) } }
            }
        }
        Button(coach.isSkipped(phase: phase, week: week, day: s.day) ? "Unskip" : "Skip") { coach.toggleSkip(phase: phase, week: week, day: s.day) }
        if offset == 0 { Button(coach.isDone(day: s.day) ? "Not done" : "Mark done") { coach.toggleDone(day: s.day) } }
    }

    private func pacesSection(_ p: TrainingPaces) -> some View {
        let z = HrZones(rest: coach.book.state.profile.restingHr, max: coach.book.state.profile.hrMax)
        return Section {
            LabeledContent("Easy (Zone 2)", value: "\(Int(z.zone(2).lo))–\(Int(z.zoneTwoTop)) bpm · \(TrainingPaces.text(p.easyFast, miles: coach.miles))–\(TrainingPaces.text(p.easySlow, miles: coach.miles))")
            LabeledContent("Marathon", value: TrainingPaces.text(p.marathon, miles: coach.miles))
            LabeledContent("Tempo", value: TrainingPaces.text(p.threshold, miles: coach.miles))
            if p.intervalsAllowed { LabeledContent("Intervals", value: TrainingPaces.text(p.interval, miles: coach.miles)) }
            ForEach(p.predictions) { r in
                LabeledContent(r.name, value: TrainingPaces.clock(r.seconds)).foregroundStyle(Theme.muted)
            }
        } header: {
            Text("Your paces and predictions")
        } footer: {
            Text(String(format: "From a fitness score of %.1f (Daniels VDOT). Predictions assume the training for that distance.", p.vdot))
        }
    }

    private func dist(_ km: Double) -> String { coach.miles ? String(format: "%.1f mi", km / 1.609344) : String(format: "%.1f km", km) }
}

struct SessionRow: View {
    @EnvironmentObject var coach: CoachStore
    let session: PlanSession
    let date: Date
    let done: Bool
    let skipped: Bool

    var body: some View {
        HStack(spacing: 12) {
            VStack(spacing: 0) {
                Text(date.formatted(.dateTime.weekday(.abbreviated)).uppercased()).font(.caption2.weight(.bold)).foregroundStyle(Theme.muted)
                Text(date.formatted(.dateTime.day())).font(Theme.display(20, .bold))
            }
            .frame(width: 42)
            .foregroundStyle(Calendar.current.isDateInToday(date) ? Theme.coral : .primary)
            ZStack {
                Circle().fill(session.isRun ? AnyShapeStyle(Theme.sunrise) : AnyShapeStyle(Theme.muted.opacity(0.15))).frame(width: 34, height: 34)
                Image(systemName: done ? "checkmark" : session.symbol).font(.system(size: 15, weight: .bold))
                    .foregroundStyle(session.isRun ? Theme.inkDeep : Theme.muted)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(session.isRunWalk ? "Run-walk: \(coach.book.rung.label)" : session.displayName(miles: coach.miles))
                    .font(.body.weight(.semibold)).strikethrough(skipped)
                Text(detail).font(.caption).foregroundStyle(Theme.muted)
            }
            Spacer()
        }
        .opacity(skipped ? 0.45 : 1)
    }

    private var detail: String {
        var parts = [session.title]
        if let m = session.minutes { parts.append("~\(Int(m)) min") }
        if let k = session.km, session.isRun, !session.isRunWalk { parts.append(coach.miles ? String(format: "%.1f mi", k / 1.609344) : String(format: "%.1f km", k)) }
        return parts.joined(separator: " · ")
    }
}

struct WorkoutDetailView: View {
    @EnvironmentObject var coach: CoachStore
    let session: PlanSession
    let phase: String
    let week: Int
    let date: Date
    @State private var message: String?
    @State private var changing = false

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Text(date.formatted(.dateTime.weekday(.wide).month().day()).uppercased()).font(.caption.weight(.bold)).tracking(1).foregroundStyle(Theme.coral)
                    Text(session.isRunWalk ? "Run-walk: \(coach.book.rung.label)" : session.displayName(miles: coach.miles)).font(Theme.display(26, .heavy))
                    if let p = session.workout?.purpose ?? session.structure { Text(p).font(.subheadline).foregroundStyle(Theme.muted) }
                    HStack(spacing: 18) {
                        if let m = session.minutes { metric("\(Int(m))", "min") }
                        if let k = session.km, !session.isRunWalk { metric(coach.miles ? String(format: "%.1f", k / 1.609344) : String(format: "%.1f", k), coach.miles ? "mi" : "km") }
                        if let c = session.hrCeilingBpm { metric("\(Int(c))", "bpm cap") }
                    }
                    .padding(.top, 4)
                }
                .padding(.vertical, 6)
            }
            if session.isRunWalk {
                Section("Your step") {
                    Text(coach.outgoingPlan.summary)
                    Text("Run blocks end at your ceiling or the clock; walks end when heart rate settles. Start it from Today → Start on watch.")
                        .font(.footnote).foregroundStyle(Theme.muted)
                }
            }
            if let w = session.workout {
                Section("Steps") {
                    ForEach(Array(w.blocks.enumerated()), id: \.offset) { _, b in
                        if b.repeats > 1 {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("\(b.repeats) ×").font(Theme.display(18, .heavy)).foregroundStyle(Theme.coral)
                                ForEach(Array(b.steps.enumerated()), id: \.offset) { _, st in stepRow(st) }
                            }
                        } else {
                            ForEach(Array(b.steps.enumerated()), id: \.offset) { _, st in stepRow(st) }
                        }
                    }
                }
                if WatchWorkouts.supported {
                    Section {
                        Button {
                            Task {
                                let ok = await WatchWorkouts.authorize()
                                let sent = ok ? await WatchWorkouts.schedule(session, on: date) : false
                                await MainActor.run { message = sent ? "On your Apple Watch: Workout app → scroll to Custom, on \(date.formatted(.dateTime.weekday(.wide)))." : "Allow Zone Two to add workouts to the Workout app, then try again." }
                            }
                        } label: { Label("Send to Apple Watch", systemImage: "applewatch.and.arrow.forward") }
                        if let m = message { Text(m).font(.footnote).foregroundStyle(Theme.muted) }
                    } footer: {
                        Text("The watch's Workout app guides each step and taps you when you drift off pace or heart rate. The run comes back into Zone Two from Health.")
                    }
                }
            }
            Section {
                Button { changing = true } label: { Label("Change this session", systemImage: "arrow.left.arrow.right") }
                Menu {
                    ForEach(0..<7, id: \.self) { d in
                        if d != session.day {
                            Button(["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"][d]) {
                                coach.moveSession(phase: phase, week: week, from: session.day, to: d)
                            }
                        }
                    }
                } label: { Label("Move to another day", systemImage: "calendar") }
                Button(coach.isSkipped(phase: phase, week: week, day: session.day) ? "Unskip" : "Skip this session") {
                    coach.toggleSkip(phase: phase, week: week, day: session.day)
                }
                if phase == coach.position.phase && week == coach.position.week {
                    Toggle("Done", isOn: Binding(get: { coach.isDone(day: session.day) }, set: { _ in coach.toggleDone(day: session.day) }))
                }
            }
        }
        .dawnList()
        .navigationTitle(session.title)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $changing) {
            SessionPicker(current: session, phase: phase, week: week, day: session.day).environmentObject(coach)
        }
    }

    private func metric(_ v: String, _ unit: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(v).font(Theme.display(22, .bold))
            Text(unit.uppercased()).font(.caption2.weight(.semibold)).foregroundStyle(Theme.muted)
        }
    }

    private func stepRow(_ st: CoachCore.WorkoutStep) -> some View {
        HStack(alignment: .top, spacing: 10) {
            RoundedRectangle(cornerRadius: Theme.Radius.bar, style: .continuous).fill(color(st.kind)).frame(width: 4)
            Text(st.text(miles: coach.miles)).font(.subheadline)
        }
    }

    private func color(_ k: StepKind) -> Color {
        switch k {
        case .work: return Theme.coral
        case .recovery: return Theme.sky
        case .warmup, .cooldown: return Theme.sky
        case .steady: return Theme.good
        }
    }
}

/// A race or time-trial result resets the paces from this week on.
struct FitnessResultSheet: View {
    @EnvironmentObject var coach: CoachStore
    @Environment(\.dismiss) private var dismiss
    @State private var distance = 5000.0
    @State private var h = 0
    @State private var m = 28
    @State private var s = 0
    @State private var result: String?

    var body: some View {
        NavigationStack {
            Form {
                Picker("Distance", selection: $distance) {
                    Text("1 mile").tag(1609.344); Text("5K").tag(5000.0); Text("10K").tag(10000.0)
                    Text("Half").tag(21097.5); Text("Marathon").tag(42195.0)
                }
                Stepper("\(h) h", value: $h, in: 0...6)
                Stepper("\(m) min", value: $m, in: 0...59)
                Stepper("\(s) s", value: $s, in: 0...59, step: 5)
                let secs = Double(h * 3600 + m * 60 + s)
                if secs > 0 {
                    Text(String(format: "Fitness score %.1f", Daniels.vdot(distanceM: distance, seconds: secs)))
                }
                Button("Update my paces") { result = coach.updateFitness(RecentRace(distanceM: distance, seconds: secs)) }
                    .disabled(secs <= 0)
                if let r = result { Text(r).foregroundStyle(Theme.muted) }
            }
            .navigationTitle("A recent result")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

/// The engine's bundled plan (no dates): the earlier week-by-week view.
struct EnginePlanView: View {
    @EnvironmentObject var coach: CoachStore
    @Binding var showBuilder: Bool
    private let days = ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"]

    var body: some View {
        List {
            Section {
                Button { showBuilder = true } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Build your own plan").font(Theme.display(20, .bold)).foregroundStyle(Theme.sand)
                        Text("A goal, a date, your days: Zone Two builds it and adapts it.").font(.subheadline).foregroundStyle(Theme.sand.opacity(0.8))
                    }
                    .padding(18).frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).fill(Theme.night))
                }
                .buttonStyle(.plain)
            }
            .listRowBackground(Color.clear).listRowInsets(EdgeInsets())
            if let plan = coach.plan, let w = coach.week() {
                let p = coach.position
                Section {
                    HStack {
                        Button { coach.setWeek(phase: p.phase, week: p.week - 1) } label: { Image(systemName: "chevron.left") }
                            .disabled(p.week <= 1)
                        Spacer()
                        VStack {
                            Text(plan.phase(p.phase)?.label ?? p.phase).font(.headline)
                            Text("Week \(p.week) of \(plan.phase(p.phase)?.weeks.count ?? 0)" + (w.cutback == true ? " · cutback" : ""))
                                .font(.subheadline).foregroundStyle(Theme.muted)
                        }
                        Spacer()
                        Button { coach.nextWeek() } label: { Image(systemName: "chevron.right") }
                    }
                    .buttonStyle(.borderless)
                    if let f = w.focus { Text(f).font(.subheadline) }
                    ForEach(w.notes ?? [], id: \.self) { Text($0).font(.footnote).foregroundStyle(Theme.muted) }
                }
                Section("This week") {
                    ForEach(w.sessions, id: \.day) { s in
                        NavigationLink { SessionDetail(session: s, dayName: days[s.day]) } label: {
                            HStack {
                                Image(systemName: coach.isDone(day: s.day) ? "checkmark.circle.fill" : s.symbol)
                                    .foregroundStyle(coach.isDone(day: s.day) ? Theme.good : Theme.coral)
                                    .frame(width: 26)
                                VStack(alignment: .leading) {
                                    Text(days[s.day]).font(.caption).foregroundStyle(Theme.muted)
                                    Text(s.isRunWalk ? "Run-walk: \(coach.book.rung.label)" : s.title)
                                }
                                Spacer()
                                if let m = s.minutes { Text("\(Int(m)) min").foregroundStyle(Theme.muted).monospacedDigit() }
                            }
                        }
                    }
                }
                Section {
                    NavigationLink("Run/walk ladder and limits") { CoachView() }
                    NavigationLink("The whole plan") { PhasesView() }
                }
            } else {
                Text("The plan could not be read.").foregroundStyle(Theme.muted)
            }
        }
        .dawnList()
        .navigationTitle("Plan")
    }
}

struct SessionDetail: View {
    @EnvironmentObject var coach: CoachStore
    let session: PlanSession
    let dayName: String

    var body: some View {
        List {
            Section {
                Label(session.title, systemImage: session.symbol).font(.title3.bold())
                if let m = session.minutes { LabeledContent("Time", value: "\(Int(m)) min") }
                if let km = session.km { LabeledContent("Distance", value: String(format: "%.1f km", km)) }
                if let c = session.hrCeilingBpm { LabeledContent("Heart-rate ceiling (plan)", value: "\(Int(c))") }
                if session.isRunWalk {
                    LabeledContent("Your step", value: coach.book.plan.summary)
                    Text("Run/walk days run your ladder step, which moves on evidence; the plan's text was written in advance.")
                        .font(.footnote).foregroundStyle(Theme.muted)
                }
            }
            if let st = session.structure, !st.isEmpty {
                Section("What to do") {
                    ForEach(st.components(separatedBy: "; "), id: \.self) { Text($0).font(.subheadline) }
                }
            }
            Section {
                Toggle("Done", isOn: Binding(get: { coach.isDone(day: session.day) }, set: { _ in coach.toggleDone(day: session.day) }))
            }
        }
        .navigationTitle(dayName)
    }
}

struct PhasesView: View {
    @EnvironmentObject var coach: CoachStore

    var body: some View {
        List {
            ForEach(coach.plan?.phases ?? [], id: \.phase) { ph in
                Section {
                    if let g = ph.gateNote { Text(g).font(.footnote).foregroundStyle(Theme.muted) }
                    ForEach(Array(ph.weeks.enumerated()), id: \.offset) { i, w in
                        NavigationLink {
                            WeekDetail(phase: ph, index: i)
                        } label: {
                            HStack {
                                Text("Week \(i + 1)").fontWeight(coach.position.phase == ph.phase && coach.position.week == i + 1 ? .bold : .regular)
                                if w.cutback == true { Text("cutback").font(.caption).foregroundStyle(Theme.muted) }
                                Spacer()
                                if coach.position.phase == ph.phase && coach.position.week == i + 1 {
                                    Text("now").font(.caption.bold()).foregroundStyle(Theme.good)
                                }
                            }
                        }
                    }
                } header: {
                    Text(ph.label)
                }
            }
        }
        .navigationTitle("The whole plan")
    }
}

struct WeekDetail: View {
    @EnvironmentObject var coach: CoachStore
    let phase: PlanPhase
    let index: Int
    private let days = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]

    var body: some View {
        let w = phase.weeks[index]
        List {
            if let f = w.focus { Section { Text(f) } }
            Section("Sessions") {
                ForEach(w.sessions, id: \.day) { s in
                    HStack {
                        Text(days[s.day]).frame(width: 36, alignment: .leading).foregroundStyle(Theme.muted)
                        Image(systemName: s.symbol).frame(width: 24)
                        Text(s.title)
                        Spacer()
                        if let m = s.minutes { Text("\(Int(m))′").foregroundStyle(Theme.muted) }
                    }
                }
            }
            Section {
                Button("Make this the current week") { coach.setWeek(phase: phase.phase, week: index + 1) }
            }
        }
        .navigationTitle("\(phase.label) · week \(index + 1)")
    }
}
