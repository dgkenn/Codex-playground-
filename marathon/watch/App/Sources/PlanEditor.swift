// Everything about the plan the runner can change, in one place: goal, date, goal time, days, time
// limits, which sessions, walk breaks, Zone 2 cap, recovery rhythm, taper. Changes rebuild the plan
// from this week (same race; volume from what was really run), previewed before they apply.

import SwiftUI
import CoachCore

/// The fine-tuning sections, bound to PlanOptions (used by the editor and by onboarding).
struct PlanOptionsForm: View {
    @Binding var options: PlanOptions
    let goal: RaceGoal
    let runDays: [Int]
    let longRunDay: Int
    let zoneTwoTop: Double
    private let dayNames = ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"]

    var body: some View {
        if goal.distanceM != nil {
            Section {
                Toggle("Train for a finish time", isOn: Binding(get: { options.goalTimeS != nil },
                                                                set: { options.goalTimeS = $0 ? defaultGoal : nil }))
                if let g = options.goalTimeS {
                    Stepper("Goal \(TrainingPaces.clock(g))", value: Binding(get: { g }, set: { options.goalTimeS = $0 }),
                            in: 600...28_800, step: goal == .marathon ? 60 : 15)
                }
            } header: { Text("Goal time") } footer: {
                Text("Race-pace sessions use your goal pace. Easy days stay easy whatever the goal.")
            }
        }

        Section {
            Picker("Hard sessions a week", selection: Binding(get: { options.qualityPerWeek ?? -1 }, set: { options.qualityPerWeek = $0 < 0 ? nil : $0 })) {
                Text("Plan decides").tag(-1); Text("None").tag(0); Text("One").tag(1); Text("Two").tag(2)
            }
            ForEach(PlanOptions.avoidable, id: \.type) { a in
                Toggle(a.label, isOn: Binding(get: { !options.avoid.contains(a.type) }, set: { on in
                    options.avoid.removeAll { $0 == a.type }
                    if !on { options.avoid.append(a.type) }
                }))
            }
            Toggle("Time trials to reset paces", isOn: $options.timeTrials)
        } header: { Text("Sessions") } footer: {
            Text("Leave out what you can't or won't do (no hills nearby, no track): the plan puts in the nearest thing you will.")
        }

        Section {
            Toggle("Walk breaks in easy and long runs", isOn: $options.walkBreaks)
            if options.walkBreaks {
                Stepper("Run \(RunPlan.minutesText(options.walkBreakRunMin)) min", value: $options.walkBreakRunMin, in: 1...15, step: 0.5)
                Stepper("Walk \(RunPlan.minutesText(options.walkBreakWalkMin)) min", value: $options.walkBreakWalkMin, in: 0.5...5, step: 0.5)
            }
            Toggle("My own Zone 2 limit", isOn: Binding(get: { options.easyHrCap != nil }, set: { options.easyHrCap = $0 ? zoneTwoTop : nil }))
            if let cap = options.easyHrCap {
                Stepper("Easy runs under \(Int(cap)) bpm", value: Binding(get: { cap }, set: { options.easyHrCap = $0 }), in: 110...185)
            }
        } header: { Text("How easy runs feel") } footer: {
            Text("Run/walk all the way to the finish line is a proven method, not a fallback. Zone 2 here is \(Int(zoneTwoTop)) bpm from your age and resting heart rate; set your own if a test or the talk test says otherwise.")
        }

        Section {
            Picker("Longest long run", selection: Binding(get: { options.longRunMaxMinutes ?? 0 }, set: { options.longRunMaxMinutes = $0 == 0 ? nil : $0 })) {
                Text("No limit").tag(0.0)
                ForEach([45.0, 60, 75, 90, 105, 120, 150, 180, 210], id: \.self) { Text("\(Int($0)) min").tag($0) }
            }
            ForEach(0..<7, id: \.self) { d in
                Picker(dayNames[d] + (runDays.contains(d) ? "" : " (no run)"), selection: Binding(
                    get: { options.dayMaxMinutes[d] ?? 0 }, set: { options.dayMaxMinutes[d] = $0 == 0 ? nil : $0 })) {
                    Text("Any length").tag(0.0)
                    ForEach([20.0, 30, 40, 45, 60, 75, 90, 120], id: \.self) { Text("\(Int($0)) min").tag($0) }
                }
                .disabled(!runDays.contains(d))
            }
        } header: { Text("Time you have") } footer: {
            Text("Busy Tuesday? Cap it. Sessions are cut to fit: easy runs get shorter, workouts keep their point.")
        }

        Section {
            ForEach(0..<7, id: \.self) { d in
                if !runDays.contains(d) {
                    Toggle("Cross-train on \(dayNames[d])", isOn: Binding(get: { options.crossTrainDays.contains(d) }, set: { on in
                        options.crossTrainDays.removeAll { $0 == d }
                        if on { options.crossTrainDays.append(d) }
                    }))
                }
            }
        } header: { Text("Cross-training") } footer: {
            Text("Bike, swim or elliptical on days off running: more fitness without the pounding.")
        }

        Section {
            Picker("Lighter week", selection: $options.cutbackEvery) {
                Text("Every 3rd").tag(3); Text("Every 4th").tag(4); Text("Every 5th").tag(5); Text("Never").tag(0)
            }
            if goal.distanceM != nil {
                Picker("Taper", selection: Binding(get: { options.taperWeeks ?? -1 }, set: { options.taperWeeks = $0 < 0 ? nil : $0 })) {
                    Text("Race default").tag(-1); Text("1 week").tag(1); Text("2 weeks").tag(2); Text("3 weeks").tag(3)
                }
            }
        } header: { Text("Recovery rhythm") } footer: {
            Text("Over-40s and anyone injury-prone often do better with a lighter week every third.")
        }
    }

