// One run, as a post-run summary: the route on a map (runs in coral, walks in sky), the headline
// numbers, what stood out, the heart in tiles against your recent average, heart rate against the
// limits with the run blocks shaded, zones, the hills, splits, the coach's decision, and the Copy
// button that hands it to Claude.

import Charts
import MapKit
import SwiftUI
import UIKit
import CoachCore

struct RunDetailView: View {
    @EnvironmentObject var coach: CoachStore
    let session: CompactSession
    @State private var copied = false

    private struct Point: Identifiable { let id: Int; let t: Double; let v: Double }
    private struct Span: Identifiable { let id: Int; let start: Double; let end: Double }

    private var hrPoints: [Point] {
        zip(session.t, session.hr).enumerated().compactMap { i, p in p.1.map { Point(id: i, t: Double(p.0) / 60, v: Double($0)) } }
    }

    private var altPoints: [Point] {
        guard let alt = session.alt else { return [] }
        return zip(session.t, alt).enumerated().compactMap { i, p in p.1.map { Point(id: i, t: Double(p.0) / 60, v: Double($0) / 10) } }
    }

    /// Run blocks, from the labels.
    private var runSpans: [Span] {
        var out: [Span] = []
        let end = Double(session.t.last ?? 0) / 60
        for (i, l) in session.labels.enumerated() where l.label == "run" {
            let stop = i + 1 < session.labels.count ? Double(session.labels[i + 1].t) / 60 : end
            out.append(Span(id: i, start: Double(l.t) / 60, end: stop))
        }
        return out
    }

    private var coords: [CLLocationCoordinate2D] {
        session.route.compactMap { $0.count == 2 ? CLLocationCoordinate2D(latitude: $0[0], longitude: $0[1]) : nil }
    }

    private var summary: RunSummary? {
        let p = coach.book.state.profile
        return RunSummary.make(session, history: coach.runs, restingHr: p.restingHr, hrMax: p.hrMax)
    }

    /// The route in pieces, each a run or a walk (route points are about evenly spaced in time).
    private struct RouteSegment: Identifiable { let id: Int; let coords: [CLLocationCoordinate2D]; let run: Bool }

    private var routeSegments: [RouteSegment] {
        let c = coords
        guard c.count >= 2 else { return [] }
        let total = Double(session.t.last ?? session.stats.durationS)
        func isRun(_ i: Int) -> Bool {
            let t = Int(total * Double(i) / Double(c.count - 1))
            return session.labels.last { $0.t <= t }?.label == "run"
        }
        var out: [(Int, [CLLocationCoordinate2D], Bool)] = []
        var cur: [CLLocationCoordinate2D] = [c[0]], curRun = isRun(0)
        for i in 1..<c.count {
            let r = isRun(i)
            cur.append(c[i])
            if r != curRun { out.append((out.count, cur, curRun)); cur = [c[i]]; curRun = r }
        }
        if cur.count >= 2 { out.append((out.count, cur, curRun)) }
        return out.map { RouteSegment(id: $0.0, coords: $0.1, run: $0.2) }
    }

