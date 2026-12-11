// The Coach tab: where you are on the ladder, what the last run decided and why, and the limits the
// watch runs to.

import SwiftUI
import CoachCore

struct CoachView: View {
    @EnvironmentObject var coach: CoachStore
    @EnvironmentObject var sync: Connectivity
    @State private var showSettings = false
    @State private var pickStep = false

    private var book: CoachBook { coach.book }

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Step \(book.state.ladder.rung + 1) of \(Ladder.rungs.count)")
                        .font(.subheadline).foregroundStyle(.secondary)
                    Text(book.rung.label).font(.largeTitle.bold())
                    Text("Ceiling \(Int(book.ceilingBpm)) · walks down to \(Int(book.state.profile.floorBpm)) · warm-up \(RunPlan.minutesText(book.state.profile.warmupMin)) min")
                        .font(.subheadline)
                    HStack(spacing: 6) {
                        Circle().fill(book.light() == .green ? Color.green : Color.orange).frame(width: 10, height: 10)
                        Text(book.light() == .green ? "Fast track: one good run moves a step"
                                                    : "Steady track: two good runs in a row")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    if sync.plan != book.plan {
                        Text("The watch has a different plan for today (\(sync.plan.summary)).")
                            .font(.footnote).foregroundStyle(.orange)
                    }
                }
                .padding(.vertical, 4)
            }

            if let r = coach.latest {
                Section("Last run") {
                    Label(verdictText(r), systemImage: verdictIcon(r))
                        .foregroundStyle(r.verdict == .advance ? .green : r.verdict == .repeat ? .primary : .orange)
                    Text(r.reason).font(.subheadline)
                    Text(r.stepWhy.sentence)
                        .font(.footnote).foregroundStyle(.secondary)
                }
            } else {
                Section("Last run") {
                    Text("No watch runs yet. Run on the watch; it is judged here when it arrives.")
                        .foregroundStyle(.secondary)
                }
            }

            Section("The ladder") {
                ForEach(Array(Ladder.rungs.enumerated()), id: \.offset) { i, r in
                    HStack {
                        Image(systemName: i < book.state.ladder.rung ? "checkmark.circle.fill"
                                        : i == book.state.ladder.rung ? "figure.run.circle.fill" : "circle")
                            .foregroundStyle(i <= book.state.ladder.rung ? Color.green : Color.secondary)
                        Text(r.label).fontWeight(i == book.state.ladder.rung ? .bold : .regular)
                        Spacer()
                        Text("\(Int(r.totalRunMin)) min").foregroundStyle(.secondary).monospacedDigit()
                    }
                }
                Button("Change step…") { pickStep = true }
            }

            Section {
                Button("Ceiling, floor and warm-up…") { showSettings = true }
                LabeledContent("Watch link", value: sync.status)
            }
        }
        .navigationTitle("Coach")
        .sheet(isPresented: $showSettings) { SettingsSheet().environmentObject(coach) }
        .confirmationDialog("Which step?", isPresented: $pickStep, titleVisibility: .visible) {
            ForEach(Array(Ladder.rungs.enumerated()), id: \.offset) { i, r in
                Button("Step \(i + 1): \(r.label)") { coach.setRung(i) }
            }
        } message: {
            Text("Set it to where the web app's step card is, or back after time off.")
        }
    }

    private func verdictText(_ r: CoachRecord) -> String {
        let move = r.to > r.from ? (r.skipped ? "skipped a step: now \(Ladder.rungs[r.to].label)" : "moved up to \(Ladder.rungs[r.to].label)")
                 : r.to < r.from ? "stepped back to \(Ladder.rungs[r.to].label)" : "same step next time"
        switch r.verdict {
        case .advance: return "Good run — \(move)"
        case .repeat: return "Repeat — \(move)"
        case .easeBack: return "Ease back — \(move)"
        }
    }

    private func verdictIcon(_ r: CoachRecord) -> String {
        r.verdict == .advance ? "arrow.up.circle.fill" : r.verdict == .repeat ? "arrow.clockwise.circle" : "arrow.down.circle"
    }
}

struct SettingsSheet: View {
    @EnvironmentObject var coach: CoachStore
    @Environment(\.dismiss) private var dismiss
    @State private var ceiling = 165.0
    @State private var floor = 133.0
    @State private var warmup = 5.0

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Stepper("Ceiling \(Int(ceiling)) bpm", value: $ceiling, in: 120...195)
                    Text("Run blocks end here. Your talk-test answers after each run move it: \"no\" takes 5 off, \"easily\" adds 3, never more than 5 above what you set.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section {
                    Stepper("Floor \(Int(floor)) bpm", value: $floor, in: 90...170)
                    Text("Walks end when heart rate is back here (or has levelled just above it).")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section {
                    Stepper("Warm-up \(RunPlan.minutesText(warmup)) min", value: $warmup, in: 0...15)
                }
            }
            .navigationTitle("Limits")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        coach.setProfile(ceiling: ceiling, floor: floor, warmupMin: warmup)
                        dismiss()
                    }
                }
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
            .onAppear {
                ceiling = coach.book.state.profile.ceilingBaseBpm
                floor = coach.book.state.profile.floorBpm
                warmup = coach.book.state.profile.warmupMin
            }
        }
    }
}
