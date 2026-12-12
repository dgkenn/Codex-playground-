// Progress: what the runs say about fitness (heartbeats per mile, recovery, drift, pace), how the
// weeks add up (running minutes, load, zones, consistency), and records. Watch runs and imported
// web runs are measured the same way (CoachCore.ProgressReport).

import Charts
import SwiftUI
import CoachCore

struct TrendsView: View {
    @EnvironmentObject var coach: CoachStore
    @State private var page: Page = .fitness

    enum Page: String, CaseIterable, Identifiable {
        case fitness = "Fitness", volume = "Volume", records = "Records"
        var id: String { rawValue }
    }

    private var report: ProgressReport {
        let p = coach.book.state.profile
        return ProgressReport(sessions: coach.runs, restingHr: p.restingHr, hrMax: p.hrMax)
    }

    var body: some View {
        let r = report
        List {
            Section {
                Picker("Page", selection: $page) {
                    ForEach(Page.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            }
            if r.runs.count < 2 {
                Section {
                    Text("Progress fills in after two runs. Import your Bluefy runs from More → Backup to start with your history.")
                        .foregroundStyle(Theme.muted)
                }
            }
            switch page {
            case .fitness: FitnessPage(r: r)
            case .volume: VolumePage(r: r)
            case .records: RecordsPage(r: r)
            }
        }
        .dawnList()
        .navigationTitle("Progress")
    }
}

// MARK: - pieces

/// "▼ 4%  better", coloured by whether the change is good.
struct TrendChip: View {
    let trend: Trend?
    var body: some View {
        if let t = trend {
            let good = t.improving
            HStack(spacing: 3) {
                Image(systemName: t.change >= 0 ? "arrow.up.right" : "arrow.down.right")
                Text("\(Int((abs(t.change) * 100).rounded()))%")
                Text(good == true ? "better" : good == false ? "worse" : "steady")
            }
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(Capsule().fill((good == true ? Theme.good : good == false ? Theme.caution : Theme.muted).opacity(0.18)))
            .foregroundStyle(good == true ? Theme.good : good == false ? Theme.caution : Theme.muted)
        }
    }
}

struct ChartHeader: View {
    let title: String
    var value: String?
    var trend: Trend?
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.headline)
            Spacer()
            if let v = value { Text(v).font(.title3.bold().monospacedDigit()) }
            TrendChip(trend: trend)
        }
    }
}

struct Tile: View {
    let title: String
    let value: String
    var detail: String?
    var tint: Color = .primary
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title.uppercased()).font(.caption2.weight(.semibold)).tracking(0.5).foregroundStyle(Theme.muted)
            Text(value).font(.title2.bold().monospacedDigit()).foregroundStyle(tint)
                .minimumScaleFactor(0.6).lineLimit(1)
            if let d = detail { Text(d).font(.caption).foregroundStyle(Theme.muted).lineLimit(2) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(12)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.tile, style: .continuous).fill(Theme.card))
    }
}

private func caption(_ s: String) -> some View {
    Text(s).font(.caption).foregroundStyle(Theme.muted)
}

private let zoneColors: [Color] = Theme.zones

// MARK: - Fitness

private struct FitnessPage: View {
    @EnvironmentObject var coach: CoachStore
    let r: ProgressReport
    private var vo2: [HealthPoint] { coach.vo2 }

