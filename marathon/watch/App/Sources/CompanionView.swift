// The iPhone during a run the watch is leading. The watch keeps the phase, the clock and the heart; this
// screen has what there is no room for on a wrist: the way you have come, when you will be home, where
// heart rate is heading, and how the blocks compare. It opens by itself when a watch run is on and the
// app is opened, and it can pause the run. With the phone at home none of this is missed: the watch
// does not wait for it.

import Charts
import CoachCore
import MapKit
import SwiftUI
import UIKit

/// The live link's state on the iPhone (CoachCore.Companion does the thinking).
@MainActor
final class RunCompanion: ObservableObject {
    static let shared = RunCompanion()

    @Published private(set) var run = Companion()
    /// The companion screen is up.
    @Published var open = false
    private var closedFor: Double?
    private var askedAt = Date.distantPast

    static let speakerKey = "zonetwo.voice.phoneSpeaker"
    /// Speak the watch's cues from this iPhone's speaker, not only through headphones.
    var phoneSpeaker: Bool {
        get { UserDefaults.standard.bool(forKey: Self.speakerKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.speakerKey); objectWillChange.send() }
    }

    func receive(_ s: LiveSnapshot) {
        let new = run.now?.startedAt != s.startedAt
        if run.receive(s) { askTrail() }
        if new {
            DiagnosticsLog.shared.record("live", "watch run on, \(AppInfo.fmtClock(s.t)) in")
            show()
        }
    }

    func trail(_ d: Data) {
        guard let t = try? JSONDecoder().decode(LiveTrail.self, from: d) else { return }
        run.receive(t)
        DiagnosticsLog.shared.record("live", "trail received: \(t.rows.count) rows, \(t.route.count) points")
    }

    /// The watch finished. If this phone was recording along, one copy is enough.
    func ended(watchS: Double, startedAt: Double?) {
        if let s = startedAt, let mine = run.now?.startedAt, abs(s - mine) > 1 { return }
        run.end()
        open = false
        PhoneRun.shared.watchFinished(watchS: watchS)
    }

    /// The run's file is here, so it is over, even if the watch's goodbye was missed.
    func sessionArrived(_ startedAt: Date) {
        if let mine = run.now?.startedAt, abs(startedAt.timeIntervalSince1970 - mine) < 2 { run.end(); open = false }
    }

    /// The app came to the front: catch up, and show the run unless the runner closed it.
    func foreground() {
        guard run.inProgress() else { return }
        askTrail()
        show()
    }

    private func show() {
        guard UIApplication.shared.applicationState == .active, !PhoneRun.shared.running, closedFor != run.now?.startedAt else { return }
        open = true
    }

    func close() { closedFor = run.now?.startedAt; open = false }

    private func askTrail() {
        guard Date().timeIntervalSince(askedAt) > 10 else { return }
        askedAt = Date()
        Connectivity.shared.askWatch("trail")
    }

    func ask(_ what: String) { Connectivity.shared.askWatch(what) }

    /// Screenshots (`--companion`): the real coach twenty minutes into a run on the demo route.
    func demo() {
        let plan = RunPlan(ceilingBpm: 165, floorBpm: 133, runMin: 4, reps: 5, walkMin: 2, warmupMin: 5)
        let start = Date().addingTimeInterval(-1290)
        let coach = RunCoach(plan: plan, startedAt: start)
        coach.homeGuide = HomeGuide()
        var hr = 104.0, dist = 0.0
        for s in 0...1290 {
            let run = coach.phase == .run
            hr = run ? min(163, max(hr, 128) + 0.15 + 0.01 * Double(coach.rep)) : max(112, hr - 0.45)
            dist += run ? 2.4 : 1.5
            let p = DemoRoute.at(dist)
            coach.location(t: Double(s), lat: p.lat, lon: p.lon)
            _ = coach.tick(t: Double(s), hr: hr, distanceM: dist, altitudeM: 4 + 3 * sin(dist / 180), cadence: run ? 166 : 112)
        }
        let p = DemoRoute.at(dist)
        var m = LiveSnapshot(startedAt: start.timeIntervalSince1970, sentAt: Date().timeIntervalSince1970, t: 1290, phase: coach.phase)
        m.rep = coach.rep; m.reps = plan.reps; m.phaseElapsed = coach.phaseElapsed
        m.phaseTargetS = coach.phase == .run ? 240 : 120
        m.hr = Int(hr); m.fromBand = true; m.distanceM = dist; m.paceMps = 2.4; m.cadence = 166; m.ascentM = 18
        m.ceiling = 165; m.floor = 133; m.remainingS = coach.remainingS; m.turnInS = coach.home?.turnInS
        m.lat = p.lat; m.lon = p.lon; m.battery = 0.71
        m.done = coach.blocks.blocks.filter { $0.kind == .run }.map { DoneBlock(seconds: Int($0.durationS), peakHr: $0.peakHr.map { Int($0) }, cut: $0.cut) }
        run.receive(m)
        run.receive(coach.recorder.liveTrail())
        open = true
    }
}

