// The screens for what runners asked for: fuelling, shoes, treadmill calibration, exports, heat,
// missed sessions and easing back, unavailable days, and the plan's volume and 80/20 shape.

import Charts
import SwiftUI
import CoachCore

// MARK: - More → Fuelling

struct FuelSettingsView: View {
    @EnvironmentObject var coach: CoachStore

    var body: some View {
        let f = coach.fuel
        List {
            Section {
                Toggle("Remind me to fuel", isOn: Binding(get: { f.on }, set: { coach.fuel.on = $0 }))
            } footer: {
                Text("On runs over \(Int(f.minRunMin)) minutes the watch taps twice and says \u{201C}Time to fuel\u{201D} when a gel is due. Long runs sent to Apple's Workout app get a new step at each gel.")
            }
            if f.on {
                Section("How much") {
                    Stepper("\(Int(f.carbsPerHour)) g of carbs an hour", value: $coach.fuel.carbsPerHour, in: 20...100, step: 5)
                    Stepper("\(Int(f.gramsPerServing)) g a gel or serving", value: $coach.fuel.gramsPerServing, in: 10...60, step: 5)
                    Stepper("First after \(Int(f.startMin)) min", value: $coach.fuel.startMin, in: 15...75, step: 5)
                    Stepper("Only on runs over \(Int(f.minRunMin)) min", value: $coach.fuel.minRunMin, in: 45...150, step: 15)
                }
                Section {
                    LabeledContent("A gel every", value: "\(Int(f.everyMin)) min")
                    LabeledContent("On a 2-hour run", value: "\(f.servings(forMinutes: 120)) servings")
                } footer: {
                    Text("30\u{2013}60 g an hour suits most runs of one to two and a half hours; trained guts manage up to 90. Practise on long runs, never first on race day.")
                }
            }
        }
        .dawnList()
        .navigationTitle("Fuelling")
    }
}

// MARK: - More → Shoes

struct ShoesView: View {
    @EnvironmentObject var coach: CoachStore
    @State private var adding = false
    @State private var name = ""
    @State private var startKm = 0.0
    @State private var retireKm = 700.0

    private static let kinds: [(String, String)] = [("any", "Any run"), ("run_walk", "Run/walk"), ("easy", "Easy"), ("long", "Long"),
                                                     ("intervals", "Intervals"), ("threshold", "Tempo"), ("race", "Race")]

