// What makes runners trust a coach for years: a promise about their data, every number explained,
// training that responds, a race plan by heart, a plan a coach or club can follow, and free live
// tracking for the people who worry.

import Charts
import SwiftUI
import UIKit
import CoachCore

// MARK: - The promise

struct PromiseView: View {
    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    BeatingHeart(size: 40)
                    Text("Your heart, your data").font(Theme.display(26, .heavy))
                    Text("Our promise, written down so you can hold us to it.").foregroundStyle(Theme.muted)
                }
                .padding(.vertical, 6)
            }
            Section {
                promise("lock.open", "Never paywalled", "Everything worked out from your own runs (summaries, heart-rate limits, progress, load, every chart) stays free, for good. If we ever charge, it is for extra coaching, never for your own numbers.")
                promise("square.and.arrow.up", "Always yours to take", "Export any run (GPX, CSV, TCX), all runs, your plan as a calendar, or a full backup, any time. Send runs to Strava. No lock-in.")
                promise("function", "Every number explained", "Tap any number to see how it is worked out, from what, and how sure it is.")
                promise("hand.raised", "Never sold", "Your health data is not sold, shared for advertising, or used to train anyone's models. It lives on your phone; anything that leaves it, you switch on.")
                promise("applewatch.side.right", "Any wearable", "Apple Watch, Garmin, any Bluetooth heart-rate sensor, or none at all.")
            }
        }
        .dawnList()
        .navigationTitle("Our promise")
    }

    private func promise(_ icon: String, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon).font(.title3).foregroundStyle(Theme.coral).frame(width: 28)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(text).font(.subheadline).foregroundStyle(Theme.muted)
            }
        }
        .padding(.vertical, 4)
    }
}

// MARK: - How a number is worked out

struct MetricSheet: View {
    @EnvironmentObject var coach: CoachStore
    let metric: SummaryMetric
    let session: CompactSession
    let comparedWith: Int

    var body: some View {
        let info = MetricInfo.of(metric.key)
        let history = series()
        NavigationStack {
            List {
                Section {
                    HStack(alignment: .firstTextBaseline) {
                        Text(metric.text(metric.value, miles: coach.miles)).font(Theme.display(40, .heavy)).foregroundStyle(Theme.coral)
                        if let a = metric.average { Text("avg \(metric.text(a, miles: coach.miles))").foregroundStyle(Theme.muted) }
                    }
                    if history.count >= 3 {
                        Chart(Array(history.enumerated()), id: \.offset) { i, v in
                            LineMark(x: .value("run", i), y: .value(metric.title, v)).interpolationMethod(.monotone).foregroundStyle(Theme.coral)
                            PointMark(x: .value("run", i), y: .value(metric.title, v)).foregroundStyle(i == history.count - 1 ? Theme.coral : Theme.sky)
                        }
                        .chartXAxis(.hidden)
                        .chartYScale(domain: .automatic(includesZero: false))
                        .frame(height: 120)
                        Text("Your last \(history.count) runs, this one last.").font(.caption).foregroundStyle(Theme.muted)
                    }
                }
                Section("How it's worked out") { Text(info.how) }
                Section("From") { Text(info.inputs) }
                Section("How sure") {
                    Text(MetricInfo.confidence(hrCoveragePct: session.stats.hrCoveragePct, comparedWith: comparedWith,
                                               needsHr: !["distance", "pace", "cadence"].contains(metric.key),
                                               hrGoodPct: session.stats.hrGoodPct,
                                               needsGps: ["distance", "pace", "bpm"].contains(metric.key),
                                               gpsCoveragePct: session.stats.gpsCoveragePct))
                    if let by = session.stats.distanceBy, ["distance", "pace"].contains(metric.key) {
                        Text("Distance from the \(by).").font(.footnote).foregroundStyle(Theme.muted)
                    }
                }
                Section("Worth knowing") { Text(info.caveat).foregroundStyle(Theme.muted) }
            }
            .dawnList()
            .navigationTitle(info.title)
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium, .large])
    }

    /// This metric over the last ten runs up to this one.
    private func series() -> [Double] {
        let p = coach.book.state.profile
        let runs = coach.runs.filter { $0.startedAt <= session.startedAt }.sorted { $0.startedAt < $1.startedAt }.suffix(10)
        return runs.compactMap { r -> Double? in
            guard let m = RunMetrics.of(r, restingHr: p.restingHr, hrMax: p.hrMax) else { return nil }
            switch metric.key {
            case "avgHr": return r.stats.avgHr.map(Double.init)
            case "maxHr": return (r.stats.hrBlocks?.peakRunHr ?? r.stats.maxHr).map(Double.init)
            case "bpm": return m.beatsPerMile
            case "hrr": return m.hrr60
            case "drift": return m.driftPct
            case "full": return m.fullBlocksPct
            case "wpb": return m.wattsPerBeat
            case "cadence": return m.cadence
            case "load": return m.trimp
            case "easy":
                let t = m.zoneS.reduce(0, +)
                return t > 0 ? Double(m.zoneS[0] + m.zoneS[1] + m.zoneS[2]) / Double(t) * 100 : nil
            default: return nil
            }
        }
    }
}