    private var defaultGoal: Double {
        switch goal {
        case .fiveK: return 30 * 60
        case .tenK: return 60 * 60
        case .half: return 2 * 3600
        default: return 4.5 * 3600
        }
    }
}

/// Edit the whole plan: basics and options, a preview, then rebuild from this week.
struct PlanEditorView: View {
    @EnvironmentObject var coach: CoachStore
    @Environment(\.dismiss) private var dismiss
    @State private var draft: PlanRequest
    @State private var hasDate: Bool
    private let dayNames = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]

    init(request: PlanRequest) {
        _draft = State(initialValue: request)
        _hasDate = State(initialValue: request.raceDate != nil)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Goal") {
                    Picker("Training for", selection: $draft.goal) {
                        ForEach(RaceGoal.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    if draft.goal != .startRunning {
                        Toggle("Race date", isOn: $hasDate)
                        if hasDate {
                            DatePicker("Race day", selection: Binding(get: { draft.raceDate ?? Date().addingTimeInterval(84 * 86_400) },
                                                                      set: { draft.raceDate = $0 }),
                                       in: Date()..., displayedComponents: .date)
                        } else {
                            Stepper("\(draft.opts.weeks ?? 12) weeks after any run/walk start", value: Binding(
                                get: { draft.opts.weeks ?? 12 }, set: { var o = draft.opts; o.weeks = $0; draft.options = o }), in: 4...30)
                        }
                    }
                }
                Section {
                    dayPicker("Run days", selected: Set(draft.runDays)) { d in
                        var s = Set(draft.runDays)
                        if s.contains(d) { if s.count > 2 { s.remove(d) } } else if s.count < 6 { s.insert(d) }
                        draft.runDays = s.sorted()
                        if !s.contains(draft.longRunDay), let l = s.max() { draft.longRunDay = l }
                    }
                    Picker("Long run", selection: $draft.longRunDay) {
                        ForEach(draft.runDays, id: \.self) { Text(["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"][$0]).tag($0) }
                    }
                    dayPicker("Strength", selected: Set(draft.strengthDays)) { d in
                        var s = Set(draft.strengthDays)
                        if s.contains(d) { s.remove(d) } else { s.insert(d) }
                        draft.strengthDays = s.sorted()
                    }
                } header: { Text("Your week") }
                Section("Coaching") {
                    Picker("Coach by", selection: $draft.style) {
                        Text("Heart rate").tag(PlanStyle.heartRate); Text("Pace").tag(PlanStyle.pace)
                    }
                    Picker("Push", selection: $draft.ambition) {
                        ForEach(PlanAmbition.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                }
                PlanOptionsForm(options: Binding(get: { draft.opts }, set: { draft.options = $0 }), goal: draft.goal,
                                runDays: draft.runDays, longRunDay: draft.longRunDay,
                                zoneTwoTop: HrZones(rest: draft.restingHr, max: draft.hrMax).zoneTwoTop)
                Section("Body") {
                    Stepper("Age \(Int(draft.age))", value: $draft.age, in: 14...90)
                    Stepper("Resting heart rate \(Int(draft.restingHr))", value: $draft.restingHr, in: 35...100)
                    Toggle("I know my maximum heart rate", isOn: Binding(get: { draft.maxHr != nil }, set: { draft.maxHr = $0 ? draft.hrMax : nil }))
                    if let m = draft.maxHr { Stepper("Maximum \(Int(m))", value: Binding(get: { m }, set: { draft.maxHr = $0 }), in: 150...220) }
                }
                Section {
                    let p = preview
                    let weeks = p.phases.flatMap(\.weeks)
                    LabeledContent("From this week", value: "\(p.totalWeeks) weeks")
                    LabeledContent("Peak week", value: dist(weeks.dropLast().compactMap(\.km).max() ?? 0))
                    LabeledContent("Longest run", value: dist(weeks.flatMap(\.sessions).filter { $0.type == "long" }.compactMap(\.km).max() ?? 0))
                    ForEach(p.meta?.warnings ?? [], id: \.self) { Label($0, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(Theme.caution) }
                    Button {
                        coach.adopt(preview); dismiss()
                    } label: { Label("Rebuild my plan from this week", systemImage: "heart.circle.fill").font(.headline) }
                } header: { Text("Preview") } footer: {
                    Text("Runs you've done stay in your history. Volume starts from what you actually ran lately.")
                }
            }
            .navigationTitle("Edit plan")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }

    private var preview: TrainingPlan {
        var r = draft
        if !hasDate || r.goal == .startRunning { r.raceDate = nil }
        if coach.book.state.profile.limitsAuto, let c = coach.book.state.limits?.ceiling { r.vt1Bpm = c }
        return PlanBuilder.replan(r, from: Date(), recentWeeklyKm: coach.recentWeeklyKm,
                                  continuousMinutes: coach.book.state.ladder.rung >= GoalEstimate.goalRung ? 30 : nil)
    }

    private func dayPicker(_ title: String, selected: Set<Int>, toggle: @escaping (Int) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.subheadline)
            HStack(spacing: 6) {
                ForEach(0..<7, id: \.self) { d in
                    Button { toggle(d) } label: {
                        Text(String(dayNames[d].prefix(2))).font(.system(size: 13, weight: .bold, design: .rounded))
                            .frame(maxWidth: .infinity, minHeight: 34)
                            .foregroundStyle(selected.contains(d) ? Theme.inkDeep : .primary)
                            .background(Circle().fill(selected.contains(d) ? AnyShapeStyle(Theme.sunrise) : AnyShapeStyle(Theme.muted.opacity(0.12))))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func dist(_ km: Double) -> String { coach.miles ? String(format: "%.0f mi", km / 1.609344) : String(format: "%.0f km", km) }
}

/// Swap a day's session for another, change its length, or add one to an empty day.
struct SessionPicker: View {
    @EnvironmentObject var coach: CoachStore
    @Environment(\.dismiss) private var dismiss
    let current: PlanSession?
    let phase: String
    let week: Int
    let day: Int

    var body: some View {
        NavigationStack {
            List {
                if let meta = coach.plan?.meta, let lib = Workouts(meta: meta) {
                    ForEach(Array(lib.alternatives(for: current, day: day).enumerated()), id: \.offset) { _, s in
                        Button {
                            coach.replaceSession(phase: phase, week: week, day: day, with: s)
                            dismiss()
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: s.symbol).foregroundStyle(Theme.coral).frame(width: 26)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(s.displayName(miles: coach.miles)).foregroundStyle(.primary)
                                    Text([s.title, s.minutes.map { "~\(Int($0)) min" }].compactMap { $0 }.joined(separator: " · "))
                                        .font(.caption).foregroundStyle(Theme.muted)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle(current == nil ? "Add a session" : "Change this session")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }
}
