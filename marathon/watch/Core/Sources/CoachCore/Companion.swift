// The run on the iPhone while the watch leads it.
//
// The watch shows what matters now: the phase, the clock, the heart. The phone, when it comes along,
// shows what the watch has no room for: where you are, how much is left and when you'll be home, how
// the blocks compare, where heart rate is heading. The watch sends a snapshot every few seconds
// (`LiveSnapshot`); if the phone joins late or was out of range, it asks for the trail so far
// (`LiveTrail`). Nothing here is needed by the watch: with no phone the run is the same.

import Foundation

public struct DoneBlock: Codable, Equatable, Sendable {
    public let seconds: Int
    public let peakHr: Int?
    /// The ceiling ended it early.
    public let cut: Bool
    public init(seconds: Int, peakHr: Int?, cut: Bool) { self.seconds = seconds; self.peakHr = peakHr; self.cut = cut }
}

/// The run right now, as the watch sends it (a property-list dictionary for WatchConnectivity).
public struct LiveSnapshot: Equatable, Sendable {
    /// The run's identity: when it started, seconds since 1970.
    public var startedAt: Double
    public var sentAt: Double
    public var t: Double
    public var phase: BlockPhase
    public var paused = false
    public var rep = 0
    public var reps = 0
    public var phaseElapsed = 0.0
    /// The longest this block should last; nil in the cool-down.
    public var phaseTargetS: Double?
    public var hr: Int?
    public var fromBand = false
    public var noSensor = false
    public var distanceM = 0.0
    public var paceMps: Double?
    public var cadence: Int?
    public var powerW: Int?
    public var ascentM = 0.0
    public var ceiling = 0
    public var floor = 0
    public var remainingS: Double?
    public var turnInS: Double?
    public var fuelInS: Double?
    public var lat: Double?
    public var lon: Double?
    /// The watch's battery, 0–1.
    public var battery: Double?
    public var done: [DoneBlock] = []

    public init(startedAt: Double, sentAt: Double, t: Double, phase: BlockPhase) {
        self.startedAt = startedAt; self.sentAt = sentAt; self.t = t; self.phase = phase
    }

    /// Seconds left in this block at the latest, `ago` seconds after it was sent.
    public func blockLeft(ago: Double = 0) -> Double? {
        phaseTargetS.map { max(0, $0 - phaseElapsed - (paused ? 0 : max(0, ago))) }
    }

    public var dictionary: [String: Any] {
        var m: [String: Any] = [
            "kind": "live", "started": startedAt, "sent": sentAt, "t": t, "ph": phase.rawValue, "paused": paused,
            "phase": paused ? "paused" : phase.rawValue, "rep": rep, "reps": reps, "el": phaseElapsed, "band": fromBand,
            "nosensor": noSensor, "distanceM": distanceM, "asc": ascentM, "ceiling": ceiling, "floor": floor,
            "done": done.flatMap { [$0.seconds, $0.peakHr ?? 0, $0.cut ? 1 : 0] },
        ]
        func put(_ k: String, _ v: Any?) { if let v { m[k] = v } }
        put("target", phaseTargetS); put("hr", hr); put("spd", paceMps); put("cad", cadence); put("pwr", powerW)
        put("left", remainingS); put("turn", turnInS); put("fuel", fuelInS); put("lat", lat); put("lon", lon); put("bat", battery)
        if !paused { put("blockEnds", phaseTargetS.map { sentAt + max(0, $0 - phaseElapsed) }) }
        return m
    }