    var body: some View {
        let headlines = r.headlines
        if !headlines.isEmpty {
            Section("What has changed") {
                ForEach(headlines, id: \.self) { Text($0).font(.subheadline) }
            }
        }
        Section {
            ChartHeader(title: "Heartbeats per mile", value: r.runs.last?.beatsPerMile.map { "\(Int($0.rounded()))" },
                        trend: r.beatsPerMileTrend)
            Chart(r.runs.filter { $0.beatsPerMile != nil }) { m in
                LineMark(x: .value("day", m.date, unit: .day), y: .value("beats", m.beatsPerMile!))
                    .interpolationMethod(.monotone)
                PointMark(x: .value("day", m.date, unit: .day), y: .value("beats", m.beatsPerMile!))
                    .foregroundStyle(m.fromWatch ? Theme.coral : Theme.sky)
            }
            .chartYScale(domain: .automatic(includesZero: false))
            .frame(height: 170)
            caption("Beats spent per mile inside the run blocks. Lower means a stronger heart: the same running costs less. Blue points are web-app runs.")
        }
        Section {
            ChartHeader(title: "Recovery in the walks", value: r.runs.last?.hrr60.map { "\(Int($0.rounded())) bpm" },
                        trend: r.recoveryTrend)
            Chart {
                ForEach(r.runs.filter { $0.hrr60 != nil }) { m in
                    BarMark(x: .value("day", m.date, unit: .day), y: .value("drop", m.hrr60!))
                        .foregroundStyle(Theme.sky)
                }
            }
            .frame(height: 150)
            caption("How far heart rate falls in the first minute of each walk (median). Higher is fitter; over 25 is good.")
            if let last = r.runs.last(where: { $0.toFloorS != nil }), let s = last.toFloorS {
                LabeledContent("Back to the floor, last run", value: "\(ProgressReport.clock(s)) min")
                    .font(.subheadline)
            }
        }
        if !vo2.isEmpty {
            Section {
                ChartHeader(title: "Cardio fitness (VO₂ max)", value: vo2.last.map { String(format: "%.1f", $0.value) })
                Chart(vo2) { p in
                    LineMark(x: .value("day", p.date, unit: .day), y: .value("VO2", p.value))
                        .interpolationMethod(.monotone)
                    PointMark(x: .value("day", p.date, unit: .day), y: .value("VO2", p.value))
                }
                .foregroundStyle(Theme.coral)
                .chartYScale(domain: .automatic(includesZero: false))
                .frame(height: 150)
                caption("Apple's estimate from outdoor walks and runs with the watch (ml/kg/min). It moves slowly: a point or two over a few months is real progress.")
            }
        }
        if r.runs.contains(where: { $0.wattsPerBeat != nil }) {
            Section {
                ChartHeader(title: "Watts per heartbeat", value: r.runs.last?.wattsPerBeat.map { String(format: "%.2f", $0) },
                            trend: r.wattsPerBeatTrend)
                Chart(r.runs.filter { $0.wattsPerBeat != nil }) { m in
                    LineMark(x: .value("day", m.date, unit: .day), y: .value("W/bpm", m.wattsPerBeat!))
                    PointMark(x: .value("day", m.date, unit: .day), y: .value("W/bpm", m.wattsPerBeat!))
                }
                .foregroundStyle(Theme.caution)
                .chartYScale(domain: .automatic(includesZero: false))
                .frame(height: 140)
                caption("Running power (from the watch) per beat in the run blocks. Higher is fitter, and unlike beats per mile it is not fooled by hills, wind or GPS.")
            }
        }
        if r.runs.contains(where: { $0.cadence != nil }) {
            Section {
                ChartHeader(title: "Cadence in the run blocks", value: r.runs.last?.cadence.map { "\(Int($0.rounded())) spm" })
                Chart {
                    RuleMark(y: .value("lo", 160)).foregroundStyle(Theme.good.opacity(0.5)).lineStyle(StrokeStyle(dash: [4, 4]))
                    RuleMark(y: .value("hi", 180)).foregroundStyle(Theme.good.opacity(0.5)).lineStyle(StrokeStyle(dash: [4, 4]))
                    ForEach(r.runs.filter { $0.cadence != nil }) { m in
                        PointMark(x: .value("day", m.date, unit: .day), y: .value("spm", m.cadence!))
                    }
                }
                .chartYScale(domain: .automatic(includesZero: false))
                .frame(height: 130)
                caption("Steps per minute. Short, quick steps (between the dashed lines, 160–180) land softer and spare shins and knees; it rises by itself as running gets easier.")
            }
        }
        Section {
            ChartHeader(title: "Pace in the run blocks", value: r.runs.last?.runPaceSecMi.map { ProgressReport.clock($0) + "/mi" },
                        trend: r.paceTrend)
            Chart(r.runs.filter { $0.runPaceSecMi != nil }) { m in
                LineMark(x: .value("day", m.date, unit: .day), y: .value("min/mi", m.runPaceSecMi! / 60))
                PointMark(x: .value("day", m.date, unit: .day), y: .value("min/mi", m.runPaceSecMi! / 60))
            }
            .chartYScale(domain: .automatic(includesZero: false, reversed: true))
            .frame(height: 150)
            caption("Information, not a target: heart rate sets the pace. It quickens by itself as fitness comes.")
        }
        Section {
            ChartHeader(title: "Cardiac drift", value: r.runs.last?.driftPct.map { String(format: "%.0f%%", $0) },
                        trend: r.driftTrend)
            Chart {
                RuleMark(y: .value("good", 5)).foregroundStyle(Theme.good.opacity(0.5)).lineStyle(StrokeStyle(dash: [4, 4]))
                ForEach(r.runs.filter { $0.driftPct != nil }) { m in
                    PointMark(x: .value("day", m.date, unit: .day), y: .value("drift", m.driftPct!))
                        .foregroundStyle(m.driftPct! <= 5 ? Theme.good : m.driftPct! <= 10 ? Theme.caution : Theme.bad)
                }
            }
            .frame(height: 140)
            caption("How much less running each beat buys in the second half of the blocks than the first. Under 5% (dashed) is a well-paced aerobic run; it falls as endurance builds.")
        }
        Section {
            ChartHeader(title: "Peak heart rate in the blocks")
            Chart {
                ForEach(r.runs.filter { $0.peakRunHr != nil }) { m in
                    PointMark(x: .value("day", m.date, unit: .day), y: .value("bpm", m.peakRunHr!))
                    LineMark(x: .value("day", m.date, unit: .day), y: .value("bpm", m.peakRunHr!))
                    if let c = m.ceilingBpm {
                        RuleMark(x: .value("day", m.date, unit: .day), yStart: .value("c", Double(c) - 0.5), yEnd: .value("c", Double(c) + 0.5))
                            .foregroundStyle(Theme.bad)
                    }
                }
            }
            .chartYScale(domain: .automatic(includesZero: false))
            .frame(height: 150)
            caption("Red ticks: the ceiling that day. Room under it on a longer step is fitness.")
        }
        Section {
            ChartHeader(title: "Blocks run in full", value: r.runs.last?.fullBlocksPct.map { "\(Int($0.rounded()))%" })
            Chart(r.runs.filter { $0.fullBlocksPct != nil }) { m in
                BarMark(x: .value("day", m.date, unit: .day), y: .value("%", m.fullBlocksPct!))
                    .foregroundStyle(m.fullBlocksPct! >= 99 ? Theme.good : Theme.caution)
            }
            .chartYScale(domain: 0...100)
            .frame(height: 120)
            caption("Blocks that ran their whole time rather than being cut short at the ceiling. All of them, twice running, is what moves you up a step.")
        }
    }
}

