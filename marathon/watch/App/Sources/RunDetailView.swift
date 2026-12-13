// One run, as a post-run summary. A full-bleed map, the route lit in the heart's colours
// (recovering, in your band, over the ceiling), fading into the title and the three big numbers;
// Share draws a story-sized picture of it. Then the heart, front and centre on a night card
// against your recent average, what stood out, zones, hills, blocks, splits, what the coach
// decided and its log, and Copy for Claude.

import Charts
import MapKit
import SwiftUI
import UIKit
import CoachCore

struct RunDetailView: View {
    @EnvironmentObject var coach: CoachStore
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var strava = StravaSync.shared
    @ObservedObject private var snap = RouteSnap.shared
    let session: CompactSession
    /// Shown full screen straight after a run: a close button instead of back.
    var presented = false

    @State private var copied = false
    @State private var place: String?
    @State private var shareImage: UIImage?
    @State private var sharing = false
    @State private var showLog = false
    @State private var explaining: SummaryMetric?

    /// How clean the run's signals were: heart-rate quality, GPS coverage, where the distance came from.
    private var signalLine: String? {
        let st = session.stats
        var parts: [String] = []
        if let g = st.hrGoodPct { parts.append("Heart rate \(g)% clean" + ((st.hrBandPct ?? 0) >= 50 ? " (armband)" : "")) }
        if let c = st.gpsCoveragePct { parts.append("GPS \(c)% covered") }
        if let by = st.distanceBy { parts.append("distance from the \(by)") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private let heroH: CGFloat = 430

    private struct Point: Identifiable { let id: Int; let t: Double; let v: Double }
    private struct Span: Identifiable { let id: Int; let start: Double; let end: Double }

    private var hrPoints: [Point] {
        zip(session.t, session.cleanHr).enumerated().compactMap { i, p in p.1.map { Point(id: i, t: Double(p.0) / 60, v: Double($0)) } }
    }

    private var altPoints: [Point] {
        guard let alt = session.alt else { return [] }
        return zip(session.t, alt).enumerated().compactMap { i, p in p.1.map { Point(id: i, t: Double(p.0) / 60, v: Double($0) / 10) } }
    }

    private var runSpans: [Span] {
        var out: [Span] = []
        let end = Double(session.t.last ?? 0) / 60
        for (i, l) in session.labels.enumerated() where l.label == "run" {
            let stop = i + 1 < session.labels.count ? Double(session.labels[i + 1].t) / 60 : end
            out.append(Span(id: i, start: Double(l.t) / 60, end: stop))
        }
        return out
    }

    private var coords: [CLLocationCoordinate2D] { RunLook.coords(session) }

    private var summary: RunSummary? {
        let p = coach.book.state.profile
        return RunSummary.make(session, history: coach.runs, restingHr: p.restingHr, hrMax: p.hrMax)
    }

    private struct Stretch: Identifiable { let id: Int; let coords: [CLLocationCoordinate2D]; let zone: RouteZone }

    private var stretches: [Stretch] {
        let c = coords
        guard c.count == session.route.count else { return [] }
        return RouteHeart.stretches(session).enumerated().map { k, s in Stretch(id: k, coords: snap.coords(session, from: s.from, to: s.to), zone: s.zone) }
    }

    var body: some View {
        let sum = summary
        ScrollView {
            VStack(spacing: 0) {
                hero
                titleBlock(sum)
                    .padding(.horizontal, 20)
                    .padding(.top, coords.count >= 2 ? -78 : 0)
                VStack(spacing: 14) {
                    if session.stats.hrCoveragePct < 20 {
                        Card("By time and feel") {
                            Text("No heart rate on this run, so the blocks ran on the clock and the talk test set the effort. Any Bluetooth heart-rate strap, armband or watch in broadcast mode brings the heart back.")
                                .font(.subheadline).foregroundStyle(Theme.muted)
                        }
                    }
                    if let sum, session.stats.hrCoveragePct >= 20 {
                        heartCard(sum)
                        moreHeart(sum)
                        if !sum.story.isEmpty { storyCard(sum.story) }
                        zonesCard(sum.run)
                    } else if let sum, !sum.story.isEmpty {
                        storyCard(sum.story)
                    }
                    paceCard
                    blocksCard
                    TreadmillCalibration(session: session)
                    stravaRow
                    decisionCard
                    logCard
                    RunExportMenu(session: session)
                    claudeCard
                }
                .padding(.horizontal, 16).padding(.top, 22).padding(.bottom, 40)
            }
        }
        .background(Theme.ground.ignoresSafeArea())
        .ignoresSafeArea(edges: .top)
        // Pushed from Runs: the system back button and edge swipe stay; shown after a run: Close.
        .overlay(alignment: .top) { if presented { floatingButtons } }
        .toolbar(presented ? .hidden : .automatic, for: .navigationBar)
        .toolbarBackground(.hidden, for: .navigationBar)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !presented {
                ToolbarItem(placement: .primaryAction) {
                    Button { sharing = true } label: { Image(systemName: "square.and.arrow.up") }.accessibilityLabel("Share")
                }
            }
        }
        .sensoryFeedback(.success, trigger: presented && shareImage != nil)
        .task { snap.snapIfNeeded(session); place = await RunLook.place(coords.first) }
        .task(id: "\(place ?? "")|\(snap.segments[session.startedAt] != nil)") {
            shareImage = await RunShare.image(session, summary: sum, place: place, miles: coach.miles)
            if ProcessInfo.processInfo.arguments.contains("--share"), shareImage != nil { sharing = true }
        }
        .sheet(item: $explaining) { m in
            MetricSheet(metric: m, session: session, comparedWith: summary?.comparedWith ?? 0).environmentObject(coach)
        }
        .sheet(isPresented: $sharing) {
            ShareRunSheet(image: shareImage, title: RunLook.title(session))
                .presentationDetents([.large])
        }
    }

    // MARK: - top

    private var floatingButtons: some View {
        HStack {
            Button { dismiss() } label: { Image(systemName: "xmark") }
                .accessibilityLabel("Close")
            Spacer()
            Button { sharing = true } label: { Image(systemName: "square.and.arrow.up") }
                .accessibilityLabel("Share")
        }
        .buttonStyle(FloatingButton())
        .padding(.horizontal, 16).padding(.top, 4)
    }

    @ViewBuilder
    private var hero: some View {
        if coords.count >= 2 {
            GeometryReader { g in
                let pull = max(0, g.frame(in: .scrollView).minY)
                map
                    .frame(width: g.size.width, height: heroH + pull)
                    .overlay {
                        LinearGradient(stops: [.init(color: Theme.ground.opacity(0.75), location: 0),
                                               .init(color: Theme.ground.opacity(0), location: 0.2),
                                               .init(color: Theme.ground.opacity(0), location: 0.55),
                                               .init(color: Theme.ground, location: 0.97)],
                                       startPoint: .top, endPoint: .bottom)
                            .allowsHitTesting(false)
                    }
                    .offset(y: -pull)
            }
            .frame(height: heroH)
        } else {
            ZStack {
                Theme.night
                BeatingHeart(size: 90)
            }
            .frame(height: 260)
            .overlay(alignment: .bottom) {
                LinearGradient(colors: [.clear, Theme.ground], startPoint: .top, endPoint: .bottom).frame(height: 90)
            }
        }
    }

    private var map: some View {
        Map(initialPosition: .rect(RunLook.rect(coords, top: 0.55, bottom: 0.95, sides: 0.2)), interactionModes: []) {
            ForEach(stretches) { s in
                MapPolyline(coordinates: s.coords)
                    .stroke(RunLook.color(s.zone).opacity(0.25), style: StrokeStyle(lineWidth: 14, lineCap: .round, lineJoin: .round))
            }
            ForEach(stretches) { s in
                MapPolyline(coordinates: s.coords)
                    .stroke(RunLook.color(s.zone), style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
            }
            if let a = coords.first {
                Annotation("Start", coordinate: a, anchor: .center) {
                    Circle().fill(Theme.inkDeep).frame(width: 9, height: 9)
                        .padding(4).background(Circle().fill(.white)).shadow(radius: 2)
                }
                .annotationTitles(.hidden)
            }
            if let b = coords.last {
                Annotation("Finish", coordinate: b, anchor: .center) {
                    Image(systemName: "heart.fill").font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
                        .frame(width: 24, height: 24).background(Circle().fill(Theme.sunrise))
                        .overlay(Circle().stroke(.white, lineWidth: 2)).shadow(color: Theme.coral.opacity(0.5), radius: 6)
                }
                .annotationTitles(.hidden)
            }
        }
        .mapStyle(.standard(elevation: .flat, emphasis: .muted, pointsOfInterest: .excludingAll))
        .mapControlVisibility(.hidden)
    }

    private func titleBlock(_ sum: RunSummary?) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(RunLook.eyebrow(session)).font(.caption.weight(.heavy)).tracking(1.2).foregroundStyle(Theme.coral)
            Text(RunLook.title(session)).font(Theme.display(32, .heavy)).foregroundStyle(Theme.ink)
                .lineLimit(2).minimumScaleFactor(0.8)
            VStack(alignment: .leading, spacing: 6) {
                Label(RunLook.kind(session), systemImage: "heart.circle.fill")
                    .foregroundStyle(Theme.ink)
                if let place { Label(place, systemImage: "mappin.and.ellipse").foregroundStyle(Theme.muted) }
                legend
                RunShoes(session: session).padding(.top, 2)
            }
            .font(.subheadline.weight(.medium))
            if let sum {
                HStack(alignment: .top, spacing: 0) {
                    ForEach(sum.headline.prefix(3)) { m in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(SummaryUnits.label(m, miles: coach.miles).uppercased())
                                .font(.caption2.weight(.bold)).tracking(0.8).foregroundStyle(Theme.muted)
                            Text(m.text(m.value, miles: coach.miles)).font(Theme.display(34, .heavy)).foregroundStyle(Theme.ink)
                                .lineLimit(1).minimumScaleFactor(0.55).monospacedDigit()
                            if let ch = m.change, m.average != nil { DeltaChip(change: ch, better: m.better) }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.top, 10)
            }
            Button { sharing = true } label: {
                HStack(spacing: 8) {
                    if shareImage == nil { ProgressView().tint(Theme.inkDeep) } else { Image(systemName: "square.and.arrow.up") }
                    Text("Share your run")
                }
                .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 15)
                .background(Capsule().fill(Theme.sunrise)).foregroundStyle(Theme.inkDeep)
                .shadow(color: Theme.coral.opacity(0.3), radius: 12, y: 6)
            }
            .buttonStyle(.plain)
            .padding(.top, 8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var legend: some View {
        let present = Set(stretches.map(\.zone))
        return HStack(spacing: 12) {
            ForEach([RouteZone.recovering, .inBand, .over, .running, .walking].filter { present.contains($0) }, id: \.self) { z in
                HStack(spacing: 5) {
                    Capsule().fill(RunLook.color(z)).frame(width: 14, height: 5)
                    Text(z.label)
                }
            }
        }
        .font(.caption.weight(.semibold)).foregroundStyle(Theme.muted)
    }

    // MARK: - the heart

    private func heartCard(_ sum: RunSummary) -> some View {
        let avg = sum.heart.first { $0.key == "avgHr" }
        let shares = RouteHeart.shares(session)
        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 6) {
                Image(systemName: "heart.fill").foregroundStyle(Theme.sunrise).symbolEffect(.pulse, options: .repeating)
                Text("YOUR HEART").font(.caption.weight(.heavy)).tracking(1.4).foregroundStyle(Theme.coral)
            }
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(avg.map { "\(Int($0.value))" } ?? "—").font(Theme.display(58, .heavy)).foregroundStyle(Theme.sand)
                        Text("avg bpm").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.sand.opacity(0.6))
                    }
                    if let avg, let ch = avg.change, let a = avg.average {
                        Text("\(ch >= 0 ? "+" : "−")\(abs(Int((avg.value - a).rounded()))) vs your average of \(Int(a.rounded()))")
                            .font(.caption.weight(.semibold)).foregroundStyle(Theme.sand.opacity(0.6))
                    }
                }
                Spacer()
                if let shares { BandRing(pct: shares.inBand) }
            }
            hrChart.frame(height: 150)
            HStack(spacing: 0) {
                ForEach(sum.heart.filter { ["maxHr", "hrr", "drift"].contains($0.key) }) { m in
                    Button { explaining = m } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(m.title.uppercased()).font(.system(size: 9, weight: .bold)).tracking(0.6).foregroundStyle(Theme.sand.opacity(0.55))
                            .lineLimit(1).minimumScaleFactor(0.8)
                        Text(m.text(m.value, miles: coach.miles))
                            .font(Theme.display(22, .heavy)).foregroundStyle(Theme.sand)
                        if let ch = m.change, m.average != nil { DeltaChip(change: ch, better: m.better, onDark: true) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(20)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).fill(Theme.night))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).stroke(Theme.sand.opacity(0.12)))
        .environment(\.colorScheme, .dark)
    }

    private var hrChart: some View {
        let f = session.plan.floorBpm, c = session.plan.ceilingBpm
        let lo = min(hrPoints.map(\.v).min() ?? f, f) - 5
        return Chart {
            RectangleMark(yStart: .value("floor", f), yEnd: .value("ceiling", c))
                .foregroundStyle(Theme.coral.opacity(0.1))
            ForEach(runSpans) { s in
                RectangleMark(xStart: .value("start", s.start), xEnd: .value("end", s.end), yStart: .value("lo", lo), yEnd: .value("lo2", lo + 3))
                    .foregroundStyle(Theme.coral.opacity(0.7))
            }
            ForEach(hrPoints) { p in
                AreaMark(x: .value("min", p.t), yStart: .value("lo", lo), yEnd: .value("bpm", p.v))
                    .interpolationMethod(.monotone)
                    .foregroundStyle(LinearGradient(colors: [Theme.coral.opacity(0.35), Theme.coral.opacity(0)], startPoint: .top, endPoint: .bottom))
                LineMark(x: .value("min", p.t), y: .value("bpm", p.v))
                    .interpolationMethod(.monotone)
                    .foregroundStyle(Theme.sunrise)
                    .lineStyle(StrokeStyle(lineWidth: 2.2, lineCap: .round))
            }
            RuleMark(y: .value("ceiling", c))
                .foregroundStyle(RunLook.over.opacity(0.8)).lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                .annotation(position: .top, alignment: .trailing) {
                    Text("ceiling \(Int(c))").font(.system(size: 9, weight: .bold)).foregroundStyle(RunLook.over)
                }
            RuleMark(y: .value("floor", f))
                .foregroundStyle(Theme.sky.opacity(0.8)).lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                .annotation(position: .bottom, alignment: .trailing) {
                    Text("floor \(Int(f))").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.sky)
                }
        }
        .chartYScale(domain: lo...(max(hrPoints.map(\.v).max() ?? c, c) + 5))
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 5)) { v in
                AxisValueLabel { if let m = v.as(Double.self) { Text("\(Int(m))′") } }
                    .foregroundStyle(Theme.sand.opacity(0.5))
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { _ in
                AxisGridLine().foregroundStyle(Theme.sand.opacity(0.08))
                AxisValueLabel().foregroundStyle(Theme.sand.opacity(0.5))
            }
        }
    }

    @ViewBuilder
    private func moreHeart(_ sum: RunSummary) -> some View {
        let rest = sum.heart.filter { !["avgHr", "maxHr", "hrr", "drift"].contains($0.key) }
        if !rest.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                    ForEach(rest) { m in
                        Button { explaining = m } label: { HeartTile(metric: m, miles: coach.miles) }.buttonStyle(.plain)
                    }
                }
                Text(sum.comparedWith > 0
                     ? "Compared with the average of your previous \(sum.comparedWith) run\(sum.comparedWith == 1 ? "" : "s"). Coral is better, orange is worse. Tap any number to see how it's worked out."
                     : "Comparisons start from your second run.")
                    .font(.caption).foregroundStyle(Theme.muted).padding(.horizontal, 4)
                if let line = signalLine {
                    Label(line, systemImage: "waveform.path.ecg")
                        .font(.caption).foregroundStyle(Theme.muted).padding(.horizontal, 4)
                }
            }
        }
    }

    private func storyCard(_ story: [String]) -> some View {
        Card("What stood out") {
            ForEach(story, id: \.self) { line in
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "arrow.up.heart.fill").foregroundStyle(Theme.coral).padding(.top, 2)
                    Text(line).font(.subheadline).foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func zonesCard(_ m: RunMetrics) -> some View {
        let total = max(1, m.zoneS.reduce(0, +))
        return Card("Time in heart-rate zones") {
            GeometryReader { g in
                HStack(spacing: 3) {
                    ForEach(0..<6, id: \.self) { z in
                        let share = Double(m.zoneS[z]) / Double(total)
                        if share > 0 {
                            RoundedRectangle(cornerRadius: Theme.Radius.bar, style: .continuous).fill(Self.zoneColors[z])
                                .frame(width: max(4, g.size.width * share - 3))
                        }
                    }
                }
            }
            .frame(height: 16)
            HStack {
                ForEach(0..<6, id: \.self) { z in
                    VStack(spacing: 2) {
                        Text(RunMetrics.zoneNames[z].replacingOccurrences(of: "Below ", with: "<")).font(.caption2.weight(.heavy)).foregroundStyle(Self.zoneColors[z])
                        Text(m.zoneS[z] > 0 ? AppInfo.fmtClock(Double(m.zoneS[z])) : "–").font(.caption2.monospacedDigit()).foregroundStyle(Theme.muted)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
    }

    static let zoneColors: [Color] = Theme.zones

    // MARK: - the rest

    @ViewBuilder
    private var paceCard: some View {
        let splits = session.stats.splits ?? []
        if !altPoints.isEmpty || !splits.isEmpty {
            Card(splits.isEmpty ? "Hills" : "Splits and hills") {
                if !splits.isEmpty {
                    let fastest = splits.map(\.tookS).min() ?? 0
                    let slowest = max(fastest + 1, splits.map(\.tookS).max() ?? 1)
                    ForEach(splits, id: \.n) { s in
                        HStack(spacing: 10) {
                            Text("\(coach.miles ? "Mile" : "Split") \(s.n)").font(.subheadline.weight(.semibold)).frame(width: 64, alignment: .leading)
                            GeometryReader { g in
                                let w = 0.45 + 0.55 * (1 - Double(s.tookS - fastest) / Double(slowest - fastest))
                                Capsule().fill(s.tookS == fastest ? AnyShapeStyle(Theme.sunrise) : AnyShapeStyle(Theme.sky.opacity(0.45)))
                                    .frame(width: g.size.width * w)
                            }
                            .frame(height: 10)
                            Text(AppInfo.fmtClock(Double(s.tookS))).font(.subheadline.monospacedDigit()).frame(width: 52, alignment: .trailing)
                        }
                    }
                }
                if !altPoints.isEmpty {
                    Chart(altPoints) { p in
                        AreaMark(x: .value("min", p.t), y: .value("m", p.v))
                            .interpolationMethod(.monotone)
                            .foregroundStyle(LinearGradient(colors: [Theme.muted.opacity(0.4), Theme.muted.opacity(0.04)], startPoint: .top, endPoint: .bottom))
                    }
                    .chartYScale(domain: .automatic(includesZero: false))
                    .chartXAxis(.hidden)
                    .frame(height: 70)
                    Text("Climbed \(session.stats.ascentM ?? 0) m, descended \(session.stats.descentM ?? 0) m.")
                        .font(.caption).foregroundStyle(Theme.muted)
                }
            }
        }
    }

    @ViewBuilder
    private var blocksCard: some View {
        if let hb = session.stats.hrBlocks {
            Card("The blocks") {
                row("Full blocks", "\(hb.blocksFull) of \(hb.runBlocks) (planned \(hb.blocksPlanned ?? 0))")
                row("Cut by the ceiling", "\(hb.blocksCut)")
                row("Running", "\(hb.runningS / 60) of \((hb.runningTargetS ?? 0) / 60) min")
                row("Peak in blocks", hb.peakRunHr.map { "\($0) (ceiling \(hb.ceilingBpm))" } ?? "—")
                row("Ended by", hb.endedBy ?? "—")
                if let w = hb.warmupSkippedAtS { row("Warm-up skipped at", AppInfo.fmtClock(Double(w))) }
                row("Heart-rate coverage", "\(session.stats.hrCoveragePct)%")
                if let e = session.effort {
                    row("How hard", e.rpe.map { "\($0) of 10" } ?? "—")
                    if let t = e.talk { row("Talk test", t == .easy ? "could talk easily" : t == .just ? "just" : "could not") }
                }
            }
        }
    }

    @ViewBuilder
    private var decisionCard: some View {
        if let r = coach.record(for: session) {
            Card("What the coach decided") {
                Text(r.reason).font(.subheadline).foregroundStyle(Theme.ink)
                Text(r.stepWhy.sentence).font(.footnote).foregroundStyle(Theme.muted)
            }
        }
    }

    private var logCard: some View {
        Card(nil) {
            DisclosureGroup(isExpanded: $showLog) {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(session.log.enumerated()), id: \.offset) { _, l in
                        HStack(alignment: .top, spacing: 8) {
                            Text(AppInfo.fmtClock(Double(l.t))).monospacedDigit().foregroundStyle(Theme.muted)
                            Text(l.msg).foregroundStyle(Theme.ink)
                        }
                        .font(.caption)
                    }
                }
                .padding(.top, 8)
            } label: {
                Text("What the coach did, second by second").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.ink)
            }
            .tint(Theme.coral)
        }
    }

    @ViewBuilder
    private var stravaRow: some View {
        if let url = strava.activityURL(session) {
            Link(destination: url) {
                Label("View on Strava", systemImage: "arrow.up.right.square")
                    .font(.subheadline.weight(.semibold)).foregroundStyle(StravaView.orange)
                    .frame(maxWidth: .infinity).padding(.vertical, 6)
            }
        } else if strava.connected, session.fromWatch {
            Button { Task { await strava.upload(session) } } label: {
                Label(strava.busy ? "Sending to Strava…" : "Send to Strava", systemImage: "arrow.up.forward.app")
                    .font(.subheadline.weight(.semibold)).foregroundStyle(StravaView.orange)
                    .frame(maxWidth: .infinity).padding(.vertical, 6)
            }
            .buttonStyle(.plain).disabled(strava.busy)
        }
    }

    private var claudeCard: some View {
        Button {
            UIPasteboard.general.string = session.json()
            copied = true
            DiagnosticsLog.shared.record("runs", "copied \(session.startedAt)")
        } label: {
            Label(copied ? "Copied" : "Copy run for Claude", systemImage: copied ? "checkmark" : "doc.on.doc")
                .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.muted)
                .frame(maxWidth: .infinity).padding(.vertical, 6)
        }
        .buttonStyle(.plain)
    }

    private func row(_ k: String, _ v: String) -> some View {
        HStack {
            Text(k).foregroundStyle(Theme.muted)
            Spacer()
            Text(v).foregroundStyle(Theme.ink).multilineTextAlignment(.trailing)
        }
        .font(.subheadline)
    }
}

/// A rounded card on the page's ground with an optional small-caps title.
struct Card<Content: View>: View {
    let title: String?
    @ViewBuilder let content: Content

    init(_ title: String?, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let title {
                Text(title.uppercased()).font(.caption.weight(.heavy)).tracking(1).foregroundStyle(Theme.muted)
            }
            content
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).fill(Theme.card))
    }
}