    var body: some View {
        List {
            ForEach(coach.shoes.shoes) { s in
                let km = coach.shoes.km(s, runs: coach.runs)
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(s.name).font(.headline).foregroundStyle(s.retired ? Theme.muted : Theme.ink)
                            Spacer()
                            Text(dist(km)).font(.headline.monospacedDigit()).foregroundStyle(km >= s.retireKm * 0.9 ? Theme.caution : Theme.ink)
                        }
                        ProgressView(value: min(1, km / s.retireKm)).tint(km >= s.retireKm * 0.9 ? Theme.caution : Theme.coral)
                        Text(km >= s.retireKm ? "Past their life: time for a new pair." : "\(dist(max(0, s.retireKm - km))) left of \(dist(s.retireKm))")
                            .font(.caption).foregroundStyle(Theme.muted)
                    }
                    Menu {
                        ForEach(Self.kinds, id: \.0) { k in
                            Button { toggleDefault(s, k.0) } label: {
                                Label(k.1, systemImage: s.defaultFor.contains(k.0) ? "checkmark" : "")
                            }
                        }
                    } label: {
                        LabeledContent("Default for", value: s.defaultFor.isEmpty ? "none" : s.defaultFor.compactMap { d in Self.kinds.first { $0.0 == d }?.1 }.joined(separator: ", "))
                    }
                    Button(s.retired ? "Bring back" : "Retire") { update(s) { $0.retired.toggle() } }
                        .foregroundStyle(Theme.muted)
                }
            }
            Section {
                Button { adding = true } label: { Label("Add a pair", systemImage: "plus") }
            } footer: {
                Text("Each run gets the default pair for its kind of session; change it on the run's summary, and add a second pair if you swapped mid-run. Most road shoes last 500\u{2013}800 km.")
            }
        }
        .dawnList()
        .navigationTitle("Shoes")
        .sheet(isPresented: $adding) {
            NavigationStack {
                Form {
                    TextField("Name, e.g. Pegasus 41", text: $name)
                    Stepper("Already on them: \(dist(startKm))", value: $startKm, in: 0...1500, step: 10)
                    Stepper("Retire at \(dist(retireKm))", value: $retireKm, in: 300...1200, step: 50)
                }
                .navigationTitle("New pair")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { adding = false } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Add") {
                            var b = coach.shoes
                            b.shoes.append(Shoe(name: name, startKm: startKm, retireKm: retireKm, defaultFor: b.active.isEmpty ? ["any"] : []))
                            coach.shoes = b
                            coach.assignShoes()
                            name = ""; startKm = 0; adding = false
                        }
                        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
            }
            .presentationDetents([.medium])
        }
    }

    private func dist(_ km: Double) -> String { coach.miles ? "\(Int((km / 1.609344).rounded())) mi" : "\(Int(km.rounded())) km" }

    private func update(_ s: Shoe, _ f: (inout Shoe) -> Void) {
        var b = coach.shoes
        if let i = b.shoes.firstIndex(where: { $0.id == s.id }) { f(&b.shoes[i]) }
        coach.shoes = b
    }

    private func toggleDefault(_ s: Shoe, _ kind: String) {
        var b = coach.shoes
        for i in b.shoes.indices {
            if b.shoes[i].id == s.id {
                if b.shoes[i].defaultFor.contains(kind) { b.shoes[i].defaultFor.removeAll { $0 == kind } } else { b.shoes[i].defaultFor.append(kind) }
            } else {
                b.shoes[i].defaultFor.removeAll { $0 == kind }   // one default pair per kind
            }
        }
        coach.shoes = b
    }
}

/// On a run's summary: the pairs it wore, tap to change.
struct RunShoes: View {
    @EnvironmentObject var coach: CoachStore
    let session: CompactSession

    var body: some View {
        if !coach.shoes.shoes.isEmpty {
            let worn = coach.shoes.worn[session.startedAt] ?? []
            Menu {
                ForEach(coach.shoes.active) { s in
                    Button {
                        coach.setShoes(worn.contains(s.id) ? worn.filter { $0 != s.id } : worn + [s.id], for: session)
                    } label: { Label(s.name, systemImage: worn.contains(s.id) ? "checkmark" : "") }
                }
            } label: {
                Label(worn.isEmpty ? "Which shoes?" : worn.compactMap { id in coach.shoes.shoes.first { $0.id == id }?.name }.joined(separator: " + "),
                      systemImage: "shoe.2")
                    .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.ink)
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .background(Capsule().fill(Theme.card))
            }
        }
    }
}

// MARK: - run exports and treadmill

/// GPX, CSV and TCX of one run, as files to share or save.
struct RunExportMenu: View {
    let session: CompactSession

    var body: some View {
        Menu {
            ShareLink(item: file("gpx", RunExport.gpx(session))) { Label("Route (GPX)", systemImage: "map") }
            ShareLink(item: file("csv", RunExport.csv(session))) { Label("Every sample (CSV)", systemImage: "tablecells") }
            ShareLink(item: file("tcx", StravaExport.tcx(session))) { Label("Laps and heart rate (TCX)", systemImage: "waveform.path.ecg") }
        } label: {
            Label("Export", systemImage: "square.and.arrow.up.on.square")
                .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.muted)
                .frame(maxWidth: .infinity).padding(.vertical, 6)
        }
    }

    private func file(_ ext: String, _ text: String) -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(StravaExport.externalId(session)).\(ext)")
        try? text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }
}