struct CompanionView: View {
    @EnvironmentObject var coach: CoachStore
    @ObservedObject private var live = RunCompanion.shared
    @State private var speaker = RunCompanion.shared.phoneSpeaker
    @State private var card = LiveRun.duringWatchRuns

    private var miles: Bool { coach.miles }
    private var unit: String { miles ? "mi" : "km" }

    var body: some View {
        ZStack(alignment: .top) {
            Theme.night.ignoresSafeArea()
            if let s = live.run.now {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        map(s)
                        Group {
                            // Only the clocks tick every second; the map and the charts move with the watch's updates.
                            TimelineView(.periodic(from: .now, by: 1)) { tl in
                                VStack(alignment: .leading, spacing: 14) {
                                    headline(s, tl.date)
                                    notes(tl.date)
                                }
                            }
                            heart(s)
                            blocks(s)
                            tiles(s)
                            splits
                            controls(s)
                        }
                        .padding(.horizontal, 16)
                    }
                    .padding(.bottom, 32)
                }
                .ignoresSafeArea(edges: .top)
                .overlay(alignment: .top) { TimelineView(.periodic(from: .now, by: 1)) { tl in bar(tl.date) } }
            } else {
                Text("No run on the watch right now.").foregroundStyle(Theme.sand).padding(.top, 120)
            }
        }
        .foregroundStyle(Theme.sand)
        .environment(\.colorScheme, .dark)
    }

    // MARK: top

    private func bar(_ now: Date) -> some View {
        HStack {
            Button { live.close() } label: { Image(systemName: "chevron.down") }
                .buttonStyle(FloatingButton()).accessibilityLabel("Close")
            Spacer()
            let link = live.run.link(at: now)
            HStack(spacing: 6) {
                Circle().fill(link == .live ? Theme.good : Theme.caution).frame(width: 8, height: 8)
                Text(linkText(link)).font(.caption.weight(.semibold)).foregroundStyle(Theme.ink)
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(Capsule().fill(.ultraThinMaterial))
        }
        .padding(.horizontal, 16).padding(.top, 4)
    }

    private func linkText(_ l: Companion.Link) -> String {
        switch l {
        case .live: return "Live from your watch"
        case let .quiet(s): return "Watch out of range \(AppInfo.fmtClock(s)), still recording"
        default: return "Finished"
        }
    }

    private struct Stretch: Identifiable { let id: Int; let zone: RouteZone; var pts: [CLLocationCoordinate2D] }

    /// The line so far in the summary's colours, from the heart rate nearest each point in time.
    private func stretches(_ s: LiveSnapshot) -> [Stretch] {
        var out: [Stretch] = [], k = 0
        let rows = live.run.rows
        for p in live.run.route where p.count == 3 {
            while k + 1 < rows.count, Double(rows[k + 1].t) <= p[0] { k += 1 }
            let z = RouteHeart.zone(rows.indices.contains(k) ? rows[k].hr.map(Double.init) : nil, floor: Double(s.floor), ceiling: Double(s.ceiling))
            let c = CLLocationCoordinate2D(latitude: p[1], longitude: p[2])
            if var last = out.last {
                last.pts.append(c); out[out.count - 1] = last
                if last.zone != z { out.append(Stretch(id: out.count, zone: z, pts: [c])) }
            } else { out.append(Stretch(id: 0, zone: z, pts: [c])) }
        }
        return out
    }

    @ViewBuilder
    private func map(_ s: LiveSnapshot) -> some View {
        let parts = stretches(s)
        let all = parts.flatMap(\.pts)
        if all.count >= 2 {
            Map(position: .constant(.rect(RunLook.rect(all, top: 0.5, bottom: 0.25, sides: 0.25))), interactionModes: []) {
                ForEach(parts) { p in
                    MapPolyline(coordinates: p.pts)
                        .stroke(RunLook.color(p.zone), style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
                }
                if let here = all.last {
                    Annotation("You", coordinate: here, anchor: .center) {
                        Circle().fill(Theme.coral).frame(width: 14, height: 14).padding(4).background(Circle().fill(.white)).shadow(radius: 3)
                    }
                    .annotationTitles(.hidden)
                }
            }
            .mapStyle(.standard(elevation: .flat, pointsOfInterest: .excludingAll))
            .mapControlVisibility(.hidden)
            .frame(height: 330)
        } else {
            Color.clear.frame(height: 96)
        }
    }

    // MARK: the run

    private func headline(_ s: LiveSnapshot, _ now: Date) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                if let done = live.run.finish(at: now) {
                    let left = max(0, done.timeIntervalSince(now))
                    Text("\(Int((left / 60).rounded(.up)))").font(Theme.display(64, .heavy).monospacedDigit())
                    Text("min to go").font(.title3.weight(.semibold)).foregroundStyle(Theme.sand.opacity(0.7))
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("done about").font(.caption).foregroundStyle(Theme.sand.opacity(0.6))
                        Text(done.formatted(date: .omitted, time: .shortened)).font(.title3.weight(.bold).monospacedDigit())
                    }
                } else {
                    Text(AppInfo.fmtClock(live.run.elapsed(at: now))).font(Theme.display(64, .heavy).monospacedDigit())
                }
            }
            if let p = live.run.progress(at: now) {
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Theme.sand.opacity(0.12))
                        Capsule().fill(Theme.coral).frame(width: g.size.width * p)
                    }
                }
                .frame(height: 6)
            }
            Text("\(phaseWord(s)) · \(dist(s.distanceM)) \(unit) · \(AppInfo.fmtClock(live.run.elapsed(at: now)))")
                .font(.subheadline.weight(.semibold).monospacedDigit()).foregroundStyle(Theme.sand.opacity(0.75))
        }
    }

    @ViewBuilder
    private func notes(_ now: Date) -> some View {
        let n = live.run.notes(at: now)
        if !n.isEmpty {
            panel {
                ForEach(n) { x in
                    Label { Text(x.text).font(.subheadline) } icon: { Image(systemName: icon(x.kind)).foregroundStyle(tone(x.kind)) }
                }
            }
        }
    }

    private struct Beat: Identifiable { let id: Int; let min: Double; let hr: Double }

    @ViewBuilder
    private func heart(_ s: LiveSnapshot) -> some View {
        let from = Int(s.t) - 720
        let pts = live.run.rows.filter { $0.t >= from }.compactMap { r in r.hr.map { Beat(id: r.t, min: Double(r.t) / 60, hr: Double($0)) } }
        if pts.count >= 4 {
            let f = Double(s.floor), c = Double(s.ceiling)
            let lo = min(pts.map(\.hr).min() ?? f, f) - 6, hi = max(pts.map(\.hr).max() ?? c, c) + 8
            panel("Last 12 minutes") {
                Chart {
                    RectangleMark(yStart: .value("floor", f), yEnd: .value("ceiling", c)).foregroundStyle(Theme.coral.opacity(0.1))
                    ForEach(pts) { p in
                        LineMark(x: .value("min", p.min), y: .value("bpm", p.hr))
                            .interpolationMethod(.monotone).foregroundStyle(Theme.coral)
                            .lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    }
                    if let last = pts.last {
                        PointMark(x: .value("min", last.min), y: .value("bpm", last.hr)).foregroundStyle(Theme.sand).symbolSize(50)
                            .annotation(position: .top) { Text("\(Int(last.hr))").font(.caption.weight(.bold).monospacedDigit()) }
                    }
                    RuleMark(y: .value("ceiling", c)).foregroundStyle(Theme.bad.opacity(0.8)).lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                        .annotation(position: .top, alignment: .leading) { Text("ceiling \(s.ceiling)").font(.caption2.weight(.bold)).foregroundStyle(Theme.bad) }
                    RuleMark(y: .value("floor", f)).foregroundStyle(Theme.sky.opacity(0.8)).lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                        .annotation(position: .bottom, alignment: .leading) { Text("floor \(s.floor)").font(.caption2.weight(.bold)).foregroundStyle(Theme.sky) }
                }
                .chartYScale(domain: lo...hi)
                .chartXScale(domain: (pts.first?.min ?? 0)...((pts.last?.min ?? 1) + 0.4))
                .chartXAxis(.hidden)
                .chartYAxis(.hidden)
                .frame(height: 150)
            }
        }
    }

    /// Each block as long as it lasted, with its peak; the current one filling; the rest to come.
    @ViewBuilder
    private func blocks(_ s: LiveSnapshot) -> some View {
        let total = max(s.reps, s.done.count + (s.phase == .run ? 1 : 0))
        if total > 1 {
            let full = max(Double(s.done.map(\.seconds).max() ?? 1), s.phase == .run ? s.phaseTargetS ?? 1 : 1)
            panel("Blocks") {
                HStack(alignment: .bottom, spacing: 6) {
                    ForEach(0..<total, id: \.self) { i in
                        VStack(spacing: 4) {
                            if i < s.done.count {
                                let b = s.done[i]
                                Text(b.peakHr.map { "\($0)" } ?? " ").font(.caption2.weight(.semibold).monospacedDigit())
                                RoundedRectangle(cornerRadius: Theme.Radius.bar, style: .continuous).fill(b.cut ? Theme.caution : Theme.good)
                                    .frame(height: max(6, 54 * Double(b.seconds) / full))
                                Text(AppInfo.fmtClock(Double(b.seconds))).font(.caption2.monospacedDigit()).foregroundStyle(Theme.sand.opacity(0.6))
                            } else {
                                let here = i == s.done.count && s.phase == .run
                                Text(" ").font(.caption2)
                                RoundedRectangle(cornerRadius: Theme.Radius.bar, style: .continuous).fill(here ? Theme.coral : Theme.sand.opacity(0.14))
                                    .frame(height: here ? max(6, 54 * min(1, s.phaseElapsed / full)) : 54)
                                Text(here ? "now" : " ").font(.caption2).foregroundStyle(Theme.sand.opacity(0.6))
                            }
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
                if s.done.contains(where: \.cut) || s.done.contains(where: { $0.peakHr != nil }) {
                    Text("Peak heart rate above, time below. Amber: the ceiling ended it early.").font(.caption).foregroundStyle(Theme.sand.opacity(0.6))
                }
            }
        }
    }

    private func tiles(_ s: LiveSnapshot) -> some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
            tile("Average pace", pace(live.run.averageMps), "/\(unit)")
            tile("Cadence", s.cadence.map(String.init) ?? "—", "spm")
            tile("Climb", miles ? "\(Int((s.ascentM * 3.28084).rounded()))" : "\(Int(s.ascentM.rounded()))", miles ? "ft" : "m")
            if let w = s.powerW { tile("Power", "\(w)", "W") }
            tile("Watch battery", s.battery.map { "\(Int(($0 * 100).rounded()))" } ?? "—", "%")
            tile("Heart rate from", s.noSensor ? "time" : s.fromBand ? "armband" : "wrist", "")
        }
    }

    @ViewBuilder
    private var splits: some View {
        let sp = live.run.splits(miles: miles)
        if !sp.isEmpty {
            panel("Splits") {
                ForEach(Array(sp.enumerated()), id: \.offset) { i, x in
                    HStack {
                        Text("\(unit) \(i + 1)").foregroundStyle(Theme.sand.opacity(0.7))
                        Spacer()
                        Text(AppInfo.fmtClock(x)).font(.body.weight(.semibold).monospacedDigit())
                    }
                }
            }
        }
    }

    private func controls(_ s: LiveSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Button { live.ask(s.paused ? "resume" : "pause") } label: {
                    Label(s.paused ? "Resume" : "Pause", systemImage: s.paused ? "play.fill" : "pause.fill").frame(maxWidth: .infinity)
                }
                .tint(s.paused ? Theme.good : Theme.caution)
                if s.phase == .warmup {
                    Button { live.ask("skip") } label: { Text("Skip warm-up").frame(maxWidth: .infinity) }.tint(Theme.good)
                }
            }
            .buttonStyle(.bordered).controlSize(.large)
            .disabled(live.run.link() != .live)
            Toggle("Speak cues from this iPhone's speaker", isOn: $speaker)
                .onChange(of: speaker) { live.phoneSpeaker = speaker }
            Text("With headphones on this iPhone, cues play in them by themselves. Otherwise the watch speaks.")
                .font(.caption).foregroundStyle(Theme.sand.opacity(0.6))
            Toggle("Show watch runs on the lock screen", isOn: $card)
                .onChange(of: card) { LiveRun.duringWatchRuns = card }
            Text("Off is best: Apple copies the lock-screen card to the watch, where it can cover the run.")
                .font(.caption).foregroundStyle(Theme.sand.opacity(0.6))
            Text("End the run on the watch.").font(.caption).foregroundStyle(Theme.sand.opacity(0.6))
        }
        .font(.subheadline)
        .tint(Theme.coral)
    }

    // MARK: parts

    private func panel<C: View>(_ title: String? = nil, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title { Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.sand.opacity(0.7)) }
            content()
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).fill(Theme.sand.opacity(0.07)))
    }

    private func tile(_ name: String, _ v: String, _ u: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(name).font(.caption).foregroundStyle(Theme.sand.opacity(0.6))
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(v).font(Theme.display(22, .bold).monospacedDigit()).lineLimit(1).minimumScaleFactor(0.7)
                Text(u).font(.caption).foregroundStyle(Theme.sand.opacity(0.6))
            }
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.tile, style: .continuous).fill(Theme.sand.opacity(0.07)))
    }

    private func dist(_ m: Double) -> String { String(format: "%.2f", m / (miles ? 1609.344 : 1000)) }
    private func pace(_ v: Double?) -> String { v.map { AppInfo.fmtClock((miles ? 1609.344 : 1000) / max(0.3, $0)) } ?? "—" }

    private func phaseWord(_ s: LiveSnapshot) -> String {
        if s.paused { return "Paused" }
        switch s.phase {
        case .warmup: return "Warming up"
        case .run: return s.rep > s.reps ? "Extra block \(s.rep - s.reps)" : "Block \(s.rep) of \(s.reps)"
        case .walk: return "Walking, block \(s.rep + 1) next"
        case .cooldown: return "Cooling down"
        case .done: return "Done"
        }
    }

    private func icon(_ k: CompanionNote.Kind) -> String {
        switch k {
        case .toCeiling: return "arrow.up.heart.fill"
        case .toFloor: return "arrow.down.heart.fill"
        case .cutBlocks: return "tortoise.fill"
        case .drift: return "thermometer.medium"
        case .steady: return "checkmark.circle.fill"
        case .turn: return "arrow.uturn.backward"
        case .fuel: return "takeoutbag.and.cup.and.straw.fill"
        case .battery: return "battery.25"
        }
    }

    private func tone(_ k: CompanionNote.Kind) -> Color {
        switch k {
        case .toCeiling, .cutBlocks, .drift, .battery: return Theme.caution
        case .toFloor: return Theme.sky
        case .steady: return Theme.good
        case .turn, .fuel: return Theme.coral
        }
    }
}