// MARK: - Volume

private struct VolumePage: View {
    let r: ProgressReport

    var body: some View {
        let thisWeek = r.weeks.last, lastWeek = r.weeks.dropLast().last
        Section {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                Tile(title: "This week", value: "\((thisWeek?.runningS ?? 0) / 60) min",
                     detail: "running · \(thisWeek?.runs ?? 0) run\(thisWeek?.runs == 1 ? "" : "s")" +
                        (lastWeek.map { " · last week \($0.runningS / 60)" } ?? ""))
                if let ratio = r.loadRatio {
                    Tile(title: "Load", value: String(format: "%.1f×", ratio), detail: ProgressReport.loadWords(ratio),
                         tint: ratio > 1.5 ? Theme.bad : ratio > 1.3 ? Theme.caution : ratio < 0.8 ? Theme.sky : Theme.good)
                } else {
                    Tile(title: "Load", value: "\(Int(r.load(days: 7).rounded()))", detail: "this week; the ratio appears after 3 weeks")
                }
                Tile(title: "Streak", value: "\(r.streakWeeks) wk", detail: "weeks in a row with 2+ runs")
                Tile(title: "Last 28 days", value: "\(r.runsLast28Days) runs",
                     detail: String(format: "%.1f mi", r.runs.filter { $0.date > Date().addingTimeInterval(-28 * 86_400) }
                        .reduce(0) { $0 + Double($1.distanceM) } / 1609.344))
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
        }
        let series = r.fitnessSeries(days: 90)
        if series.count >= 14, let last = series.last {
            Section {
                ChartHeader(title: "Fitness, fatigue and form", value: String(format: "%+.0f", last.form))
                Chart {
                    ForEach(series) { d in
                        LineMark(x: .value("day", d.date, unit: .day), y: .value("load", d.fitness), series: .value("s", "Fitness"))
                            .foregroundStyle(Theme.coral).interpolationMethod(.monotone)
                        LineMark(x: .value("day", d.date, unit: .day), y: .value("load", d.fatigue), series: .value("s", "Fatigue"))
                            .foregroundStyle(Theme.sky.opacity(0.8)).interpolationMethod(.monotone)
                        AreaMark(x: .value("day", d.date, unit: .day), y: .value("form", d.form))
                            .foregroundStyle((d.form >= 0 ? Theme.good : Theme.caution).opacity(0.18))
                    }
                }
                .frame(height: 180)
                caption("Coral: fitness (six weeks of load). Blue: fatigue (the last week). Shaded: form, the difference. Today you're \(ProgressReport.formWords(last.form)).")
            }
        }
        Section {
            ChartHeader(title: "Running per week")
            Chart(r.weeks) { w in
                BarMark(x: .value("week", w.start, unit: .weekOfYear), y: .value("min", Double(w.runningS) / 60))
                    .foregroundStyle(Theme.good)
                    .annotation(position: .top) {
                        if w.runs > 0 { Text("\(w.runs)").font(.caption2).foregroundStyle(Theme.muted) }
                    }
            }
            .frame(height: 170)
            caption("Minutes spent running (not walking), by Monday-week. The number on each bar is how many runs.")
        }
        Section {
            ChartHeader(title: "Training load per week")
            let avg = r.weeks.suffix(5).dropLast().map(\.trimp)
            Chart {
                ForEach(r.weeks) { w in
                    BarMark(x: .value("week", w.start, unit: .weekOfYear), y: .value("load", w.trimp))
                        .foregroundStyle(Theme.coral.opacity(0.85))
                }
                if !avg.isEmpty {
                    RuleMark(y: .value("usual", avg.reduce(0, +) / Double(avg.count)))
                        .foregroundStyle(Theme.muted).lineStyle(StrokeStyle(dash: [4, 4]))
                }
            }
            .frame(height: 150)
            caption("Heart-rate-weighted minutes (TRIMP): harder minutes count for more. Dashed: your recent usual week. Keep any week under about 1.3× it.")
        }
        Section {
            ChartHeader(title: "Time in heart-rate zones")
            Chart {
                ForEach(r.weeks) { w in
                    ForEach(0..<6, id: \.self) { z in
                        BarMark(x: .value("week", w.start, unit: .weekOfYear), y: .value("min", Double(w.zoneS[z]) / 60))
                            .foregroundStyle(by: .value("zone", RunMetrics.zoneNames[z]))
                    }
                }
            }
            .chartForegroundStyleScale(domain: RunMetrics.zoneNames, range: zoneColors)
            .frame(height: 180)
            let total = r.weeks.suffix(4).reduce(0) { $0 + $1.zoneS.reduce(0, +) }
            let easy = r.weeks.suffix(4).reduce(0) { $0 + $1.zoneS[0] + $1.zoneS[1] + $1.zoneS[2] }
            caption(total > 0 ? "Last four weeks: \(Int((Double(easy) / Double(total) * 100).rounded()))% at Z2 or below. Base building wants about 80% or more."
                              : "Zones from heart-rate reserve (resting to maximum): Z1 50%, Z2 60%, Z3 70%, Z4 80%, Z5 90%.")
        }
        Section {
            ChartHeader(title: "Ladder step")
            Chart(r.runs.filter { $0.rung != nil }) { m in
                LineMark(x: .value("day", m.date, unit: .day), y: .value("step", m.rung! + 1))
                    .interpolationMethod(.stepEnd)
                PointMark(x: .value("day", m.date, unit: .day), y: .value("step", m.rung! + 1))
            }
            .chartYScale(domain: 1...12)
            .frame(height: 140)
            caption("The step each run was planned at. Step 10 is 30 minutes of continuous running.")
        }
        Section {
            ChartHeader(title: "Heart-rate signal")
            Chart(r.runs) { m in
                BarMark(x: .value("day", m.date, unit: .day), y: .value("%", m.hrCoveragePct))
                    .foregroundStyle(m.hrCoveragePct >= 90 ? Theme.good : m.hrCoveragePct >= 75 ? Theme.caution : Theme.bad)
            }
            .chartYScale(domain: 0...100)
            .frame(height: 110)
            caption("Share of each run with a heart-rate reading. Under 90% means the armband or its link dropped out; those runs' numbers are rougher.")
        }
    }
}

