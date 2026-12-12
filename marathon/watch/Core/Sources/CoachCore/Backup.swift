// Backups, both ways, and the web app's backup in.
//
//   PaceCoachBackup  this app's: the coach book (step, limits, talk answers, verdicts, niggles,
//                    readiness nights, plan position) and every run, in one JSON file.
//   WebImport        the web app's backup (backup.js snapshot: {format, version, at, keys}): its saved
//                    sessions (band.session.*), its ladder step (band.rung), niggles (band.pain) and
//                    talk-test answers (band.talk); or a single session pasted from "Copy session".

import Foundation

public struct PaceCoachBackup: Codable, Sendable {
    public var format = "pacecoach-backup"
    public var version = 1
    public var at: Date
    public var book: CoachBookState
    public var runs: [CompactSession]

    public init(at: Date = Date(), book: CoachBookState, runs: [CompactSession]) {
        self.at = at
        self.book = book
        self.runs = runs
    }

    public func data() -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        return (try? e.encode(self)) ?? Data()
    }

    public static func decode(_ data: Data) -> PaceCoachBackup? {
        guard let b = try? JSONDecoder().decode(PaceCoachBackup.self, from: data), b.format == "pacecoach-backup" else { return nil }
        return b
    }

    public static func fileName(_ now: Date = Date()) -> String { "pacecoach-backup-\(CoachBook.day(now)).json" }
}

public struct WebImport: Sendable {
    public var runs: [CompactSession] = []
    /// The ladder step the web app was on, if it said.
    public var rung: Int?
    public var pain: [PainEntry] = []
    public var talk: [TalkEntry] = []

    public var summary: String {
        var parts = ["\(runs.count) run\(runs.count == 1 ? "" : "s")"]
        if let r = rung { parts.append("step \(r + 1) (\(Ladder.rungs[r].label))") }
        if !pain.isEmpty { parts.append("\(pain.count) niggle\(pain.count == 1 ? "" : "s")") }
        if !talk.isEmpty { parts.append("\(talk.count) talk-test answer\(talk.count == 1 ? "" : "s")") }
        if let a = age, let r = restingHr { parts.append("profile (age \(Int(a)), resting \(Int(r)))") }
        var text = parts.joined(separator: ", ")
        if skipped > 0 { text += "; left out \(skipped) false start\(skipped == 1 ? "" : "s") under a minute" }
        return text
    }

    /// The web app's profile (band.profile), when the file carries it.
    public var age: Double?
    public var restingHr: Double?
    /// Sessions in the file too short to keep (false starts).
    public var skipped = 0

    /// A session worth keeping: at least a minute of samples.
    static func keep(_ s: CompactSession) -> Bool { (s.t.last ?? 0) >= 60 || s.stats.durationS >= 60 }

    /// A web backup file, the web app's export (Copy all for Claude: {exported_at, settings, sessions}),
    /// a list of sessions, or one pasted session. Nil when it is none of these.
    public static func read(_ data: Data) -> WebImport? {
        let any = try? JSONSerialization.jsonObject(with: data)
        if let list = any as? [Any] { return sessions(list) }
        guard let obj = any as? [String: Any] else { return nil }
        if obj["started_at"] != nil, let s = try? CompactSession.decode(data) {
            return keep(s) ? WebImport(runs: [s]) : WebImport(skipped: 1)
        }
        if let list = obj["sessions"] as? [Any] {
            var out = sessions(list)
            if let settings = obj["settings"] as? [String: Any] {
                let keys = settings.compactMapValues { $0 as? String }
                out.readSettings(keys)
            }
            return out
        }
        guard let keys = obj["keys"] as? [String: String] else { return nil }
        var out = WebImport()
        for (k, v) in keys where k.hasPrefix("band.session.") && k != "band.session.index" && k != "band.session.active" {
            if let s = try? CompactSession.decode(Data(v.utf8)) {
                if keep(s) { out.runs.append(s) } else { out.skipped += 1 }
            }
        }
        out.runs.sort { $0.startedAt > $1.startedAt }
        out.readSettings(keys)
        return out
    }

    static func sessions(_ list: [Any]) -> WebImport {
        var out = WebImport()
        for item in list {
            guard let d = try? JSONSerialization.data(withJSONObject: item), let s = try? CompactSession.decode(d) else { continue }
            if keep(s) { out.runs.append(s) } else { out.skipped += 1 }
        }
        out.runs.sort { $0.startedAt > $1.startedAt }
        return out
    }

    mutating func readSettings(_ keys: [String: String]) {
        if let p = keys["band.profile"].flatMap({ try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }) {
            age = (p["age"] as? NSNumber)?.doubleValue
            restingHr = (p["hrRest"] as? NSNumber)?.doubleValue
        }
        if let r = keys["band.rung"].flatMap({ try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }),
           let runMin = (r["run_min"] as? NSNumber)?.doubleValue {
            let reps = (r["reps"] as? NSNumber)?.intValue
            rung = Ladder.rungs.firstIndex { $0.runMin == runMin && (reps == nil || $0.reps == reps) }
        }
        if let p = keys["band.pain"], let list = try? JSONDecoder().decode([PainEntry].self, from: Data(p.utf8)) {
            pain = list
        }
        if let t = keys["band.talk"], let arr = try? JSONSerialization.jsonObject(with: Data(t.utf8)) as? [[String: Any]] {
            let iso = ISO8601DateFormatter()
            iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            for a in arr {
                guard let ans = (a["answer"] as? String).flatMap(TalkAnswer.init(rawValue:)),
                      let at = (a["at"] as? String).flatMap({ iso.date(from: $0) ?? ISO8601DateFormatter().date(from: $0) }) else { continue }
                talk.append(TalkEntry(answer: ans, at: at))
            }
        }
    }
}

extension CoachBook {
    /// Bring in what the web app knew: its step (if newer than ours, the caller decides), niggles and
    /// talk answers not already here. Runs go to the session store; they are not re-judged (the web
    /// app judged them, and its step is the result).
    public func merge(_ w: WebImport) {
        for p in w.pain where !state.pain.contains(p) { state.pain.append(p) }
        state.pain.sort { $0.day < $1.day }
        for t in w.talk where !state.talk.contains(t) { state.talk.append(t) }
        state.talk.sort { $0.at < $1.at }
        // Mark web runs as already judged, so a later reload does not move the ladder on old evidence.
        for s in w.runs where !state.records.contains(where: { $0.startedAt == s.startedAt }) {
            let hb = s.stats.hrBlocks
            state.records.append(CoachRecord(startedAt: s.startedAt, at: DateParse.iso(s.startedAt) ?? Date(), rungLabel: s.title,
                                             verdict: Progression.judge(hb)?.verdict ?? .repeat,
                                             reason: "Recorded in the web app (Bluefy); judged there.",
                                             stepWhy: "imported", from: state.ladder.rung, to: state.ladder.rung, skipped: false,
                                             runningS: hb?.runningS ?? 0, peakRunHr: hb?.peakRunHr, rpe: nil, talk: nil))
        }
        state.records.sort { $0.at < $1.at }
    }
}

public enum DateParse {
    public static func iso(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: s) ?? ISO8601DateFormatter().date(from: s)
    }

    /// "YYYY-MM-DD" at local midnight.
    public static func day(_ s: String) -> Date? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
        return f.date(from: s)
    }
}
