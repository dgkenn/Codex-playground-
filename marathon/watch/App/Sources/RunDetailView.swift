// One run: what the coach decided, heart rate against the ceiling and floor with the run blocks
// shaded, the hills, the route, the splits, and the Copy button that hands it to Claude.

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

    var body: some View {
        List {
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

            if coords.count >= 2 {
                Section("Route") {
                    Map(initialPosition: .automatic) {
                        MapPolyline(coordinates: coords).stroke(.blue, lineWidth: 4)
                    }
                    .frame(height: 240)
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
        .navigationTitle(DateText.day(session.startedAt))
    }

    private func row(_ k: String, _ v: String) -> some View {
        LabeledContent(k, value: v)
    }
}