// MARK: - Records

private struct RecordsPage: View {
    @EnvironmentObject var coach: CoachStore
    let r: ProgressReport

    var body: some View {
        Section("Personal bests") {
            if r.records.isEmpty { Text("Records appear after your first run.").foregroundStyle(Theme.muted) }
            ForEach(r.records) { rec in
                let s = coach.runs.first { $0.startedAt == rec.startedAt }
                NavigationLink {
                    if let s { RunDetailView(session: s) }
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(rec.title)
                            Spacer()
                            Text(rec.value).font(.body.bold().monospacedDigit())
                        }
                        Text(DateText.day(rec.startedAt)).font(.caption).foregroundStyle(Theme.muted)
                    }
                }
            }
        }
        Section("Totals") {
            LabeledContent("Runs", value: "\(r.runs.count)")
            LabeledContent("Time running", value: AppInfo.fmtClock(Double(r.runs.reduce(0) { $0 + $1.runningS })))
            LabeledContent("Time out", value: AppInfo.fmtClock(Double(r.runs.reduce(0) { $0 + $1.durationS })))
            LabeledContent("Distance", value: AppInfo.fmtMiles(Double(r.runs.reduce(0) { $0 + $1.distanceM })) + " mi")
            if let first = r.runs.first { LabeledContent("Since", value: first.date.formatted(date: .abbreviated, time: .omitted)) }
        }
        Section("Decisions") {
            let recs = coach.book.state.records.filter { $0.stepWhy != "imported" }.reversed()
            if recs.isEmpty { Text("Each watch run's verdict appears here.").foregroundStyle(Theme.muted) }
            ForEach(Array(recs), id: \.startedAt) { rec in
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(DateText.day(rec.startedAt)).font(.subheadline.bold())
                        Spacer()
                        Text(rec.to > rec.from ? "up to \(Ladder.rungs[rec.to].label)" : rec.to < rec.from ? "back to \(Ladder.rungs[rec.to].label)" : rec.verdict.rawValue)
                            .font(.caption.bold()).foregroundStyle(rec.to > rec.from ? Theme.good : rec.to < rec.from ? Theme.caution : Theme.muted)
                    }
                    Text(rec.stepWhy.sentence).font(.caption).foregroundStyle(Theme.muted)
                }
            }
        }
    }
}