/// Round glass buttons floating over the map.
struct FloatingButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 16, weight: .bold))
            .foregroundStyle(Theme.ink)
            .frame(width: 42, height: 42)
            .background(Circle().fill(.ultraThinMaterial))
            .overlay(Circle().stroke(Theme.ink.opacity(0.08)))
            .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
            .scaleEffect(configuration.isPressed ? 0.92 : 1)
    }
}

/// Share of the heart rate inside the band, as a sunrise ring.
struct BandRing: View {
    let pct: Int

    var body: some View {
        ZStack {
            Circle().stroke(Theme.sand.opacity(0.1), lineWidth: 8)
            Circle().trim(from: 0, to: CGFloat(pct) / 100)
                .stroke(Theme.sunrise, style: StrokeStyle(lineWidth: 8, lineCap: .round))
                .rotationEffect(.degrees(-90))
            VStack(spacing: 0) {
                Text("\(pct)%").font(Theme.display(20, .heavy)).foregroundStyle(Theme.sand)
                Text("IN BAND").font(.system(size: 8, weight: .heavy)).tracking(0.8).foregroundStyle(Theme.sand.opacity(0.55))
            }
        }
        .frame(width: 84, height: 84)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(pct) percent of the run inside your heart-rate band")
    }
}

/// "▲ 4% vs avg", coral when better, grey when level or neutral, orange when worse.
struct DeltaChip: View {
    let change: Double
    let better: Bool?
    var onDark = false

