// Heart-rate limits: the personal ceiling and floor (CoachCore.HrLimits) with the evidence behind
// them, the choice between automatic and by hand, and what shapes them (sex, medication, the cycle).

import SwiftUI
import CoachCore

struct HeartLimitsView: View {
    @EnvironmentObject var coach: CoachStore
    @State private var p = CoachProfile()
    @State private var loaded = false

    private var e: HrLimitsEstimate? { coach.book.state.limits }

    var body: some View {
        List {
            if let e {
                Section { hero(e) }.listRowBackground(Color.clear).listRowInsets(EdgeInsets())
                Section {
                    Picker("Limits", selection: $p.limitsAuto) {
                        Text("Automatic").tag(true); Text("By hand").tag(false)
                    }
                    .pickerStyle(.segmented)
                    if !p.limitsAuto {
                        Stepper("Ceiling \(Int(p.ceilingBaseBpm))", value: $p.ceilingBaseBpm, in: 120...195)
                        Stepper("Floor \(Int(p.floorBpm))", value: $p.floorBpm, in: 90...170)
                        Text("Your estimate says \(Int(e.ceiling)). Talk-test answers still nudge a hand-set ceiling.")
                            .font(.footnote).foregroundStyle(Theme.muted)
                    }
                } footer: {
                    Text(p.limitsAuto ? "Recomputed after every run; the floor moves at most 2 bpm a week, from how your walks go."
                                      : "Your numbers, unchanged until you change them.")
                }
                Section("Why these numbers") {
                    ForEach(e.reasons, id: \.self) { Text($0).font(.subheadline) }
                    if let d = coach.book.dailyCeiling().why { Text("Today: \(d).").font(.subheadline).foregroundStyle(Theme.coral) }
                }
                if !e.observations.isEmpty {
                    Section("Evidence") {
                        ForEach(e.observations.reversed()) { o in
                            HStack {
                                Image(systemName: o.kind == "talk" ? "bubble.left" : o.kind == "dfa" ? "waveform.path.ecg" : "chart.line.uptrend.xyaxis")
                                    .foregroundStyle(Theme.coral).frame(width: 24)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(o.note.sentence).font(.subheadline)
                                    Text("\(o.at.formatted(date: .abbreviated, time: .omitted)) · points to \(Int(o.bpm.rounded())) ±\(Int(o.sd))")
                                        .font(.caption).foregroundStyle(Theme.muted)
                                }
                            }
                        }
                    }
                }
            }
            Section {
                Picker("Sex", selection: $p.sex) { ForEach(Sex.allCases, id: \.self) { Text($0.label).tag($0) } }
                Stepper("Age \(Int(p.age))", value: $p.age, in: 14...90)
                Stepper("Resting heart rate \(Int(p.restingHr))", value: $p.restingHr, in: 35...100)
                Toggle("I take medication that slows my heart rate", isOn: $p.heartMeds)
                if p.sex == .female {
                    Toggle("Use my cycle from Health", isOn: $p.trackCycle)
                    if p.trackCycle, let s = p.lastPeriodStart {
                        Text("Last period started \(s.formatted(date: .abbreviated, time: .omitted))" +
                             (HrLimits.isLuteal(lastPeriodStart: s) ? ": luteal phase, ceiling +2 today." : "."))
                            .font(.footnote).foregroundStyle(Theme.muted)
                    }
                }
            } header: { Text("About you") } footer: {
                Text("Sex sets the maximum-heart-rate formula (Gulati for women). Beta-blockers and similar drugs flatten heart rate, so the estimate leans on your talk tests. The cycle is read only if you turn it on.")
            }
            Section {
                Text("Most accurate: a chest strap that sends beat-to-beat intervals (Polar H10, Garmin HRM). Choose it on the watch under Heart-rate sensor and every run measures your threshold directly.")
                    .font(.footnote).foregroundStyle(Theme.muted)
            }
            Section {
                Button("Save") {
                    let turningCycleOn = p.trackCycle && !coach.book.state.profile.trackCycle
                    coach.setProfile(p)
                    coach.recomputeLimits()
                    if turningCycleOn { Task { await coach.readCycle() } }
                }
                .disabled(p == coach.book.state.profile)
            }
        }
        .dawnList()
        .navigationTitle("Heart-rate limits")
        .onAppear {
            guard !loaded else { return }
            p = coach.book.state.profile
            loaded = true
        }
    }

    private func hero(_ e: HrLimitsEstimate) -> some View {
        let plan = coach.outgoingPlan
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("YOUR ZONE").font(.caption.weight(.bold)).tracking(1.2).foregroundStyle(Theme.sand.opacity(0.8))
                Spacer()
                Text(e.confidence.rawValue.uppercased() + " CONFIDENCE").font(.caption2.weight(.bold))
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Capsule().fill(Theme.sand.opacity(0.15))).foregroundStyle(Theme.sand)
            }
            HStack(alignment: .bottom, spacing: 22) {
                number("\(Int(plan.ceilingBpm))", "ceiling")
                number("\(Int(plan.floorBpm))", "floor")
                Spacer()
                BeatingHeart(size: 34)
            }
            Text("Your aerobic threshold looks like \(Int(e.vt1.rounded())) ±\(Int(e.vt1Sd.rounded())) bpm. Maximum \(Int(e.hrMax)), from \(e.hrMaxSource).")
                .font(.subheadline).foregroundStyle(Theme.sand.opacity(0.85))
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).fill(Theme.night))
        .padding(.horizontal, 16)
    }

    private func number(_ v: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(v).font(Theme.display(44, .heavy)).foregroundStyle(Theme.sunrise)
            Text(label.uppercased()).font(.caption2.weight(.bold)).foregroundStyle(Theme.sand.opacity(0.7))
        }
    }
}