// MARK: - Is it working? (Plan)

struct ResponseCard: View {
    @EnvironmentObject var coach: CoachStore

    var body: some View {
        if let r = coach.trainingResponse, !coach.responseApplied {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Label(r.verdict == .progress ? "You're responding well" : r.verdict == .absorb ? "Time to absorb" : "Holding steady",
                          systemImage: r.verdict == .progress ? "arrow.up.heart.fill" : r.verdict == .absorb ? "leaf.fill" : "equal.circle")
                        .font(.headline).foregroundStyle(r.verdict == .absorb ? Theme.caution : Theme.coral)
                    ForEach(r.reasons, id: \.self) { Text($0).font(.footnote).foregroundStyle(Theme.muted) }
                    if r.verdict != .hold {
                        Button(r.verdict == .progress ? "Grow this week 5%" : "Make this week 10% lighter") { coach.applyResponse() }
                            .buttonStyle(.borderedProminent).tint(Theme.coral)
                    }
                }
                .padding(.vertical, 4)
            } header: { Text("Is it working?") } footer: {
                Text("Every week the plan checks the last three: what got done, and whether your heart is doing more for less. Plans that only follow a calendar go flat; this one follows you.")
            }
        }
        if coach.planFinished {
            Section {
                Label("Plan complete. Build the next block from where you are now.", systemImage: "flag.checkered").font(.subheadline)
            }
        }
    }
}

// MARK: - Race day (Plan)

struct RacePlanView: View {
    @EnvironmentObject var coach: CoachStore
    @State private var sent: String?

    var body: some View {
        List {
            if let meta = coach.plan?.meta, let d = meta.request.goal.distanceM, let v = meta.paces?.vdot {
                let segs = RacePacing.plan(distanceM: d, vdot: v, hrMax: meta.request.hrMax)
                Section {
                    Text(TrainingPaces.clock(Daniels.raceSeconds(vdot: v, distanceM: d))).font(Theme.display(44, .heavy)).foregroundStyle(Theme.coral)
                    Text("Predicted \(meta.request.goal.label) at today's fitness. Even effort, not even pace: heart rate capped until the last stretch, then race it.")
                        .font(.subheadline).foregroundStyle(Theme.muted)
                }
                Section("Stretch by stretch") {
                    ForEach(Array(segs.enumerated()), id: \.offset) { _, s in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(dist(s.fromM) + "–" + dist(s.toM)).font(.subheadline.weight(.semibold))
                                Spacer()
                                Text(TrainingPaces.text(s.paceSecKm, miles: coach.miles)).font(.subheadline.monospacedDigit())
                                Text(s.hrCap.map { "≤\($0)" } ?? "race").font(.subheadline.monospacedDigit().weight(.bold))
                                    .foregroundStyle(s.hrCap == nil ? Theme.coral : Theme.ink).frame(width: 56, alignment: .trailing)
                            }
                            Text(s.note).font(.caption).foregroundStyle(Theme.muted)
                        }
                    }
                }
                Section {
                    Button("Send race plan to Apple Watch for race day") {
                        Task {
                            let session = PlanSession(day: TrainingPlan.dayIndex(meta.raceDate), title: "Race", type: "race",
                                                      workout: RacePacing.workout(segs, name: "\(meta.request.goal.label) race plan"))
                            let ok = await WatchWorkouts.authorize() ? await WatchWorkouts.schedule(session, on: meta.raceDate) : false
                            sent = ok ? "On your watch for race morning, in the Workout app." : "Couldn't schedule it; allow Zone Two in the Workout app."
                        }
                    }
                    if let sent { Text(sent).font(.footnote).foregroundStyle(Theme.muted) }
                } footer: {
                    Text("Each stretch is a step with its pace range; its name carries the heart-rate cap. Fuelling reminders apply on race day too.")
                }
            } else {
                Text("A race plan needs a race goal and a fitness score: add a recent race or time trial in Plan → Edit plan.")
            }
        }
        .dawnList()
        .navigationTitle("Race-day plan")
    }

    private func dist(_ m: Double) -> String { coach.miles ? String(format: "%.1f", m / 1609.344) : String(format: "%.0f", m / 1000) }
}