    var body: some View {
        let pct = Int((abs(change) * 100).rounded())
        HStack(spacing: 2) {
            if pct > 0 { Image(systemName: change >= 0 ? "arrow.up" : "arrow.down").font(.system(size: 9, weight: .heavy)) }
            Text(pct == 0 ? "same as avg" : "\(pct)% vs avg")
        }
        .font(.caption2.weight(.semibold))
        .padding(.horizontal, 7).padding(.vertical, 3)
        .background(Capsule().fill(color.opacity(0.16)))
        .foregroundStyle(color)
    }

    private var color: Color {
        better == true ? Theme.coral : better == false ? Theme.caution : (onDark ? Theme.sand.opacity(0.7) : Theme.muted)
    }
}

/// One heart number: value, what it is, and how it compares.
struct HeartTile: View {
    let metric: SummaryMetric
    let miles: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(metric.title.uppercased()).font(.caption2.weight(.bold)).tracking(0.5).foregroundStyle(Theme.muted).lineLimit(1)
                .minimumScaleFactor(0.8)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(metric.text(metric.value, miles: miles)).font(Theme.display(26, .heavy)).foregroundStyle(accent)
                if metric.format == .bpm { Text("bpm").font(.caption2.weight(.semibold)).foregroundStyle(Theme.muted) }
            }
            if let ch = metric.change, let a = metric.average {
                DeltaChip(change: ch, better: metric.better)
                Text("avg \(metric.text(a, miles: miles))").font(.caption2).foregroundStyle(Theme.muted)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).fill(Theme.card))
    }

    private var accent: Color { ["avgHr", "maxHr", "hrr", "bpm"].contains(metric.key) ? Theme.coral : Theme.ink }
}