/// After a treadmill run: what did the treadmill say?
struct TreadmillCalibration: View {
    @EnvironmentObject var coach: CoachStore
    let session: CompactSession
    @State private var value = ""
    @State private var done = false

    var body: some View {
        if Treadmill.isTreadmill(session) {
            Card("Treadmill") {
                if done {
                    Label("Distance corrected. The next treadmill run starts closer.", systemImage: "checkmark.circle.fill").foregroundStyle(Theme.good)
                } else {
                    Text("The watch measures indoor runs from your stride. Enter what the treadmill showed and the run (and every one after) is corrected.")
                        .font(.subheadline).foregroundStyle(Theme.muted)
                    HStack {
                        TextField(coach.miles ? "Treadmill miles" : "Treadmill km", text: $value).keyboardType(.decimalPad)
                            .textFieldStyle(.roundedBorder)
                        Button("Correct") {
                            guard let v = Double(value.replacingOccurrences(of: ",", with: ".")), v > 0 else { return }
                            coach.calibrateTreadmill(session, actualM: v * (coach.miles ? 1609.344 : 1000))
                            done = true
                        }
                        .buttonStyle(.borderedProminent).tint(Theme.coral)
                    }
                    if let f = coach.treadmillFactor {
                        Text(String(format: "Your watch reads %.0f%% %@ on treadmills so far.", abs(f - 1) * 100, f > 1 ? "short" : "long"))
                            .font(.caption).foregroundStyle(Theme.muted)
                    }
                }
            }
        }
    }
}

// MARK: - Today cards

struct TodayHeatCard: View {
    @EnvironmentObject var coach: CoachStore
    var body: some View {
        if let a = coach.heatAdvice {
            Label(a, systemImage: "thermometer.sun").font(.subheadline).foregroundStyle(Theme.ink)
        }
    }
}

struct MissedSessionsCard: View {
    @EnvironmentObject var coach: CoachStore
    private let dayNames = ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"]

    var body: some View {
        ForEach(coach.missedThisWeek, id: \.session.day) { m in
            VStack(alignment: .leading, spacing: 8) {
                Text("\(dayNames[m.session.day])'s \(m.session.shortName.lowercased()) didn't happen.").font(.subheadline.weight(.semibold))
                switch m.move {
                case let .move(to):
                    HStack {
                        Button("Move it to \(dayNames[to])") { coach.moveMissed(m.session, to: to) }.buttonStyle(.borderedProminent).tint(Theme.coral)
                        Button("Let it go") { coach.dropMissed(m.session) }.buttonStyle(.bordered)
                    }
                case let .drop(reason):
                    Text(reason).font(.footnote).foregroundStyle(Theme.muted)
                    Button("Okay") { coach.dropMissed(m.session) }.buttonStyle(.bordered)
                }
            }
            .padding(.vertical, 4)
        }
        if let d = coach.easeBackOffer {
            VStack(alignment: .leading, spacing: 8) {
                Text("\(d) days since your last run. Ease back in?").font(.subheadline.weight(.semibold))
                Text(d >= 21 ? "This week at about \(Int(Flex.easeBack(daysOff: d) * 100))%, with no hard sessions. Fitness comes back faster than it went."
                             : "This week at about \(Int(Flex.easeBack(daysOff: d) * 100))%: the plan carries on from there.")
                    .font(.footnote).foregroundStyle(Theme.muted)
                HStack {
                    Button("Ease this week") { coach.easeBackThisWeek() }.buttonStyle(.borderedProminent).tint(Theme.coral)
                    Button("I'm fine") { coach.dismissEaseBack() }.buttonStyle(.bordered)
                }
            }
            .padding(.vertical, 4)
        }
        ForEach(coach.shoes.wearing(runs: coach.runs), id: \.shoe.id) { w in
            Label("\(w.shoe.name) are nearly worn out (\(Int(w.km)) of \(Int(w.shoe.retireKm)) km).", systemImage: "shoe.2")
                .font(.footnote).foregroundStyle(Theme.caution)
        }
    }
}