/// On Today while a watch run is on and its screen is closed.
struct RunInProgressRow: View {
    @ObservedObject private var live = RunCompanion.shared

    var body: some View {
        if live.run.inProgress(), let s = live.run.now {
            Section {
                Button { live.open = true } label: {
                    HStack {
                        Label("Run on your watch", systemImage: "applewatch.radiowaves.left.and.right").font(.headline)
                        Spacer()
                        Text(AppInfo.fmtClock(live.run.elapsed())).monospacedDigit()
                        if let h = s.hr { Label("\(h)", systemImage: "heart.fill").foregroundStyle(Theme.coral).monospacedDigit() }
                    }
                }
                .tint(Theme.ink)
            }
        }
    }
}

// MARK: - one Start

/// Start, whatever the runner has with them: the watch when there is one and it answers, otherwise this
/// iPhone, without asking which.
@MainActor
final class RunLauncher: ObservableObject {
    static let shared = RunLauncher()

    @Published private(set) var asking = false
    @Published var phoneRun = false
    /// Set when the watch did not answer: the iPhone starts by itself after a countdown.
    @Published private(set) var handover: String?

    var lead: RunDevices.Lead {
        let c = Connectivity.shared
        return RunDevices.lead(paired: c.watchPaired, watchAppInstalled: c.watchAppInstalled)
    }

    func start(_ coach: CoachStore) {
        guard !asking else { return }
        if RunCompanion.shared.run.inProgress() { RunCompanion.shared.open = true; return }
        guard lead == .watch else { onPhone(); return }
        asking = true
        let tapped = Date()
        Task {
            if let problem = await coach.startOnWatch() {
                handOver(problem)
                return
            }
            while Date().timeIntervalSince(tapped) < RunDevices.watchAnswerS {
                if let s = RunCompanion.shared.run.now, s.startedAt > tapped.timeIntervalSince1970 - 5 { asking = false; return }
                if !asking { return }                    // cancelled, or started on the phone meanwhile
                try? await Task.sleep(for: .milliseconds(500))
            }
            handOver("no answer in \(Int(RunDevices.watchAnswerS)) s")
        }
    }

    private func handOver(_ why: String) {
        guard asking else { return }
        asking = false
        DiagnosticsLog.shared.record("watch", "start handed to the iPhone: \(why)")
        handover = "Your watch isn't answering, so this iPhone will coach the run. If the watch joins later, it takes over."
        phoneRun = true
    }

    /// This iPhone alone, chosen or because there is no watch.
    func onPhone() { asking = false; handover = nil; phoneRun = true }

    func clearHandover() { handover = nil }
}
