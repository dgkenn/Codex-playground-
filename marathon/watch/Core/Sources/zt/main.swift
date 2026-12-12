// zt: audit the athlete's runs from the synced data repository (DataExport's layout), in a Claude
// Code session, without pasting anything.
//
//   zt runs  <data-dir>                 every run, newest first
//   zt audit <data-dir> [latest|<id>]   one run end to end: sensors, gaps, blocks, walks, cues, limits,
//                                       metrics against the runs before, the coach's log
//   zt state <data-dir>                 the coach: step, limits estimate and evidence, profile, readiness
//
// <id> is any prefix of started_at ("2026-12-13", "2026-12-13T07").

import Foundation
import CoachCore

func fail(_ s: String) -> Never { FileHandle.standardError.write(Data((s + "\n").utf8)); exit(1) }

let args = CommandLine.arguments.dropFirst()
guard let cmd = args.first, let dir = args.dropFirst().first else {
    fail("usage: zt runs|audit|state <data-dir> [latest|<started_at prefix>]")
}
let root = URL(fileURLWithPath: dir)

func loadRuns() -> [CompactSession] {
    let runsDir = root.appendingPathComponent("runs")
    guard let e = FileManager.default.enumerator(at: runsDir, includingPropertiesForKeys: nil) else { return [] }
    var out: [CompactSession] = []
    for case let u as URL in e where u.pathExtension == "json" {
        if let d = try? Data(contentsOf: u), let s = try? CompactSession.decode(d) { out.append(s) }
    }
    return out.sorted { $0.startedAt > $1.startedAt }
}

func loadBook() -> CoachBookState? {
    guard let d = try? Data(contentsOf: root.appendingPathComponent("state/coach.json")) else { return nil }
    let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
    return try? dec.decode(CoachBookState.self, from: d)
}

func clock(_ s: Int) -> String { String(format: "%d:%02d", s / 60, s % 60) }
func pace(_ mps: Double) -> String { mps > 0.3 ? clock(Int(1609.344 / mps)) + "/mi" : "—" }
func mi(_ m: Int) -> String { String(format: "%.2f mi", Double(m) / 1609.344) }

let runs = loadRuns()
let book = loadBook()
let rest = book?.profile.restingHr ?? 67, hrMax = book?.profile.hrMax ?? 187