// MARK: - Coach, club and the people at home

struct ShareCoachView: View {
    @EnvironmentObject var coach: CoachStore
    @ObservedObject var live = LiveTrackSender.shared
    @State private var weekImage: Image?

    var body: some View {
        List {
            Section {
                if let p = coach.plan {
                    ShareLink(item: icsFile(p)) { Label("Share my plan as a calendar", systemImage: "calendar.badge.plus") }
                }
                if let weekImage {
                    ShareLink(item: weekImage, preview: SharePreview("My running week", image: weekImage)) {
                        Label("Share my week", systemImage: "photo")
                    }
                }
                ShareLink(item: AllRunsExport.file(coach.runs)) { Label("Share all my runs (CSV)", systemImage: "tablecells") }
            } header: { Text("Coach or club") } footer: {
                Text("The calendar opens in any calendar app with every session and its purpose; the week card shows what got done. Free, always.")
            }
            Section {
                Toggle("Live tracking", isOn: Binding(get: { live.on }, set: { live.on = $0 }))
                if live.on {
                    ShareLink(item: LiveTrack.link(live.topic), message: Text("Follow my run live")) {
                        Label("Send the link to someone", systemImage: "link")
                    }
                    Text(LiveTrack.link(live.topic).absoluteString).font(.caption.monospaced()).foregroundStyle(Theme.muted).textSelection(.enabled)
                    Button("New link (the old one stops)") { live.newLink() }.font(.footnote)
                }
            } header: { Text("People at home") } footer: {
                Text("While you run (watch or phone), your phase, distance, heart rate and a map link go to ntfy.sh every minute and at every change, under a private link only the people you send it to know. They open it in a browser, or in the free ntfy app for notifications. Free; nothing is sent unless this is on.")
            }
        }
        .dawnList()
        .navigationTitle("Share")
        .task { weekImage = renderWeek() }
    }

    private func icsFile(_ p: TrainingPlan) -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("zone-two-plan.ics")
        try? PlanCalendar.ics(p, from: Date(), miles: coach.miles).write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    @MainActor private func renderWeek() -> Image? {
        let r = ImageRenderer(content: WeekCard(coach: coach).frame(width: 360, height: 450))
        r.scale = 3
        return r.uiImage.map { Image(uiImage: $0) }
    }
}

/// The last seven days, for a coach or a club chat.
struct WeekCard: View {
    let coach: CoachStore