    public init?(_ m: [String: Any]) {
        func d(_ k: String) -> Double? { (m[k] as? Double) ?? (m[k] as? Int).map(Double.init) }
        func i(_ k: String) -> Int? { (m[k] as? Int) ?? (m[k] as? Double).map { Int($0) } }
        guard let s = d("started"), let sent = d("sent"), let t = d("t"),
              let p = (m["ph"] as? String).flatMap(BlockPhase.init(rawValue:)) else { return nil }
        self.init(startedAt: s, sentAt: sent, t: t, phase: p)
        paused = m["paused"] as? Bool ?? false
        rep = i("rep") ?? 0; reps = i("reps") ?? 0; phaseElapsed = d("el") ?? 0; phaseTargetS = d("target")
        hr = i("hr"); fromBand = m["band"] as? Bool ?? false; noSensor = m["nosensor"] as? Bool ?? false
        distanceM = d("distanceM") ?? 0; paceMps = d("spd"); cadence = i("cad"); powerW = i("pwr"); ascentM = d("asc") ?? 0
        ceiling = i("ceiling") ?? 0; floor = i("floor") ?? 0; remainingS = d("left"); turnInS = d("turn"); fuelInS = d("fuel")
        lat = d("lat"); lon = d("lon"); battery = d("bat")
        let f = m["done"] as? [Int] ?? []
        done = stride(from: 0, to: f.count - f.count % 3, by: 3).map { DoneBlock(seconds: f[$0], peakHr: f[$0 + 1] > 0 ? f[$0 + 1] : nil, cut: f[$0 + 2] == 1) }
    }
}

/// The trail so far, thinned to fit one WatchConnectivity message (65 KB).
public struct LiveTrail: Codable, Equatable, Sendable {
    public struct Row: Codable, Equatable, Sendable {
        public let t: Int
        public let hr: Int?
        public let m: Int
        public init(t: Int, hr: Int?, m: Int) { self.t = t; self.hr = hr; self.m = m }
        public init(from d: Decoder) throws {
            var c = try d.unkeyedContainer()
            t = try c.decode(Int.self); let h = try c.decode(Int.self); hr = h > 0 ? h : nil; m = try c.decode(Int.self)
        }
        public func encode(to e: Encoder) throws {
            var c = e.unkeyedContainer()
            try c.encode(t); try c.encode(hr ?? 0); try c.encode(m)
        }
    }
    public let startedAt: Double
    public let rows: [Row]
    /// [t, lat, lon]
    public let route: [[Double]]

    static func thin<T>(_ a: [T], _ most: Int) -> [T] {
        guard a.count > most, most > 1 else { return a }
        let step = Double(a.count - 1) / Double(most - 1)
        return (0..<most).map { a[Int((Double($0) * step).rounded())] }
    }
}

extension SessionRecorder {
    public func liveTrail(maxRows: Int = 700, maxRoute: Int = 500) -> LiveTrail {
        var rows: [LiveTrail.Row] = []
        for i in stride(from: 0, to: t.count, by: 5) {
            rows.append(.init(t: t[i], hr: hr[i].map { Int($0.rounded()) }, m: Int((distanceM[i] ?? 0).rounded())))
        }
        return LiveTrail(startedAt: startedAt.timeIntervalSince1970, rows: LiveTrail.thin(rows, maxRows),
                         route: LiveTrail.thin(routePts, maxRoute).map { [Double($0.t), ($0.lat * 1e5).rounded() / 1e5, ($0.lon * 1e5).rounded() / 1e5] })
    }
}

/// One line worth knowing, most useful first.
public struct CompanionNote: Equatable, Sendable, Identifiable {
    public enum Kind: String, Sendable { case toCeiling, toFloor, cutBlocks, drift, turn, fuel, battery, steady }
    public let kind: Kind
    public let text: String
    public var id: String { kind.rawValue }
}

public struct Companion: Equatable, Sendable {
    public enum Link: Equatable, Sendable {
        case none
        case live
        /// Nothing heard for this many seconds; the watch keeps recording regardless.
        case quiet(Double)
        case ended
    }

    public private(set) var now: LiveSnapshot?
    public private(set) var heardAt: Date?
    public private(set) var ended = false
    public private(set) var rows: [LiveTrail.Row] = []
    public private(set) var route: [[Double]] = []

    public static let liveWithinS = 20.0
    /// Past this the watch is taken to be gone (out of range, or its battery died).
    public static let leadsWithinS = 45.0
    static let forgetAfterS = 3.0 * 3600

    public init() {}

