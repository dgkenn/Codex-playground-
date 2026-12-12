// Onboarding: a few questions, then a plan built for this runner (CoachCore.PlanBuilder), previewed
// before it starts. Shown on first launch, and from Plan → Build a new plan.

import SwiftUI
import CoachCore

struct OnboardingView: View {
    @EnvironmentObject var coach: CoachStore
    @Environment(\.dismiss) private var dismiss

    enum Step: Int, CaseIterable { case welcome, goal, date, level, week, style, tune, review }
    @State private var step: Step = .welcome

    @State private var goal: RaceGoal = .half
    @State private var hasDate = true
    @State private var raceDate = Calendar.current.date(byAdding: .weekOfYear, value: 16, to: Date())!
    @State private var startNextWeek = false
    @State private var continuous: Double = 20
    @State private var hasRace = false
    @State private var raceDistance: Double = 5000
    @State private var raceH = 0
    @State private var raceM = 30
    @State private var raceS = 0
    @State private var weeklyKm: Double = 0
    @State private var runDays: Set<Int> = [1, 3, 6]
    @State private var longDay = 6
    @State private var strengthDays: Set<Int> = [0, 3]
    @State private var style: PlanStyle = .heartRate
    @State private var ambition: PlanAmbition = .balanced
    @State private var age: Double = 30
    @State private var resting: Double = 67
    @State private var options = PlanOptions()
    @State private var sex: Sex = .unspecified
    @State private var heartMeds = false
    @State private var allOptions = false

    private let dayNames = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
    private var miles: Bool { coach.miles }