/// Plan → this week: days you can't run, and the week re-placed around them.
struct UnavailableDaysSheet: View {
    @EnvironmentObject var coach: CoachStore
    @Environment(\.dismiss) private var dismiss
    @State private var off: Set<Int> = []
    @State private var dropped: [PlanSession]?
    private let names = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]

    var body: some View {
        let today = TrainingPlan.dayIndex(Date())
        NavigationStack {
            List {
                Section {
                    ForEach(today..<7, id: \.self) { d in
                        Toggle(isOn: Binding(get: { off.contains(d) }, set: { if $0 { off.insert(d) } else { off.remove(d) } })) {
                            HStack {
                                Text(names[d]).frame(width: 44, alignment: .leading)
                                Text(coach.session(day: d)?.shortName ?? "rest").foregroundStyle(Theme.muted)
                            }
                        }
                    }
                } footer: {
                    Text("Sessions move to the days you have: the long run first, then the hard session, never two hard days in a row. Easy runs that no longer fit are dropped, not crammed.")
                }
                if let dropped {
                    Section("Done") {
                        Text(dropped.isEmpty ? "Everything fits." : "Dropped: \(dropped.map { $0.shortName.lowercased() }.joined(separator: ", ")).")
                    }
                }
            }
            .navigationTitle("Can't run on…")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Re-plan week") { dropped = coach.rearrangeWeek(unavailable: off) }.disabled(off.isEmpty)
                }
            }
        }
    }
}

// MARK: - Plan → shape

struct PlanShapeSection: View {
    @EnvironmentObject var coach: CoachStore

    var body: some View {
        if let p = coach.plan, p.meta != nil {
            let weeks = PlanStats.weeks(p)
            let now = coach.absoluteWeek(coach.position.phase, coach.position.week)
            let prof = coach.book.state.profile
            let actual = PlanStats.actualEasyPct(ProgressReport(sessions: coach.runs, restingHr: prof.restingHr, hrMax: prof.hrMax).runs)
            Section {
                Chart(weeks) { w in
                    BarMark(x: .value("week", w.index), y: .value("km", coach.miles ? w.km / 1.609344 : w.km))
                        .foregroundStyle(w.index == now ? AnyShapeStyle(Theme.sunrise) : AnyShapeStyle(Theme.coral.opacity(w.cutback ? 0.35 : 0.7)))
                        .cornerRadius(Theme.Radius.bar)
                }
                .chartXAxis { AxisMarks(values: .automatic(desiredCount: 6)) }
                .frame(height: 150)
                HStack {
                    VStack(alignment: .leading) {
                        Text(PlanStats.plannedEasyPct(p).map { "\($0)%" } ?? "—").font(Theme.display(24, .heavy))
                        Text("planned easy").font(.caption).foregroundStyle(Theme.muted)
                    }
                    Spacer()
                    VStack(alignment: .trailing) {
                        Text(actual.map { "\($0)%" } ?? "—").font(Theme.display(24, .heavy))
                            .foregroundStyle((actual ?? 100) >= 75 ? Theme.good : Theme.caution)
                        Text("actually easy, last 4 weeks").font(.caption).foregroundStyle(Theme.muted)
                    }
                }
            } header: {
                Text("The plan's shape")
            } footer: {
                Text("Weekly \(coach.miles ? "miles" : "km"), this week lit, lighter weeks faded. Good training is about 80% easy by time; \u{201C}actually easy\u{201D} is your time in Zone 2 or below.")
            }
        }
    }
}

enum AllRunsExport {
    static func file(_ runs: [CompactSession]) -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("zone-two-runs.csv")
        try? RunExport.summaryCSV(runs).write(to: url, atomically: true, encoding: .utf8)
        return url
    }
}