switch cmd {
case "runs":
    print("started_at                 src     time    dist      hr%  band%  avg  blocks")
    for s in runs {
        let hb = s.stats.hrBlocks.map { "\($0.blocksFull)/\($0.runBlocks) full, \($0.blocksCut) cut" } ?? "-"
        print("\(s.startedAt.padding(toLength: 26, withPad: " ", startingAt: 0)) \(s.stats.source.padding(toLength: 7, withPad: " ", startingAt: 0)) "
              + "\(clock(s.stats.durationS).padding(toLength: 7, withPad: " ", startingAt: 0)) \(mi(s.stats.distanceM).padding(toLength: 9, withPad: " ", startingAt: 0)) "
              + "\(String(s.stats.hrCoveragePct).padding(toLength: 4, withPad: " ", startingAt: 0)) \((s.stats.hrBandPct.map(String.init) ?? "-").padding(toLength: 6, withPad: " ", startingAt: 0)) "
              + "\((s.stats.avgHr.map(String.init) ?? "-").padding(toLength: 4, withPad: " ", startingAt: 0)) \(hb)")
    }

case "state":
    guard let b = book else { fail("no state/coach.json") }
    let p = b.profile
    print("Step \(b.ladder.rung + 1): \(Ladder.rungs[min(b.ladder.rung, Ladder.rungs.count - 1)].label)")
    print("Profile: age \(Int(p.age)), sex \(p.sex.rawValue), resting \(Int(p.restingHr)), max \(Int(p.hrMax)), meds \(p.heartMeds), limits \(p.limitsAuto ? "automatic" : "by hand (ceiling \(Int(p.ceilingBaseBpm)), floor \(Int(p.floorBpm)))"), floor tune \(p.floorTune)")
    if let e = b.limits {
        print(String(format: "Limits estimate: VT1 %.0f ±%.1f (%@), ceiling %.0f, max %.0f from %@", e.vt1, e.vt1Sd, e.confidence.rawValue, e.ceiling, e.hrMax, e.hrMaxSource))
        for r in e.reasons { print("  · " + r) }
        for o in e.observations { print("  evidence \(o.kind) \(ISO8601DateFormatter().string(from: o.at)): \(Int(o.bpm)) ±\(Int(o.sd)) — \(o.note)") }
    }
    print("Talk tests: " + b.talk.suffix(8).map { "\($0.answer.rawValue)@\(CoachBook.day($0.at))" }.joined(separator: ", "))
    print("Verdicts:")
    for r in b.records.suffix(8) { print("  \(r.startedAt) \(r.verdict.rawValue) \(r.from)->\(r.to): \(r.stepWhy)") }
    print("Readiness nights (last 7):")
    for n in b.nights.suffix(7) {
        print("  \(n.day) hrv \(n.hrvMs.map { String(format: "%.0f", $0) } ?? "-") rhr \(n.restingHr.map { String(format: "%.0f", $0) } ?? "-") sleep \(n.sleepMin.map { String(format: "%.0f", $0) } ?? "-")m sore \(n.soreness.map(String.init) ?? "-")")
    }
    if !b.pain.isEmpty { print("Niggles: " + b.pain.suffix(6).map { "\($0.day) \($0.site) \($0.level)/10" }.joined(separator: "; ")) }

case "audit":
    let which = args.dropFirst(2).first ?? "latest"
    guard let s = which == "latest" ? runs.first : runs.first(where: { $0.startedAt.hasPrefix(which) }) else { fail("no run matching \(which)") }
    let st = s.stats
    print("== \(s.title) — \(s.startedAt) (\(st.source))")
    print("time \(clock(st.durationS)), \(mi(st.distanceM)), avg pace \(st.avgPaceSecKm.map { clock(Int($0 * 1.609344)) + "/mi" } ?? "—"), climb \(st.ascentM ?? 0) m")
    print("plan: \(s.plan.summary), warm-up \(Int(s.plan.warmupMin)) min" + (s.plan.ceilingWatts.map { ", ceiling watts \(Int($0))" } ?? ""))
    print(s.notes)

    // Heart rate: coverage, sources, gaps.
    print("\n-- heart rate")
    print("coverage \(st.hrCoveragePct)%, armband share \(st.hrBandPct.map { "\($0)%" } ?? "n/a"), avg \(st.avgHr ?? 0), min \(st.minHr ?? 0), max \(st.maxHr ?? 0)")
    let labels = s.labels
    func labelAt(_ t: Int) -> String { labels.last { $0.t <= t }?.label ?? "" }
    var gaps: [(Int, Int)] = []
    var gapStart: Int?
    for (i, t) in s.t.enumerated() {
        if s.hr[i] == nil { if gapStart == nil { gapStart = t } }
        else if let g = gapStart { if t - g >= 15 { gaps.append((g, t)) }; gapStart = nil }
    }
    if let g = gapStart, let last = s.t.last, last - g >= 15 { gaps.append((g, last)) }
    print("gaps of 15 s or more: \(gaps.count), total \(gaps.reduce(0) { $0 + $1.1 - $1.0 }) s")
    for (a, b) in gaps.prefix(25) {
        let near = s.log.filter { $0.t >= a - 20 && $0.t <= b + 5 }.map { "\(clock($0.t)) \($0.msg)" }
        print("  \(clock(a))–\(clock(b)) (\(b - a) s, \(labelAt(a)))" + (near.isEmpty ? "" : " · " + near.joined(separator: " | ")))
    }

    // Blocks and walks.
    print("\n-- blocks")
    for (k, l) in labels.enumerated() where l.label == "run" || l.label == "walk" {
        let end = k + 1 < labels.count ? labels[k + 1].t : (s.t.last ?? l.t)
        let idx = s.t.indices.filter { s.t[$0] >= l.t && s.t[$0] < end }
        let hrs = idx.compactMap { s.hr[$0] }
        let spd = idx.compactMap { s.spd[$0] }.map { Double($0) / 10 }
        let startMsg = s.log.first { abs($0.t - l.t) <= 3 && ($0.msg.hasPrefix("Run —") || $0.msg.hasPrefix("Walk —")) }?.msg ?? ""
        print("  \(l.label.uppercased().padding(toLength: 4, withPad: " ", startingAt: 0)) \(clock(l.t))–\(clock(end)) \(clock(end - l.t))  hr \(hrs.first.map(String.init) ?? "-")→\(hrs.last.map(String.init) ?? "-") peak \(hrs.max().map(String.init) ?? "-")  pace \(spd.isEmpty ? "—" : pace(spd.reduce(0, +) / Double(spd.count)))  \(startMsg)")
    }
    if let hb = st.hrBlocks {
        print("blocks \(hb.runBlocks) (planned \(hb.blocksPlanned ?? 0)), full \(hb.blocksFull), cut \(hb.blocksCut), running \(clock(hb.runningS)) of \(clock(hb.runningTargetS ?? 0)), walks \(clock(hb.walkS)), peak \(hb.peakRunHr ?? 0) vs ceiling \(hb.ceilingBpm), floor \(hb.floorBpm), ended by \(hb.endedBy ?? "-")")
    }

    // What was said and done.
    print("\n-- cues and events")
    for l in s.log where l.msg.contains("“") || l.msg.contains("heart rate") || l.msg.contains("armband") || l.msg.contains("paused") || l.msg.contains("resumed") || l.msg.contains("Turn") {
        print("  \(clock(l.t)) \(l.msg)")
    }

    // Extras.
    print("\n-- sensors")
    if let c = st.avgCadence { print("cadence \(c) spm") }
    if let w = st.avgPowerW { print("power \(w) W") }
    if let d = s.dfa, !d.isEmpty { print("DFA-α1 windows \(d.count): α1 \(String(format: "%.2f–%.2f", d.map { $0[2] }.min()!, d.map { $0[2] }.max()!)) at hr \(Int(d.map { $0[1] }.min()!))–\(Int(d.map { $0[1] }.max()!))") }
    print("grade known \(st.gradeKnownPct ?? 0)%, route points \(s.route.count), splits: " + (st.splits ?? []).map { "mile \($0.n) \(clock($0.tookS))" }.joined(separator: ", "))
    if let e = s.effort { print("rating: rpe \(e.rpe.map(String.init) ?? "-"), talk \(e.talk?.rawValue ?? "-")") }

    // Against the runs before.
    if let sum = RunSummary.make(s, history: runs, restingHr: rest, hrMax: hrMax) {
        print("\n-- against the previous \(sum.comparedWith) runs")
        for m in sum.headline + sum.heart {
            let cmp = m.average.map { avg in
                var parts = ["avg \(m.text(avg))"]
                if let c = m.change { parts.append(String(format: "%+.0f%%", c * 100)) }
                if let b = m.better { parts.append(b ? "better" : "worse") }
                return " (" + parts.joined(separator: ", ") + ")"
            } ?? ""
            print("  \(m.title): \(m.text(m.value))\(cmp)")
        }
        for line in sum.story { print("  * " + line) }
    }
    if let r = book?.records.last(where: { $0.startedAt == s.startedAt }) {
        print("\n-- coach's verdict: \(r.verdict.rawValue), step \(r.from + 1)→\(r.to + 1): \(r.reason) / \(r.stepWhy)")
    }

    print("\n-- full log")
    for l in s.log { print("  \(clock(l.t)) \(l.msg)") }

case "demo":
    // Synthetic data in the export layout, for testing this tool (never real data).
    var made: [CompactSession] = []
    for day in 0..<4 {
        let c = RunCoach(plan: RunPlan(ceilingBpm: 160, floorBpm: 130, runMin: 4, reps: 4, walkMin: 1.5, warmupMin: 3),
                         startedAt: Date(timeIntervalSince1970: 1_800_000_000 + Double(day) * 2 * 86_400))
        c.homeGuide = HomeGuide()
        var hr = 110.0, d = 0.0
        for t in 0...2100 {
            let running = c.phase == .run
            hr = running ? min(168, hr + 0.25 - Double(day) * 0.02) : max(112, hr - 0.6)
            d += running ? 2.4 + Double(day) * 0.05 : 1.4
            // A heart-rate dropout in the second block, as a strap losing contact.
            let reading: Double? = (t > 700 && t < 740) ? nil : hr
            _ = c.tick(t: Double(t), hr: reading, distanceM: d, cadence: running ? 165 : 110)
        }
        made.append(c.finish(t: 2100))
    }
    let files = DataExport.files(runs: made, book: CoachBookState(), plan: nil, phoneLog: "demo phone log", watchLog: "demo watch log", app: ["version": "demo"])
    for f in files {
        let u = root.appendingPathComponent(f.path)
        try? FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? f.data.write(to: u)
    }
    print("wrote \(files.count) files to \(root.path)")

default:
    fail("unknown command \(cmd)")
}
