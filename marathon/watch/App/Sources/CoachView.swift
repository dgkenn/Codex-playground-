// The Coach tab: where you are on the ladder, what the last run decided and why, and the limits the
// watch runs to.

import SwiftUI
import CoachCore

struct CoachView: View {
    @EnvironmentObject var coach: CoachStore
    @EnvironmentObject var sync: Connectivity
    @State private var pickStep = false

    private var book: CoachBook { coach.book }

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Step \(book.state.ladder.rung + 1) of \(Ladder.rungs.count)")
                        .font(.subheadline).foregroundStyle(Theme.muted)
                    Text(book.rung.label).font(.largeTitle.bold())
                    Text("Ceiling \(Int(coach.outgoingPlan.ceilingBpm)) · walks down to \(Int(coach.outgoingPlan.floorBpm)) · warm-up \(RunPlan.minutesText(book.state.profile.warmupMin)) min")
                        .font(.subheadline)
                    HStack(spacing: 6) {
                        Circle().fill(book.light() == .green ? Theme.good : Theme.caution).frame(width: 10, height: 10)
                        Text(book.light() == .green ? "Fast track: one good run moves a step"
                                                    : "Steady track: two good runs in a row")
                            .font(.footnote).foregroundStyle(Theme.muted)
                    }
                    if sync.plan != coach.outgoingPlan && !AppInfo.isDemo {
                        Text("The watch has a different plan for today (\(sync.plan.summary)).")
                            .font(.footnote).foregroundStyle(Theme.caution)
                    }
                }
                .padding(.vertical, 4)
            }

            if let r = coach.latest {
                Section("Last run") {
                    Label(verdictText(r), systemImage: verdictIcon(r))
                        .foregroundStyle(r.to > r.from ? Theme.good : r.to < r.from ? Theme.caution : .primary)
                    Text(r.reason).font(.subheadline)
                    Text(r.stepWhy.sentence)
                        .font(.footnote).foregroundStyle(Theme.muted)
                }
            } else {
                Section("Last run") {
                    Text("No watch runs yet. Run on the watch; it is judged here when it arrives.")
                        .foregroundStyle(Theme.muted)
                }
            }

            Section("The ladder") {
                ForEach(Array(Ladder.rungs.enumerated()), id: \.offset) { i, r in
                    HStack {
                        Image(systemName: i < book.state.ladder.rung ? "checkmark.circle.fill"
                                        : i == book.state.ladder.rung ? "figure.run.circle.fill" : "circle")
                            .foregroundStyle(i <= book.state.ladder.rung ? Theme.good : Theme.muted)
                        Text(r.label).fontWeight(i == book.state.ladder.rung ? .bold : .regular)
                        Spacer()
                        Text("\(Int(r.totalRunMin)) min").foregroundStyle(Theme.muted).monospacedDigit()
                    }
                }
                Button("Change step…") { pickStep = true }
            }

            Section {
                NavigationLink("Ceiling, floor and warm-up") { ProfileView() }
                LabeledContent("Watch link", value: sync.status)
            }
        }
        .navigationTitle("Ladder")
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
        r.to > r.from ? "arrow.up.circle.fill" : r.to < r.from ? "arrow.down.circle" : "equal.circle"
    }
}