    /// A snapshot arrived. True when the trail has a hole: ask the watch for it.
    @discardableResult
    public mutating func receive(_ s: LiveSnapshot, at date: Date = Date()) -> Bool {
        var hole = false
        if now?.startedAt != s.startedAt {
            self = Companion()
            hole = s.t > 15
        } else if let p = now {
            guard s.t >= p.t else { return false }              // arrived out of order
            hole = s.t - p.t > 15
            if ended { return false }                           // a late one after the end
        }
        now = s
        heardAt = date
        let t = Int(s.t.rounded())
        if t > (rows.last?.t ?? -1) { rows.append(.init(t: t, hr: s.hr, m: Int(s.distanceM.rounded()))) }
        if let la = s.lat, let lo = s.lon, Double(t) > (route.last?.first ?? -1),
           route.last.map({ $0[1] != la || $0[2] != lo }) ?? true { route.append([Double(t), la, lo]) }
        return hole
    }

    public mutating func receive(_ trail: LiveTrail) {
        guard let s = now, abs(s.startedAt - trail.startedAt) < 1 else { return }
        let lastRow = trail.rows.last?.t ?? -1, lastPt = trail.route.last?.first ?? -1
        rows = trail.rows + rows.filter { $0.t > lastRow }
        route = trail.route.filter { $0.count == 3 } + route.filter { $0[0] > lastPt }
    }

    public mutating func end() { ended = true }

    public func link(at date: Date = Date()) -> Link {
        guard now != nil, let h = heardAt else { return .none }
        if ended { return .ended }
        let age = date.timeIntervalSince(h)
        if age > Self.forgetAfterS { return .none }
        return age <= Self.liveWithinS ? .live : .quiet(age)
    }

    public func inProgress(at date: Date = Date()) -> Bool {
        switch link(at: date) { case .live, .quiet: return true; default: return false }
    }

    /// The watch is coaching right now: the phone keeps quiet.
    public func watchLeads(at date: Date = Date()) -> Bool {
        guard let h = heardAt, !ended else { return false }
        return date.timeIntervalSince(h) <= Self.leadsWithinS
    }

    /// Seconds of running time, carried forward while the watch is quiet.
    public func elapsed(at date: Date = Date()) -> Double {
        guard let s = now, let h = heardAt else { return 0 }
        return s.paused || ended ? s.t : s.t + max(0, date.timeIntervalSince(h))
    }

    /// When the session should be over (cool-down included).
    public func finish(at date: Date = Date()) -> Date? {
        guard let s = now, let left = s.remainingS, let h = heardAt, !ended else { return nil }
        return (s.paused ? date : h).addingTimeInterval(left)
    }

    /// 0–1: how much of the session is behind you.
    public func progress(at date: Date = Date()) -> Double? {
        guard let left = finish(at: date).map({ max(0, $0.timeIntervalSince(date)) }) else { return nil }
        let el = elapsed(at: date)
        return el + left > 0 ? min(1, el / (el + left)) : nil
    }

    /// Seconds per mile (or kilometre), complete ones only.
    public func splits(miles: Bool) -> [Double] {
        let unit = miles ? 1609.344 : 1000.0
        var out: [Double] = [], next = unit, lastAt = 0.0
        for (a, b) in zip(rows, rows.dropFirst()) {
            while Double(b.m) >= next, b.m > a.m {
                let at = Double(a.t) + (next - Double(a.m)) / Double(b.m - a.m) * Double(b.t - a.t)
                guard next >= Double(a.m) else { break }
                out.append(at - lastAt); lastAt = at; next += unit
            }
        }
        return out
    }

    public var averageMps: Double? {
        guard let s = now, s.t > 60, s.distanceM > 100 else { return nil }
        return s.distanceM / s.t
    }

