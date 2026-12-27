// The run, written down as it happens, so nothing is lost if the watch app is closed or killed mid-run.
//
// Every input the coach gets (one line a second, every GPS fix, pauses, a skipped warm-up) is appended
// to a small text file, flushed every few seconds. When the app comes back it feeds the same inputs to
// a new RunCoach: the decisions are deterministic, so the block, the distance, the route and the log
// come back exactly, and the run carries on. A run that ended while nobody was looking (battery) is
// still saved from its journal.

import Foundation

public struct JournalHeader: Codable, Equatable, Sendable {
    /// Seconds since 1970.
    public let startedAt: Double
    public let plan: RunPlan
    public let lagS: Double
    public let outAndBack: Bool
    public let indoor: Bool
    public let device: String

    public init(startedAt: Date, plan: RunPlan, lagS: Double, outAndBack: Bool, indoor: Bool, device: String = "Apple Watch") {
        self.startedAt = startedAt.timeIntervalSince1970
        self.plan = plan; self.lagS = lagS; self.outAndBack = outAndBack; self.indoor = indoor; self.device = device
    }
}

public enum JournalEvent: Equatable, Sendable {
    case tick(t: Double, hr: Double?, distanceM: Double?, altitudeM: Double?, speedMps: Double?, cadence: Double?, powerW: Double?, quality: Double?)
    case fix(GpsFix)
    case still(t: Double)
    case hint(t: Double, speed: Double, sigma: Double)
    case dfa(t: Double, hr: Double, alpha1: Double, artifactPct: Double?, optical: Bool)
    case skipWarmup
    case note(t: Double, text: String)
    /// Wall-clock seconds since 1970.
    case paused(at: Double)
    case resumed(at: Double)
}

/// Append-only file. Not thread-safe: the run writes from the main queue.
public final class RunJournal {
    public let url: URL
    /// Lines held back before each write (one line a second, so about this many seconds at risk).
    public var flushEvery = 5
    private var buffer: [String] = []
    private var handle: FileHandle?

    /// Start a new journal, replacing any old one.
    public init(url: URL, header: JournalHeader) throws {
        self.url = url
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let head = "H" + String(decoding: try JSONEncoder().encode(header), as: UTF8.self) + "\n"
        try Data(head.utf8).write(to: url, options: .atomic)
        handle = try FileHandle(forWritingTo: url)
        _ = try handle?.seekToEnd()
    }

    /// Carry on with an existing journal after a recovery.
    public init(continuing url: URL) throws {
        self.url = url
        handle = try FileHandle(forWritingTo: url)
        _ = try handle?.seekToEnd()
        // A line cut off by the crash must not join the next one.
        try handle?.write(contentsOf: Data("\n".utf8))
    }

    deinit { flush(); try? handle?.close() }

    public func add(_ e: JournalEvent) {
        buffer.append(Self.line(e))
        switch e {
        case .paused, .resumed, .skipWarmup: flush()
        default: if buffer.count >= flushEvery { flush() }
        }
    }

    public func flush() {
        guard !buffer.isEmpty else { return }
        try? handle?.write(contentsOf: Data((buffer.joined(separator: "\n") + "\n").utf8))
        buffer.removeAll()
    }

    /// The run is saved elsewhere: remove the file.
    public func close() {
        buffer.removeAll()
        try? handle?.close(); handle = nil
        try? FileManager.default.removeItem(at: url)
    }

    // MARK: lines

    private static func n(_ v: Double?) -> String {
        guard let v, v.isFinite else { return "" }
        return v == v.rounded() && abs(v) < 1e15 ? String(Int(v)) : String(v)
    }

    static func line(_ e: JournalEvent) -> String {
        switch e {
        case let .tick(t, hr, d, a, s, c, p, q): return "T," + [t, hr, d, a, s, c, p, q].map(n).joined(separator: ",")
        case let .fix(f):
            return "G," + [f.t, f.lat, f.lon, f.accuracyM, f.speed, f.speedAccuracy, f.course, f.courseAccuracy].map(n).joined(separator: ",")
        case let .still(t): return "Z," + n(t)
        case let .hint(t, v, s): return "V," + [t, v, s].map(n).joined(separator: ",")
        case let .dfa(t, hr, a, art, opt): return "D," + [t, hr, a, art, opt ? 1 : 0].map(n).joined(separator: ",")
        case .skipWarmup: return "S"
        case let .note(t, text): return "N,\(n(t)),\(text.replacingOccurrences(of: "\n", with: " "))"
        case let .paused(at): return "P," + n(at)
        case let .resumed(at): return "R," + n(at)
        }
    }

