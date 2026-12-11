// Trends across watch runs: how much running each session held, how high heart rate went inside the
// blocks against the ceiling, and the pace of the run blocks.

import Charts
import SwiftUI
import CoachCore

struct TrendsView: View {
    @EnvironmentObject var coach: CoachStore

    private struct Row: Identifiable {
        let id: String
        let date: Date
        let runningMin: Double
        let peak: Double?
        let ceiling: Double
        let runPaceMin: Double?
        let rpe: Int?
    }

    private var rows: [Row] {
        coach.runs.reversed().compactMap { s in
            guard let d = DateText.date(s.startedAt), let hb = s.stats.hrBlocks else { return nil }
            return Row(id: s.startedAt, date: d, runningMin: Double(hb.runningS) / 60, peak: hb.peakRunHr.map(Double.init),
                       ceiling: Double(hb.ceilingBpm), runPaceMin: Self.runPace(s), rpe: s.effort?.rpe)
        }
    }

    /// Minutes per mile inside the run blocks (speed samples labelled "run").
    static func runPace(_ s: CompactSession) -> Double? {
        var label = "", li = 0, speeds: [Double] = []
        for (i, t) in s.t.enumerated() {
            while li < s.labels.count && s.labels[li].t <= t { label = s.labels[li].label; li += 1 }
            if label == "run", let v = s.spd[i], v > 10 { speeds.append(Double(v) / 10) }
        }
        guard !speeds.isEmpty else { return nil }
        let mean = speeds.reduce(0, +) / Double(speeds.count)
        return 1609.344 / mean / 60
    }

    var body: some View {
        List {
            if rows.count < 2 {
                Section {
                    Text("Trends appear after two watch runs.").foregroundStyle(.secondary)
                }
            }
            Section("Minutes of running per session") {
                Chart(rows) { r in
                    BarMark(x: .value("day", r.date, unit: .day), y: .value("min", r.runningMin))
                        .foregroundStyle(.green)
                }
                .frame(height: 180)
            }
            Section("Peak heart rate inside the blocks") {
                Chart {
                    ForEach(rows) { r in
                        if let p = r.peak {
                            PointMark(x: .value("day", r.date, unit: .day), y: .value("bpm", p))
                            LineMark(x: .value("day", r.date, unit: .day), y: .value("bpm", p))
                        }
                        RuleMark(x: .value("day", r.date, unit: .day), yStart: .value("c", r.ceiling - 0.5), yEnd: .value("c", r.ceiling + 0.5))
                            .foregroundStyle(.red)
                    }
                }
                .chartYScale(domain: .automatic(includesZero: false))
                .frame(height: 180)
                Text("Red ticks: the ceiling that day. Room under it on a longer step is fitness.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Decisions") {
                let recs = coach.book.state.records.filter { $0.stepWhy != "imported" }.reversed()
                if recs.isEmpty { Text("Each watch run's verdict appears here.").foregroundStyle(.secondary) }
                ForEach(Array(recs), id: \.startedAt) { r in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(DateText.day(r.startedAt)).font(.subheadline.bold())
                            Spacer()
                            Text(r.to > r.from ? "up to \(Ladder.rungs[r.to].label)" : r.to < r.from ? "back to \(Ladder.rungs[r.to].label)" : r.verdict.rawValue)
                                .font(.caption.bold()).foregroundStyle(r.to > r.from ? .green : r.to < r.from ? .orange : .secondary)
                        }
                        Text(r.stepWhy.sentence).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Section("Pace in the run blocks (min/mi)") {
                Chart(rows.filter { $0.runPaceMin != nil }) { r in
                    LineMark(x: .value("day", r.date, unit: .day), y: .value("min/mi", r.runPaceMin!))
                    PointMark(x: .value("day", r.date, unit: .day), y: .value("min/mi", r.runPaceMin!))
                }
                .chartYScale(domain: .automatic(includesZero: false, reversed: true))
                .frame(height: 180)
            }
        }
        .navigationTitle("Progress")
    }
}