    var body: some View {
        List {
            Section { hero }
                .listRowBackground(Color.clear).listRowInsets(EdgeInsets())
            if let sum = summary {
                Section { headline(sum) }
                    .listRowBackground(Color.clear).listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                if !sum.story.isEmpty {
                    Section("What stood out") {
                        ForEach(sum.story, id: \.self) { Label($0, systemImage: "heart.text.square.fill").font(.subheadline) }
                    }
                }
                Section {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                        ForEach(sum.heart) { m in HeartTile(metric: m, miles: coach.miles) }
                    }
                    .listRowBackground(Color.clear).listRowInsets(EdgeInsets())
                } header: {
                    Text("Your heart")
                } footer: {
                    Text(sum.comparedWith > 0 ? "Arrows compare with the average of your previous \(sum.comparedWith) run\(sum.comparedWith == 1 ? "" : "s"): coral is better, grey is about the same."
                                              : "Comparisons appear from your second run.")
                }
                zonesSection(sum.run)
            }
            Section {
                Button(copied ? "Copied — paste it into Claude" : "Copy run for Claude") {
                    UIPasteboard.general.string = session.json()
                    copied = true
                    DiagnosticsLog.shared.record("runs", "copied \(session.startedAt)")
                }
                ShareLink("Share run", item: session.json())
            }

            if let r = coach.record(for: session) {
                Section("What it decided") {
                    Text(r.reason).font(.subheadline)
                    Text(r.stepWhy.sentence)
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }

            Section("Heart rate") {
                Chart {
                    ForEach(runSpans) { s in
                        RectangleMark(xStart: .value("start", s.start), xEnd: .value("end", s.end))
                            .foregroundStyle(Color.green.opacity(0.15))
                    }
                    ForEach(hrPoints) { p in
                        LineMark(x: .value("min", p.t), y: .value("bpm", p.v))
                            .interpolationMethod(.monotone)
                    }
                    RuleMark(y: .value("ceiling", session.plan.ceilingBpm))
                        .foregroundStyle(.red).lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    RuleMark(y: .value("floor", session.plan.floorBpm))
                        .foregroundStyle(.blue).lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                }
                .chartYScale(domain: .automatic(includesZero: false))
                .chartXAxisLabel("minutes")
                .frame(height: 220)
                Text("Green: run blocks. Red: ceiling \(Int(session.plan.ceilingBpm)). Blue: floor \(Int(session.plan.floorBpm)).")
                    .font(.caption).foregroundStyle(.secondary)
            }

            if !altPoints.isEmpty {
                Section("Hills") {
                    Chart(altPoints) { p in
                        AreaMark(x: .value("min", p.t), y: .value("m", p.v))
                            .foregroundStyle(Color.brown.opacity(0.35))
                    }
                    .chartYScale(domain: .automatic(includesZero: false))
                    .frame(height: 120)
                    Text("Climb \(session.stats.ascentM ?? 0) m, descent \(session.stats.descentM ?? 0) m (barometer).")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }


            Section("Run") {
                row("Started", DateText.full(session.startedAt))
                row("Duration", AppInfo.fmtClock(Double(session.stats.durationS)))
                row("Distance", "\(AppInfo.fmtMiles(Double(session.stats.distanceM))) mi")
                row("Average pace", session.stats.avgPaceSecKm.map { AppInfo.fmtClock($0 * 1.609344) + " /mi" } ?? "—")
                row("Average heart rate", session.stats.avgHr.map { "\($0)" } ?? "—")
                row("Heart-rate coverage", "\(session.stats.hrCoveragePct)%")
                if let e = session.effort {
                    row("How hard", e.rpe.map { "\($0) of 10" } ?? "—")
                    if let t = e.talk { row("Talk test", t == .easy ? "could talk easily" : t == .just ? "just" : "could not") }
                }
            }

            if let hb = session.stats.hrBlocks {
                Section("Blocks") {
                    row("Full blocks", "\(hb.blocksFull) of \(hb.runBlocks) (planned \(hb.blocksPlanned ?? 0))")
                    row("Cut by the ceiling", "\(hb.blocksCut)")
                    row("Running", "\(hb.runningS / 60) of \((hb.runningTargetS ?? 0) / 60) min")
                    row("Peak in blocks", hb.peakRunHr.map { "\($0) (ceiling \(hb.ceilingBpm))" } ?? "—")
                    row("Ended by", hb.endedBy ?? "—")
                    if let w = hb.warmupSkippedAtS { row("Warm-up skipped at", AppInfo.fmtClock(Double(w))) }
                }
            }

            if let splits = session.stats.splits, !splits.isEmpty {
                Section("Mile splits") {
                    ForEach(splits, id: \.n) { s in
                        row("Mile \(s.n)", AppInfo.fmtClock(Double(s.tookS)))
                    }
                }
            }

            Section("What the coach did") {
                ForEach(Array(session.log.enumerated()), id: \.offset) { _, l in
                    HStack(alignment: .top) {
                        Text(AppInfo.fmtClock(Double(l.t))).monospacedDigit().foregroundStyle(.secondary)
                        Text(l.msg)
                    }
                    .font(.caption)
                }
            }
        }
        .dawnList()
        .navigationTitle(DateText.day(session.startedAt))
        .navigationBarTitleDisplayMode(.inline)
    }

    // MARK: - summary pieces

    private var hero: some View {
        ZStack(alignment: .bottomLeading) {
            if coords.count >= 2 {
                Map(initialPosition: .automatic, interactionModes: []) {
                    ForEach(routeSegments) { seg in
                        MapPolyline(coordinates: seg.coords)
                            .stroke(seg.run ? Theme.coral : Theme.sky, style: StrokeStyle(lineWidth: seg.run ? 6 : 4, lineCap: .round, lineJoin: .round))
                    }
                    if let a = coords.first {
                        Annotation("Start", coordinate: a) { Circle().fill(.green).frame(width: 14, height: 14).overlay(Circle().stroke(.white, lineWidth: 2)) }
                    }
                    if let b = coords.last {
                        Annotation("Finish", coordinate: b) { Circle().fill(Theme.inkDeep).frame(width: 14, height: 14).overlay(Circle().stroke(.white, lineWidth: 3)) }
                    }
                }
                .mapStyle(.standard(elevation: .flat, emphasis: .muted, pointsOfInterest: .excludingAll))
                .frame(height: 330)
            } else {
                Theme.night.frame(height: 200)
            }
            LinearGradient(colors: [.clear, Theme.inkDeep.opacity(0.85)], startPoint: .center, endPoint: .bottom)
                .frame(height: 330).allowsHitTesting(false)
            VStack(alignment: .leading, spacing: 4) {
                Text(DateText.full(session.startedAt).uppercased()).font(.caption.weight(.bold)).tracking(1).foregroundStyle(Theme.sand.opacity(0.85))
                Text(session.title.replacingOccurrences(of: "Run-walk: ", with: "Run-walk · ")).font(Theme.display(24, .heavy)).foregroundStyle(Theme.sand)
                HStack(spacing: 12) {
                    Label("runs", systemImage: "circle.fill").foregroundStyle(Theme.coral)
                    Label("walks", systemImage: "circle.fill").foregroundStyle(Theme.sky)
                }
                .font(.caption2.weight(.semibold)).labelStyle(.titleAndIcon)
            }
            .padding(18)
        }
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .padding(.horizontal, 16)
    }

    private func headline(_ sum: RunSummary) -> some View {
        HStack(spacing: 0) {
            ForEach(sum.headline.prefix(3)) { m in
                VStack(alignment: .leading, spacing: 2) {
                    Text(m.text(m.value, miles: coach.miles)).font(Theme.display(30, .heavy)).minimumScaleFactor(0.6).lineLimit(1)
                    Text(unitLabel(m).uppercased()).font(.caption2.weight(.bold)).tracking(0.6).foregroundStyle(.secondary)
                    if let ch = m.change, m.average != nil {
                        DeltaChip(change: ch, better: m.better)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.vertical, 8)
    }

    private func unitLabel(_ m: SummaryMetric) -> String {
        switch m.key {
        case "distance": return coach.miles ? "miles" : "km"
        case "pace": return coach.miles ? "min / mi" : "min / km"
        default: return m.title
        }
    }

    @ViewBuilder
    private func zonesSection(_ m: RunMetrics) -> some View {
        let total = max(1, m.zoneS.reduce(0, +))
        Section {
            GeometryReader { g in
                HStack(spacing: 2) {
                    ForEach(0..<6, id: \.self) { z in
                        let share = Double(m.zoneS[z]) / Double(total)
                        if share > 0 {
                            RoundedRectangle(cornerRadius: 4).fill(Self.zoneColors[z])
                                .frame(width: max(3, g.size.width * share - 2))
                        }
                    }
                }
            }
            .frame(height: 22)
            HStack {
                ForEach(0..<6, id: \.self) { z in
                    VStack(spacing: 1) {
                        Text(RunMetrics.zoneNames[z].replacingOccurrences(of: "Below ", with: "<")).font(.caption2.weight(.bold)).foregroundStyle(Self.zoneColors[z])
                        Text(AppInfo.fmtClock(Double(m.zoneS[z]))).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        } header: { Text("Time in heart-rate zones") }
    }

    static let zoneColors: [Color] = [.gray.opacity(0.5), Theme.sky, .green, Theme.gold, Theme.coral, .red]

    private func row(_ k: String, _ v: String) -> some View {
        LabeledContent(k, value: v)
    }
}

/// "▲ 4% vs avg", coral when better, grey when level or neutral, orange when worse.
struct DeltaChip: View {
    let change: Double
    let better: Bool?

    var body: some View {
        let pct = Int((abs(change) * 100).rounded())
        HStack(spacing: 2) {
            Image(systemName: change >= 0 ? "arrow.up" : "arrow.down").font(.system(size: 9, weight: .heavy))
            Text(pct == 0 ? "same as avg" : "\(pct)% vs avg")
        }
        .font(.caption2.weight(.semibold))
        .padding(.horizontal, 6).padding(.vertical, 2)
        .background(Capsule().fill(color.opacity(0.16)))
        .foregroundStyle(color)
    }

    private var color: Color { better == true ? Theme.coral : better == false ? .orange : .secondary }
}

/// One heart number: value, what it is, and how it compares.
struct HeartTile: View {
    let metric: SummaryMetric
    let miles: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(metric.title.uppercased()).font(.caption2.weight(.bold)).tracking(0.5).foregroundStyle(.secondary).lineLimit(1)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(metric.text(metric.value, miles: miles)).font(Theme.display(26, .heavy)).foregroundStyle(accent)
                if metric.format == .bpm { Text("bpm").font(.caption2.weight(.semibold)).foregroundStyle(.secondary) }
            }
            if let ch = metric.change, let a = metric.average {
                DeltaChip(change: ch, better: metric.better)
                Text("avg \(metric.text(a, miles: miles))").font(.caption2).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 16).fill(Theme.card))
    }

    private var accent: Color { ["avgHr", "maxHr", "hrr", "bpm"].contains(metric.key) ? Theme.coral : Theme.ink }
}