    /// Beats per minute per minute over the last ~45 s, inside this block only.
    public var hrTrend: Double? {
        guard let s = now else { return nil }
        let from = s.t - min(45, s.phaseElapsed)
        let w = rows.filter { Double($0.t) >= from }.compactMap { r in r.hr.map { (Double(r.t), Double($0)) } }
        guard w.count >= 5, let a = w.first, let b = w.last, b.0 - a.0 >= 20 else { return nil }
        let n = Double(w.count), mt = w.reduce(0) { $0 + $1.0 } / n, mh = w.reduce(0) { $0 + $1.1 } / n
        let sxx = w.reduce(0) { $0 + ($1.0 - mt) * ($1.0 - mt) }
        guard sxx > 0 else { return nil }
        return w.reduce(0) { $0 + ($1.0 - mt) * ($1.1 - mh) } / sxx * 60
    }

    static func span(_ s: Double) -> String {
        if s < 55 { return "\(max(10, Int((s / 10).rounded()) * 10)) s" }
        return "\(max(1, Int((s / 60).rounded()))) min"
    }

    public func notes(at date: Date = Date()) -> [CompanionNote] {
        guard let s = now, !ended else { return [] }
        var out: [CompanionNote] = []
        if link(at: date) == .live, !s.paused, let hr = s.hr, let k = hrTrend {
            if s.phase == .run, k > 1.5, hr < s.ceiling, let left = s.blockLeft() {
                let eta = Double(s.ceiling - hr) / k * 60
                if eta < left - 10 {
                    out.append(.init(kind: .toCeiling, text: "Ceiling in about \(Self.span(eta)) at this effort, with \(Self.span(left)) of the block to go. Ease a touch to run all of it."))
                }
            } else if s.phase == .walk, k < -1.5, hr > s.floor {
                out.append(.init(kind: .toFloor, text: "Recovering well: running again in about \(Self.span(max(10, Double(hr - s.floor) / -k * 60)))."))
            }
        }
        if let f = s.fuelInS, f <= 300, s.phase != .cooldown { out.append(.init(kind: .fuel, text: f < 45 ? "Gel due now." : "Next gel in \(Self.span(f)).")) }
        if let w = s.turnInS, w > 0, w <= 600 { out.append(.init(kind: .turn, text: "Turn for home in about \(Self.span(w)).")) }
        let cut = s.done.filter(\.cut).count
        if cut >= 2, s.phase != .cooldown {
            out.append(.init(kind: .cutBlocks, text: "The ceiling ended \(cut) of \(s.done.count) blocks early. Start the next one slower."))
        }
        let peaks = s.done.compactMap(\.peakHr)
        if peaks.count >= 2, let a = peaks.first, let b = peaks.last, cut < 2 {
            if b - a >= 4 { out.append(.init(kind: .drift, text: "Block \(peaks.count) peaked \(b - a) beats higher than the first: tiring, or warmer.")) }
            else if abs(b - a) <= 3 { out.append(.init(kind: .steady, text: "Peaks within \(max(1, abs(b - a))) beat\(abs(b - a) > 1 ? "s" : "") of the first block: well paced.")) }
        }
        if let b = s.battery, b > 0, b <= 0.2 { out.append(.init(kind: .battery, text: "Watch battery at \(Int((b * 100).rounded()))%.")) }
        return Array(out.prefix(3))
    }
}

/// Which device does what, from what is there. No settings: it follows what the runner carries.
public enum RunDevices {
    public enum Lead: Equatable, Sendable { case watch, phone }

    /// Where Start begins. A watch that does not answer hands over to the phone (`watchAnswerS`).
    public static func lead(paired: Bool, watchAppInstalled: Bool) -> Lead { paired && watchAppInstalled ? .watch : .phone }

    /// How long Start waits for the watch's first live message before the iPhone takes the run.
    public static let watchAnswerS = 20.0

    /// The phone speaks a cue when the runner is listening to it: headphones on the phone (that is
    /// where the music is), or the runner asked for its speaker. Otherwise the watch speaks.
    public static func phoneSpeaks(headphones: Bool, speakerWanted: Bool) -> Bool { headphones || speakerWanted }

    /// Both recorded the same run: the watch's copy wins unless it missed a good part of it.
    public static func keepPhoneCopy(phoneS: Double, watchS: Double) -> Bool { watchS < 0.8 * phoneS }
}
