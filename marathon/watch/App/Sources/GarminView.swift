// More → Garmin. Two ways a Garmin runner uses Zone Two:
// 1. Their runs come in through Apple Health: Garmin Connect writes every activity (with heart rate)
//    there, and Zone Two imports it, ticks off the plan day, and learns from it. Works today.
// 2. The Zone Two coach on the Garmin watch itself (marathon/garmin, a Connect IQ app): heart-rate
//    run/walk blocks, strong buzzes, a lap per block. Its plan is set in Garmin Connect's app settings;
//    this screen shows the exact numbers to enter. (Sending the plan straight to the watch needs
//    Garmin's Connect IQ mobile SDK: the next step.)

import SwiftUI
import CoachCore

struct GarminView: View {
    @EnvironmentObject var coach: CoachStore
    @ObservedObject private var garmin = GarminLink.shared
    @State private var importing = false
    @State private var message: String?

    private var garminRuns: [CompactSession] {
        coach.runs.filter { $0.fromHealth && $0.notes.localizedCaseInsensitiveContains("garmin") }
    }

    var body: some View {
        List {
            Section {
                step(1, "Open the Garmin Connect app, then tap More (☰) and Settings.")
                step(2, "Choose Connected Apps, then Apple Health.")
                step(3, "Turn on Activities and Heart rate.")
                Button(importing ? "Looking…" : "Bring in Garmin runs now") {
                    importing = true
                    Task {
                        message = await coach.importFromHealth(all: true, days: 180) ?? "Nothing new yet."
                        importing = false
                    }
                }
                .disabled(importing)
                if let message { Text(message).font(.footnote).foregroundStyle(Theme.muted) }
                if let last = garminRuns.first, let d = DateParse.iso(last.startedAt) {
                    LabeledContent("Last Garmin run", value: d.formatted(date: .abbreviated, time: .shortened))
                    LabeledContent("Garmin runs here", value: "\(garminRuns.count)")
                }
            } header: {
                Text("Your Garmin runs, here")
            } footer: {
                Text("Every run you record on your Garmin then arrives in Zone Two on its own: progress, your heart-rate limits and the plan all learn from it.")
            }

            Section {
                LabeledContent("Status", value: garmin.status)
                Button(garmin.devices.isEmpty ? "Link my Garmin watch" : "Change watch") { garmin.chooseWatch() }
                if !garmin.devices.isEmpty {
                    Button("Send today's plan now") { garmin.send(coach.outgoingPlan) }
                }
            } header: {
                Text("Same plan as your Apple Watch")
            } footer: {
                Text("Link once (Garmin Connect opens to pick the watch) and every change to your plan goes straight to the Zone Two app on your Garmin: no settings to type.")
            }
            Section {
                planRow("Ceiling (bpm)", "\(Int(coach.outgoingPlan.ceilingBpm))")
                planRow("Floor (bpm)", "\(Int(coach.outgoingPlan.floorBpm))")
                planRow("Run block (minutes)", RunPlan.minutesText(coach.outgoingPlan.runMin))
                planRow("Run blocks", "\(coach.outgoingPlan.reps)")
                planRow("Walk (minutes, most)", RunPlan.minutesText(coach.outgoingPlan.walkMin))
                planRow("Warm-up walk (minutes)", RunPlan.minutesText(coach.outgoingPlan.warmupMin))
            } header: {
                Text("Or set it by hand")
            } footer: {
                Text("The Zone Two Garmin app coaches the same heart-rate blocks on your wrist: two strong buzzes at every run/walk change, every block a lap. Without linking: in Garmin Connect go to your watch, then Activities & Apps, Zone Two, Settings, and enter these numbers.")
            }
        }
        .dawnList()
        .navigationTitle("Garmin")
    }

    private func step(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(n)").font(Theme.display(15, .heavy)).foregroundStyle(Theme.coral).frame(width: 18)
            Text(text).font(.subheadline)
        }
    }

    private func planRow(_ k: String, _ v: String) -> some View {
        LabeledContent(k) { Text(v).font(.body.monospacedDigit().weight(.semibold)).foregroundStyle(Theme.ink) }
    }
}
