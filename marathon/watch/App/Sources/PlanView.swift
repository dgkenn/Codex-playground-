// The Plan tab (the web app's "Your plan"): the current week's focus and sessions, moving between
// weeks, every phase and week of the plan, and the run/walk ladder with its limits.

import SwiftUI
import CoachCore

struct PlanView: View {
    @EnvironmentObject var coach: CoachStore
    private let days = ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"]

    var body: some View {
        List {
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
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button { coach.nextWeek() } label: { Image(systemName: "chevron.right") }
                    }
                    .buttonStyle(.borderless)
                    if let f = w.focus { Text(f).font(.subheadline) }
                    ForEach(w.notes ?? [], id: \.self) { Text($0).font(.footnote).foregroundStyle(.secondary) }
                }
                Section("This week") {
                    ForEach(w.sessions, id: \.day) { s in
                        NavigationLink { SessionDetail(session: s, dayName: days[s.day]) } label: {
                            HStack {
                                Image(systemName: coach.isDone(day: s.day) ? "checkmark.circle.fill" : s.symbol)
                                    .foregroundStyle(coach.isDone(day: s.day) ? .green : .accentColor)
                                    .frame(width: 26)
                                VStack(alignment: .leading) {
                                    Text(days[s.day]).font(.caption).foregroundStyle(.secondary)
                                    Text(s.isRunWalk ? "Run-walk: \(coach.book.rung.label)" : s.title)
                                }
                                Spacer()
                                if let m = s.minutes { Text("\(Int(m)) min").foregroundStyle(.secondary).monospacedDigit() }
                            }
                        }
                    }
                }
                Section {
                    NavigationLink("Run/walk ladder and limits") { CoachView() }
                    NavigationLink("The whole plan") { PhasesView() }
                }
            } else {
                Text("The plan could not be read.").foregroundStyle(.secondary)
            }
        }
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
                        .font(.footnote).foregroundStyle(.secondary)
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
                    if let g = ph.gateNote { Text(g).font(.footnote).foregroundStyle(.secondary) }
                    ForEach(Array(ph.weeks.enumerated()), id: \.offset) { i, w in
                        NavigationLink {
                            WeekDetail(phase: ph, index: i)
                        } label: {
                            HStack {
                                Text("Week \(i + 1)").fontWeight(coach.position.phase == ph.phase && coach.position.week == i + 1 ? .bold : .regular)
                                if w.cutback == true { Text("cutback").font(.caption).foregroundStyle(.secondary) }
                                Spacer()
                                if coach.position.phase == ph.phase && coach.position.week == i + 1 {
                                    Text("now").font(.caption.bold()).foregroundStyle(.green)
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
                        Text(days[s.day]).frame(width: 36, alignment: .leading).foregroundStyle(.secondary)
                        Image(systemName: s.symbol).frame(width: 24)
                        Text(s.title)
                        Spacer()
                        if let m = s.minutes { Text("\(Int(m))′").foregroundStyle(.secondary) }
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