    var body: some View {
        let since = Date().addingTimeInterval(-7 * 86_400)
        let week = coach.runs.filter { (DateParse.iso($0.startedAt) ?? .distantPast) >= since }
        let km = week.reduce(0) { $0 + Double($1.stats.distanceM) / 1000 }
        let mins = week.reduce(0) { $0 + $1.stats.durationS } / 60
        let hrs = week.compactMap { $0.stats.avgHr }
        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 6) {
                Image(systemName: "heart.fill").foregroundStyle(Theme.sunrise)
                Text("ZONE TWO · MY WEEK").font(.system(size: 12, weight: .heavy, design: .rounded)).tracking(2)
            }
            Text(coach.miles ? String(format: "%.1f mi", km / 1.609344) : String(format: "%.1f km", km)).font(Theme.display(54, .heavy))
            Text("\(week.count) run\(week.count == 1 ? "" : "s") · \(mins) min" + (hrs.isEmpty ? "" : " · avg heart \(hrs.reduce(0, +) / hrs.count)"))
                .font(.headline).opacity(0.8)
            ForEach(week.prefix(6), id: \.startedAt) { r in
                HStack {
                    Text(DateParse.iso(r.startedAt)?.formatted(.dateTime.weekday(.abbreviated)) ?? "").frame(width: 40, alignment: .leading).opacity(0.6)
                    Text(r.title.replacingOccurrences(of: "Run-walk: ", with: "")).lineLimit(1)
                    Spacer()
                    Text(coach.miles ? String(format: "%.1f mi", Double(r.stats.distanceM) / 1609.344) : String(format: "%.1f km", Double(r.stats.distanceM) / 1000))
                        .monospacedDigit()
                }
                .font(.subheadline)
            }
            Spacer()
            Text("Run by heart.").font(.caption.weight(.semibold)).opacity(0.5)
        }
        .padding(26)
        .foregroundStyle(Theme.sand)
        .background(Theme.night)
    }
}

/// Live tracking through ntfy.sh: a private topic, an update a minute and at every phase change.
@MainActor
final class LiveTrackSender: ObservableObject {
    static let shared = LiveTrackSender()
    @Published var on: Bool = UserDefaults.standard.bool(forKey: "zonetwo.live.on") {
        didSet { UserDefaults.standard.set(on, forKey: "zonetwo.live.on"); if on && topic.isEmpty { newLink() } }
    }
    @Published private(set) var topic: String = UserDefaults.standard.string(forKey: "zonetwo.live.topic") ?? ""
    private var lastSent = Date.distantPast
    private var lastPhase = ""
    private var startedAt: Date?

    func newLink() {
        topic = LiveTrack.newTopic()
        UserDefaults.standard.set(topic, forKey: "zonetwo.live.topic")
    }

    func update(phase: String, rep: Int, reps: Int, distanceM: Double, hr: Int?, lat: Double?, lon: Double?, miles: Bool) {
        guard on, !topic.isEmpty else { return }
        if startedAt == nil { startedAt = Date() }
        let changed = phase != lastPhase
        guard changed || Date().timeIntervalSince(lastSent) >= 60 else { return }
        lastSent = Date(); lastPhase = phase
        let m = LiveTrack.message(phase: phase, rep: rep, reps: reps, distanceM: distanceM, hr: hr,
                                  elapsedS: Date().timeIntervalSince(startedAt ?? Date()), lat: lat, lon: lon, miles: miles)
        post(m, tags: changed ? "runner" : nil)
        if phase == "done" { startedAt = nil; lastPhase = "" }
    }

    private func post(_ m: (title: String, body: String, click: String?), tags: String?) {
        var r = URLRequest(url: LiveTrack.link(topic))
        r.httpMethod = "POST"
        r.httpBody = Data(m.body.utf8)
        r.setValue(m.title, forHTTPHeaderField: "Title")
        if let c = m.click { r.setValue(c, forHTTPHeaderField: "Click") }
        if let tags { r.setValue(tags, forHTTPHeaderField: "Tags") }
        URLSession.shared.dataTask(with: r) { _, resp, err in
            if let err { DiagnosticsLog.shared.record("live-track", "send failed: \(err.localizedDescription)") }
            else if let code = (resp as? HTTPURLResponse)?.statusCode, code != 200 { DiagnosticsLog.shared.record("live-track", "HTTP \(code)") }
        }.resume()
    }
}