    var body: some View {
        ZStack {
            Theme.night.ignoresSafeArea()
            VStack(spacing: 0) {
                if step != .welcome { progressBar.padding(.horizontal, 24).padding(.top, 12) }
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) { content }
                        .padding(24)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                footer
            }
        }
        .foregroundStyle(Theme.sand)
        .tint(Theme.coral)
        .onAppear {
            age = coach.book.state.profile.age
            resting = coach.book.state.profile.restingHr
        }
    }

    // MARK: - chrome

    private var progressBar: some View {
        HStack(spacing: 6) {
            ForEach(1..<Step.allCases.count, id: \.self) { i in
                Capsule().fill(i <= step.rawValue ? AnyShapeStyle(Theme.sunrise) : AnyShapeStyle(Theme.sand.opacity(0.18)))
                    .frame(height: 4)
            }
        }
    }

    private var footer: some View {
        HStack {
            if step != .welcome {
                Button("Back") { withAnimation { step = Step(rawValue: step.rawValue - 1)! } }
                    .foregroundStyle(Theme.sand.opacity(0.8))
            }
            Spacer()
            Button {
                if step == .review {
                    coach.applyOnboardingProfile(sex: sex, heartMeds: heartMeds)
                    coach.adopt(preview); dismiss()
                }
                else { withAnimation { step = Step(rawValue: step.rawValue + 1)! } }
            } label: {
                Text(step == .welcome ? "Build my plan" : step == .review ? "Start my plan" : "Next")
                    .font(Theme.display(17, .bold))
                    .foregroundStyle(Theme.inkDeep)
                    .padding(.horizontal, 28).padding(.vertical, 14)
                    .background(Capsule().fill(Theme.sunrise))
            }
            .disabled(!canContinue)
            .opacity(canContinue ? 1 : 0.4)
        }
        .padding(.horizontal, 24).padding(.vertical, 16)
    }

    private var canContinue: Bool {
        switch step {
        case .week: return runDays.count >= 2 && runDays.contains(longDay)
        default: return true
        }
    }

    private func heading(_ title: String, _ sub: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(Theme.display(30, .heavy))
            Text(sub).font(.body).foregroundStyle(Theme.sand.opacity(0.75))
        }
    }

    private func choice(_ title: String, _ sub: String?, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(Theme.display(18, .semibold))
                    if let sub { Text(sub).font(.footnote).foregroundStyle(Theme.sand.opacity(0.7)).multilineTextAlignment(.leading) }
                }
                Spacer()
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected ? Theme.coral : Theme.sand.opacity(0.4)).font(.title3)
            }
            .padding(16)
            .background(RoundedRectangle(cornerRadius: Theme.Radius.tile, style: .continuous).fill(Theme.sand.opacity(selected ? 0.14 : 0.06)))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.tile, style: .continuous).stroke(selected ? Theme.coral : .clear, lineWidth: 1.5))
        }
        .buttonStyle(.plain)
    }

    private func card<C: View>(@ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 12) { c() }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: Theme.Radius.tile, style: .continuous).fill(Theme.sand.opacity(0.07)))
    }

    // MARK: - pages

    @ViewBuilder
    private var content: some View {
        switch step {
        case .welcome:
            VStack(alignment: .leading, spacing: 22) {
                Spacer(minLength: 40)
                BeatingHeart(size: 72)
                Text("Zone Two").font(Theme.display(48, .heavy))
                Text("Run by heart.").font(Theme.display(26, .bold)).foregroundStyle(Theme.sunrise)
                Text("A plan built around you, that listens to your body every day, so you get fitter without getting hurt.")
                    .font(.title3).foregroundStyle(Theme.sand.opacity(0.8))
                VStack(alignment: .leading, spacing: 10) {
                    bullet("heart.fill", "Easy runs by heart rate: the zone where fitness is built")
                    bullet("calendar", "A plan for your goal, your days, your level")
                    bullet("applewatch", "Coached on your wrist, with any heart-rate band")
                    bullet("leaf.fill", "Adapts to sleep, soreness and niggles")
                }
                .padding(.top, 8)
            }
        case .goal:
            heading("What are you training for?", "Pick the goal; you can change it any time.")
            ForEach(RaceGoal.allCases, id: \.self) { g in
                choice(g.label, goalBlurb(g), selected: goal == g) { goal = g }
            }
        case .date:
            heading("When?", goal == .startRunning ? "No race needed: the plan takes as long as your body does." : "A race date sets the taper. No date: the plan takes the time it needs.")
            if goal != .startRunning {
                card {
                    Toggle("I have a race date", isOn: $hasDate)
                    if hasDate {
                        DatePicker("Race day", selection: $raceDate, in: Date()..., displayedComponents: .date)
                            .datePickerStyle(.compact)
                    }
                }
            }
            card {
                Picker("Start", selection: $startNextWeek) {
                    Text("This week").tag(false)
                    Text("Next Monday").tag(true)
                }
                .pickerStyle(.segmented)
            }
        case .level:
            heading("Where are you now?", "Honest beats ambitious: the plan meets you here.")
            card {
                Text(continuous < 1 ? "I can't run without stopping yet" : "I can run \(Int(continuous)) minutes without stopping")
                    .font(Theme.display(18, .semibold))
                Slider(value: $continuous, in: 0...90, step: 1)
                Text(continuous < 30 ? "You'll start with run/walk: blocks of running, walks while your heart settles, a step up each time it goes well."
                                      : "You'll start with continuous easy running.")
                    .font(.footnote).foregroundStyle(Theme.sand.opacity(0.7))
            }
            card {
                Toggle("I've raced or timed a run recently", isOn: $hasRace)
                if hasRace {
                    Picker("Distance", selection: $raceDistance) {
                        Text("1 mile").tag(1609.344); Text("5K").tag(5000.0); Text("10K").tag(10000.0)
                        Text("Half").tag(21097.5); Text("Marathon").tag(42195.0)
                    }
                    .pickerStyle(.segmented)
                    HStack {
                        Stepper("\(raceH) h", value: $raceH, in: 0...6)
                        Stepper("\(raceM) min", value: $raceM, in: 0...59)
                    }
                    Stepper("\(raceS) s", value: $raceS, in: 0...59, step: 5)
                    if raceSeconds > 0 {
                        let v = Daniels.vdot(distanceM: raceDistance, seconds: raceSeconds)
                        Text(String(format: "Fitness score %.0f. Your training paces come from this.", v))
                            .font(.footnote).foregroundStyle(Theme.caution)
                    }
                } else {
                    Text("No problem: a 5K time trial early on sets your paces.").font(.footnote).foregroundStyle(Theme.sand.opacity(0.7))
                }
            }
            if continuous >= 30 {
                card {
                    Text(weeklyKm == 0 ? "Running per week now: not sure" : "Running per week now: \(Int(weeklyKm)) km (\(Int(weeklyKm / 1.609)) mi)")
                    Slider(value: $weeklyKm, in: 0...80, step: 1)
                }
            }
        case .week:
            heading("Your week", "Pick the days you can run (2–6), the long-run day, and strength days if you'd like them.")
            card {
                Text("Run days").font(.headline)
                dayRow(selected: runDays) { d in
                    if runDays.contains(d) { runDays.remove(d) } else if runDays.count < 6 { runDays.insert(d) }
                    if !runDays.contains(longDay), let last = runDays.sorted().last { longDay = last }
                }
                Picker("Long run", selection: $longDay) {
                    ForEach(runDays.sorted(), id: \.self) { Text(dayNames[$0]).tag($0) }
                }
            }
            card {
                Text("Strength (20–30 min)").font(.headline)
                dayRow(selected: strengthDays) { d in
                    if strengthDays.contains(d) { strengthDays.remove(d) } else { strengthDays.insert(d) }
                }
                Text("Strength days land on days off running.").font(.footnote).foregroundStyle(Theme.sand.opacity(0.7))
            }
        case .style:
            heading("How should it coach?", "Both build the same engine; they differ in what you watch.")
            choice("By heart rate", "Easy runs stay in Zone 2 (\(Int(zones.zone(2).lo))–\(Int(zones.zoneTwoTop)) bpm for you). Workouts by pace. Best for most runners.", selected: style == .heartRate) { style = .heartRate }
            choice("By pace", "Every run has a pace range. For runners who already know their easy pace.", selected: style == .pace) { style = .pace }
            Text("Push").font(.headline).padding(.top, 6)
            Picker("Ambition", selection: $ambition) {
                ForEach(PlanAmbition.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            Text(ambitionText).font(.footnote).foregroundStyle(Theme.sand.opacity(0.7))
            card {
                Text("Your heart").font(.headline)
                Picker("Sex", selection: $sex) { ForEach(Sex.allCases, id: \.self) { Text($0.label).tag($0) } }
                    .pickerStyle(.segmented)
                Stepper("Age \(Int(age))", value: $age, in: 14...90)
                Stepper("Resting heart rate \(Int(resting))", value: $resting, in: 35...100)
                Toggle("I take medication that slows my heart rate", isOn: $heartMeds)
                Text("These set your personal ceiling and floor. They sharpen with every run and talk test; Health updates resting heart rate every two weeks.")
                    .font(.footnote).foregroundStyle(Theme.sand.opacity(0.7))
            }
        case .tune:
            heading("Make it yours", "Optional. Everything here can change later in Plan → Edit plan.")
            card {
                Toggle("Walk breaks in every easy and long run", isOn: $options.walkBreaks)
                Text("Run/walk the whole way: fewer injuries, often a faster finish. Not a fallback.").font(.footnote).foregroundStyle(Theme.sand.opacity(0.7))
            }
            card {
                Text("Hard sessions a week").font(.headline)
                Picker("Hard sessions", selection: Binding(get: { options.qualityPerWeek ?? -1 }, set: { options.qualityPerWeek = $0 < 0 ? nil : $0 })) {
                    Text("Auto").tag(-1); Text("0").tag(0); Text("1").tag(1); Text("2").tag(2)
                }
                .pickerStyle(.segmented)
            }
            card {
                Text("Leave out").font(.headline)
                FlowChips(items: PlanOptions.avoidable.map { ($0.type, $0.label) }, selected: Set(options.avoid)) { t in
                    if options.avoid.contains(t) { options.avoid.removeAll { $0 == t } } else { options.avoid.append(t) }
                }
            }
            Button { allOptions = true } label: {
                Label("All options: time limits per day, goal time, cross-training, Zone 2, rhythm", systemImage: "slider.horizontal.3")
                    .font(.subheadline.weight(.semibold))
            }
            .sheet(isPresented: $allOptions) {
                NavigationStack {
                    Form {
                        PlanOptionsForm(options: $options, goal: goal, runDays: runDays.sorted(), longRunDay: longDay, zoneTwoTop: zones.zoneTwoTop)
                    }
                    .navigationTitle("All options")
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { allOptions = false } } }
                }
            }
        case .review:
            review
        }
    }

    private func bullet(_ icon: String, _ text: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).foregroundStyle(Theme.coral).frame(width: 24)
            Text(text).font(.body)
        }
    }

    private func dayRow(selected: Set<Int>, toggle: @escaping (Int) -> Void) -> some View {
        HStack(spacing: 6) {
            ForEach(0..<7, id: \.self) { d in
                Button { toggle(d) } label: {
                    Text(String(dayNames[d].prefix(2)))
                        .font(Theme.display(14, .bold))
                        .frame(maxWidth: .infinity, minHeight: 40)
                        .foregroundStyle(selected.contains(d) ? Theme.inkDeep : Theme.sand)
                        .background(Circle().fill(selected.contains(d) ? AnyShapeStyle(Theme.sunrise) : AnyShapeStyle(Theme.sand.opacity(0.1))))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func goalBlurb(_ g: RaceGoal) -> String {
        switch g {
        case .startRunning: return "From walking to 30 minutes of easy running, step by step."
        case .fiveK: return "Your first or fastest 5K. 8+ weeks."
        case .tenK: return "Build to 10K, or get quicker at it. 10+ weeks."
        case .half: return "13.1 miles. Long runs up to 19 km. 12+ weeks."
        case .marathon: return "26.2 miles. Patience, long runs, a proper taper. 16+ weeks."
        }
    }

    private var ambitionText: String {
        switch ambition {
        case .gentle: return "Volume grows 6% a week at most; a lower peak. Best after an injury or a long break."
        case .balanced: return "Up to 8% a week, a lighter week every fourth. The default for good reason."
        case .ambitious: return "Up to 10% a week and a higher peak. For runners who recover well."
        }
    }

    private var maxHr: Double { HrLimits.hrMax(age: age, sex: sex, observed: nil).bpm }
    private var zones: HrZones { HrZones(rest: resting, max: maxHr) }

    /// The personal ceiling these answers give before any run: easy runs stay under it.
    private var startingCeiling: Double {
        let vdot = hasRace && raceSeconds > 0 ? Daniels.vdot(distanceM: raceDistance, seconds: raceSeconds) : nil
        return HrLimits.estimate(age: age, sex: sex, restingHr: resting, heartMeds: heartMeds, vdot: vdot, continuousMinutes: continuous,
                                 observedMax: nil, observations: []).ceiling
    }
    private var raceSeconds: Double { Double(raceH * 3600 + raceM * 60 + raceS) }

    private var request: PlanRequest {
        let start = startNextWeek ? Calendar.current.date(byAdding: .day, value: 7, to: Date())! : Date()
        return PlanRequest(goal: goal, raceDate: hasDate && goal != .startRunning ? raceDate : nil, startDate: start,
                           continuousMinutes: continuous,
                           recentRace: hasRace && raceSeconds > 0 ? RecentRace(distanceM: raceDistance, seconds: raceSeconds) : nil,
                           weeklyKm: weeklyKm > 0 ? weeklyKm : nil, runDays: runDays.sorted(), longRunDay: longDay,
                           strengthDays: strengthDays.sorted(), style: style, ambition: ambition, age: age, restingHr: resting,
                           maxHr: maxHr, options: options, vt1: coach.hasHistory ? coach.book.state.limits?.ceiling ?? startingCeiling : startingCeiling)
    }

    private var preview: TrainingPlan { PlanBuilder.build(request) }

    @ViewBuilder
    private var review: some View {
        let p = preview
        let meta = p.meta!
        heading("Your plan", "\(p.totalWeeks) weeks · \(goal.label)" + (goal == .startRunning ? "" : " on \(meta.raceDate.formatted(date: .abbreviated, time: .omitted))"))
        card {
            HStack(spacing: 6) {
                ForEach(p.phases, id: \.phase) { ph in
                    VStack(spacing: 4) {
                        Capsule().fill(Theme.sunrise).frame(height: 6).opacity(0.4 + 0.15 * Double(p.phases.firstIndex(of: ph) ?? 0))
                        Text(ph.label).font(.caption2.weight(.semibold))
                        Text("\(ph.weeks.count) wk").font(.caption2).foregroundStyle(Theme.sand.opacity(0.6))
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            let weeks = p.phases.flatMap(\.weeks)
            let peak = weeks.dropLast().compactMap(\.km).max() ?? 0
            let longest = weeks.flatMap(\.sessions).filter { $0.type == "long" }.compactMap(\.km).max() ?? 0
            HStack {
                stat("Peak week", distance(peak))
                stat("Longest run", distance(longest))
                stat("Runs a week", "\(runDays.count)")
            }
        }
        if let paces = meta.paces, let d = goal.distanceM, meta.request.recentRace != nil {
            card {
                Text("Predicted \(goal.label)").font(.headline)
                Text(TrainingPaces.clock(Daniels.raceSeconds(vdot: paces.vdot, distanceM: d)))
                    .font(Theme.display(40, .heavy)).foregroundStyle(Theme.sunrise)
                Text("At today's fitness. Training moves it; the time trials keep it honest.").font(.footnote).foregroundStyle(Theme.sand.opacity(0.7))
            }
        }
        ForEach(meta.warnings, id: \.self) { w in
            card { Label(w, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Theme.caution).font(.subheadline) }
        }
        if let first = p.phases.first?.weeks.first {
            card {
                Text("Week 1").font(.headline)
                ForEach(first.sessions, id: \.day) { s in
                    HStack {
                        Text(dayNames[s.day]).frame(width: 40, alignment: .leading).foregroundStyle(Theme.sand.opacity(0.6))
                        Image(systemName: s.symbol).foregroundStyle(Theme.coral).frame(width: 24)
                        Text(s.displayName(miles: miles))
                        Spacer()
                    }
                    .font(.subheadline)
                }
            }
        }
    }

    private func stat(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(Theme.display(20, .bold))
            Text(label.uppercased()).font(.caption2.weight(.semibold)).tracking(0.5).foregroundStyle(Theme.sand.opacity(0.6))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func distance(_ km: Double) -> String {
        miles ? String(format: "%.0f mi", km / 1.609344) : String(format: "%.0f km", km)
    }
}

/// Wrapping chips for multi-select choices.
struct FlowChips: View {
    let items: [(String, String)]
    let selected: Set<String>
    let toggle: (String) -> Void

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 8)], alignment: .leading, spacing: 8) {
            ForEach(items, id: \.0) { key, label in
                Button { toggle(key) } label: {
                    HStack(spacing: 6) {
                        Image(systemName: selected.contains(key) ? "xmark.circle.fill" : "circle")
                        Text(label).lineLimit(1).minimumScaleFactor(0.8)
                    }
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Capsule().fill(selected.contains(key) ? Theme.coral.opacity(0.25) : Theme.sand.opacity(0.08)))
                }
                .buttonStyle(.plain)
            }
        }
    }
}