    static func parse(_ line: Substring) -> JournalEvent? {
        guard let kind = line.first else { return nil }
        if kind == "S" { return .skipWarmup }
        if kind == "N" {
            let p = line.split(separator: ",", maxSplits: 2, omittingEmptySubsequences: false)
            guard p.count == 3, let t = Double(p[1]) else { return nil }
            return .note(t: t, text: String(p[2]))
        }
        let v = line.split(separator: ",", omittingEmptySubsequences: false).dropFirst().map { Double($0) }
        guard let first = v.first, let t = first else { return nil }
        switch kind {
        case "T": return v.count == 8 ? .tick(t: t, hr: v[1], distanceM: v[2], altitudeM: v[3], speedMps: v[4], cadence: v[5], powerW: v[6], quality: v[7]) : nil
        case "G":
            guard v.count == 8, let la = v[1], let lo = v[2], let ac = v[3] else { return nil }
            return .fix(GpsFix(t: t, lat: la, lon: lo, accuracyM: ac, speed: v[4], speedAccuracy: v[5], course: v[6], courseAccuracy: v[7]))
        case "Z": return .still(t: t)
        case "V": guard v.count == 3, let s = v[1], let g = v[2] else { return nil }; return .hint(t: t, speed: s, sigma: g)
        case "D": guard v.count == 5, let h = v[1], let a = v[2] else { return nil }; return .dfa(t: t, hr: h, alpha1: a, artifactPct: v[3], optical: v[4] == 1)
        case "P": return .paused(at: t)
        case "R": return .resumed(at: t)
        default: return nil
        }
    }

    public static func load(_ url: URL) -> (header: JournalHeader, events: [JournalEvent])? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let lines = String(decoding: data, as: UTF8.self).split(separator: "\n")
        guard let head = lines.first, head.first == "H",
              let h = try? JSONDecoder().decode(JournalHeader.self, from: Data(head.dropFirst().utf8)) else { return nil }
        return (h, lines.dropFirst().compactMap(parse))
    }

    // MARK: coming back

    public struct Recovered {
        public let header: JournalHeader
        public let coach: RunCoach
        /// The last second the coach had seen.
        public let lastT: Double
        public let distanceM: Double
        public let altitudeM: Double?
        /// Wall seconds spent paused, and when the pause running at the crash began.
        public let pausedS: Double
        public let pausedAt: Date?

        public var startedAt: Date { Date(timeIntervalSince1970: header.startedAt) }
        /// When the last second was written, on the wall clock.
        public var lastSeen: Date { max(pausedAt ?? .distantPast, startedAt.addingTimeInterval(lastT + pausedS)) }
    }

    /// Feed the journal to a new coach. Nil when there is no usable journal.
    public static func recover(_ url: URL) -> Recovered? {
        guard let (h, events) = load(url) else { return nil }
        let coach = RunCoach(plan: h.plan, startedAt: Date(timeIntervalSince1970: h.startedAt), lagS: h.lagS, device: h.device)
        if h.outAndBack && !h.indoor { coach.homeGuide = HomeGuide() }
        var lastT = 0.0, dist = 0.0, alt: Double?, pausedS = 0.0, pausedAt: Double?
        for e in events {
            switch e {
            case let .tick(t, hr, d, a, s, c, p, q):
                _ = coach.tick(t: t, hr: hr, distanceM: d, altitudeM: a, speedMps: s, cadence: c, powerW: p, hrQuality: q)
                lastT = t; dist = d ?? dist; alt = a ?? alt
            case let .fix(f): coach.location(f)
            case let .still(t): coach.gpsStill(at: t)
            case let .hint(t, v, s): coach.gpsHint(v, sigma: s, at: t)
            case let .dfa(t, hr, a, art, opt): coach.dfa(t: t, hr: hr, alpha1: a, artifactPct: art, optical: opt)
            case .skipWarmup: coach.skipWarmup()
            case let .note(t, text): coach.note(t, text)
            case let .paused(at): if pausedAt == nil { pausedAt = at }
            case let .resumed(at):
                if let p = pausedAt { pausedS += max(0, at - p); coach.recorder.gps.breakSegment() }
                pausedAt = nil
            }
        }
        return Recovered(header: h, coach: coach, lastT: lastT, distanceM: dist, altitudeM: alt, pausedS: pausedS,
                         pausedAt: pausedAt.map { Date(timeIntervalSince1970: $0) })
    }

    /// What to do with a journal found at launch.
    public enum Verdict: Equatable, Sendable { case resume, salvage, discard }

    /// Seen within `resumeWithinS`: carry on. Older: save what there is, if it was a run at all.
    public static func verdict(_ r: Recovered, now: Date = Date(), resumeWithinS: Double = 1200) -> Verdict {
        if now.timeIntervalSince(r.lastSeen) <= resumeWithinS { return .resume }
        return r.lastT >= 120 ? .salvage : .discard
    }
}
