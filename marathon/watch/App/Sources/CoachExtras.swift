// What runners asked for, on the iPhone side: fuelling settings, shoes, treadmill calibration,
// heat advice from the forecast, missed sessions and easing back, re-placing a week around
// unavailable days. The logic is in CoachCore (Fuel, Shoes, Exports/Treadmill, Heat, Flex); this
// file keeps it, fetches what it needs, and logs what it did.

import Foundation
import CoachCore

extension CoachStore {
    // MARK: - fuel

    static let fuelKey = "zonetwo.fuel"

    static func loadFuel() -> FuelSettings {
        UserDefaults.standard.data(forKey: fuelKey).flatMap { try? JSONDecoder().decode(FuelSettings.self, from: $0) } ?? FuelSettings()
    }

    func saveFuel() {
        if let d = try? JSONEncoder().encode(fuel) { UserDefaults.standard.set(d, forKey: Self.fuelKey) }
    }

    // MARK: - shoes

    static var shoesURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("shoes.json")
    }

    static func loadShoes() -> ShoeBook {
        (try? Data(contentsOf: shoesURL)).flatMap { try? JSONDecoder().decode(ShoeBook.self, from: $0) } ?? ShoeBook()
    }

    func saveShoes() {
        guard !AppInfo.isDemo, let d = try? JSONEncoder().encode(shoes) else { return }
        try? d.write(to: Self.shoesURL, options: .atomic)
    }

    /// The kind of plan session a run was: its day's session in the plan, or run/walk for the coach's runs.
    func planType(for run: CompactSession) -> String? {
        if run.fromWatch, run.stats.hrBlocks != nil { return "run_walk" }
        guard let p = plan, let d = DateParse.iso(run.startedAt), let pos = p.position(on: d) else { return nil }
        return p.week(pos.phase, pos.week)?.sessions.first { $0.day == TrainingPlan.dayIndex(d) }?.type
    }

    func assignShoes() {
        guard !shoes.active.isEmpty else { return }
        var b = shoes
        let n = b.assignDefaults(runs.filter { DateParse.iso($0.startedAt).map { $0 > Date().addingTimeInterval(-60 * 86_400) } ?? false },
                                 type: planType(for:))
        if n > 0 { shoes = b; DiagnosticsLog.shared.record("shoes", "default pairs on \(n) run\(n == 1 ? "" : "s")") }
    }

    func setShoes(_ ids: [String], for run: CompactSession) {
        var b = shoes
        b.worn[run.startedAt] = ids
        shoes = b
    }

    // MARK: - treadmill

    static let treadmillKey = "zonetwo.treadmill.factors"
    var treadmillFactor: Double? { Treadmill.factor(UserDefaults.standard.array(forKey: Self.treadmillKey) as? [Double] ?? []) }

    static let treadmillOriginalKey = "zonetwo.treadmill.original"
    /// The watch's own distance for treadmill runs already scaled by the learned factor.
    var treadmillOriginal: [String: Int] {
        get { UserDefaults.standard.dictionary(forKey: Self.treadmillOriginalKey) as? [String: Int] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: Self.treadmillOriginalKey) }
    }

    /// New treadmill runs start corrected by what past treadmill runs taught.
    func applyTreadmillFactor() {
        guard let f = treadmillFactor, abs(f - 1) > 0.01 else { return }
        var orig = treadmillOriginal, changed = false
        for r in runs where r.fromWatch && Treadmill.isTreadmill(r) && orig[r.startedAt] == nil {
            guard let fixed = Treadmill.calibrated(r, actualM: Double(r.stats.distanceM) * f) else { continue }
            orig[r.startedAt] = r.stats.distanceM
            _ = try? Sessions.store.save(fixed)
            changed = true
            DiagnosticsLog.shared.record("treadmill", String(format: "%@ corrected ×%.3f", r.startedAt, f))
        }
        if changed { treadmillOriginal = orig; runs = Sessions.store.all() }
    }

    /// The treadmill said `actualM`: rescale the run and remember how far off the watch was.
    func calibrateTreadmill(_ run: CompactSession, actualM: Double) {
        guard let fixed = Treadmill.calibrated(run, actualM: actualM) else { return }
        let watchM = treadmillOriginal[run.startedAt] ?? run.stats.distanceM
        let f = actualM / Double(max(1, watchM))
        var orig = treadmillOriginal; orig[run.startedAt] = watchM; treadmillOriginal = orig
        var list = UserDefaults.standard.array(forKey: Self.treadmillKey) as? [Double] ?? []
        list = Array((list + [f]).suffix(10))
        UserDefaults.standard.set(list, forKey: Self.treadmillKey)
        _ = try? Sessions.store.save(fixed)
        runs = Sessions.store.all()
        DiagnosticsLog.shared.record("treadmill", String(format: "%@: watch %d m, treadmill %.0f m (×%.3f)", run.startedAt, watchM, actualM, f))
    }

    // MARK: - heat

    /// Where the runner runs: the start of their latest run with a route (no location permission needed).
    var homeCoordinate: (lat: Double, lon: Double)? {
        guard let r = runs.first(where: { $0.route.first?.count == 2 })?.route.first else { return nil }
        return ((r[0] * 10).rounded() / 10, (r[1] * 10).rounded() / 10)   // ~10 km: the weather, not the house
    }

    func refreshWeather() async {
        if let at = weatherFetchedAt, Date().timeIntervalSince(at) < 3600 { return }
        let c: (lat: Double, lon: Double)? = AppInfo.isDemo ? (42.4, -71.1) : homeCoordinate
        guard let c else { return }
        var u = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        u.queryItems = [.init(name: "latitude", value: "\(c.lat)"), .init(name: "longitude", value: "\(c.lon)"),
                        .init(name: "hourly", value: "temperature_2m,dew_point_2m"), .init(name: "forecast_days", value: "1"),
                        .init(name: "timezone", value: "auto"), .init(name: "timeformat", value: "unixtime")]
        guard let url = u.url, let (data, _) = try? await URLSession.shared.data(from: url),
              let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let h = j["hourly"] as? [String: Any], let times = h["time"] as? [Double],
              let temps = h["temperature_2m"] as? [Double], let dews = h["dew_point_2m"] as? [Double] else {
            DiagnosticsLog.shared.record("weather", "forecast unavailable"); return
        }
        let hours = zip(times, zip(temps, dews)).map { HeatHour(time: Date(timeIntervalSince1970: $0.0), tempC: $0.1.0, dewPointC: $0.1.1) }
        let advice = Heat.advice(hours, now: Date(), miles: miles)
        await MainActor.run { heatAdvice = advice; weatherFetchedAt = Date() }
    }

    // MARK: - missed sessions, easing back, unavailable days

    /// Run sessions earlier this week that were neither done nor skipped, with what to do about each.
    var missedThisWeek: [(session: PlanSession, move: FlexMove)] {
        guard let w = week(), plan?.meta != nil else { return [] }
        let today = TrainingPlan.dayIndex(Date())
        let done = Set(w.sessions.map(\.day).filter { isDone(day: $0) })
        let skipped = Set(w.sessions.map(\.day).filter { isSkipped(phase: position.phase, week: position.week, day: $0) })
        return Flex.missed(w.sessions, today: today, done: done, skipped: skipped).map { ($0, Flex.suggest($0, sessions: w.sessions, today: today)) }
    }

    func moveMissed(_ s: PlanSession, to day: Int) {
        moveSession(phase: position.phase, week: position.week, from: s.day, to: day)
    }

    func dropMissed(_ s: PlanSession) {
        toggleSkip(phase: position.phase, week: position.week, day: s.day)
        DiagnosticsLog.shared.record("plan", "let go of missed \(s.type) on day \(s.day)")
    }

    /// Days since the last run of any kind (nil with no runs).
    var daysOff: Int? {
        guard let last = runs.compactMap({ DateParse.iso($0.startedAt) }).max() else { return nil }
        return Calendar.current.dateComponents([.day], from: last, to: Date()).day
    }

    private var easedKey: String { "zonetwo.eased.\(position.phase).\(position.week)" }
    var easeBackOffer: Int? {
        guard let d = daysOff, d >= 10, plan?.meta != nil, !UserDefaults.standard.bool(forKey: easedKey) else { return nil }
        return d
    }

    func easeBackThisWeek() {
        guard let d = daysOff, let w = week() else { return }
        let today = TrainingPlan.dayIndex(Date())
        for s in Flex.eased(w.sessions, daysOff: d) where s.day >= today {
            replaceSession(phase: position.phase, week: position.week, day: s.day, with: s)
        }
        UserDefaults.standard.set(true, forKey: easedKey)
        DiagnosticsLog.shared.record("plan", "eased this week after \(d) days off (×\(Flex.easeBack(daysOff: d)))")
    }

    func dismissEaseBack() { UserDefaults.standard.set(true, forKey: easedKey); objectWillChange.send() }

    /// Re-place this week's sessions so none falls on `unavailable`. Returns what had to go.
    @discardableResult
    func rearrangeWeek(unavailable: Set<Int>) -> [PlanSession] {
        guard let w = week() else { return [] }
        let today = TrainingPlan.dayIndex(Date())
        let (placed, dropped) = Flex.rearrange(w.sessions, unavailable: unavailable, today: today)
        for d in today...6 {
            replaceSession(phase: position.phase, week: position.week, day: d, with: placed.first { $0.day == d })
        }
        DiagnosticsLog.shared.record("plan", "week re-placed around days \(unavailable.sorted()); dropped \(dropped.map(\.type))")
        return dropped
    }
}

// MARK: - is the training working?

extension CoachStore {
    private var responseKey: String { "zonetwo.response.\(position.phase).\(position.week)" }
    var responseApplied: Bool { UserDefaults.standard.bool(forKey: responseKey) }

    /// The last three plan weeks: runs done against planned, and how the heart responded.
    var trainingResponse: TrainingResponse? {
        guard let p = plan, p.meta != nil, week() != nil else { return nil }
        let abs = absoluteWeek(position.phase, position.week)
        guard abs >= 4, let monday = p.weekStart(position.phase, position.week) else { return nil }
        var planned = 0, n = 0
        for ph in p.phases { for w in ph.weeks { n += 1; if n >= abs - 3 && n < abs { planned += w.sessions.filter(\.isRun).count } } }
        let since = monday.addingTimeInterval(-21 * 86_400)
        let recent = runs.filter { r in DateParse.iso(r.startedAt).map { $0 >= since && $0 < monday } ?? false }
        let prof = book.state.profile
        let m = ProgressReport(sessions: recent, restingHr: prof.restingHr, hrMax: prof.hrMax).runs.sorted { $0.date < $1.date }
        return TrainingResponse.assess(done: min(planned, recent.count), planned: planned,
                                       beatsPerMile: m.compactMap(\.beatsPerMile), drift: m.compactMap(\.driftPct),
                                       readinessLow: book.readiness().band == .strained)
    }

    func applyResponse() {
        guard let r = trainingResponse, let w = week() else { return }
        let today = TrainingPlan.dayIndex(Date())
        for s in TrainingResponse.apply(w.sessions, factor: r.factor) where s.day >= today {
            replaceSession(phase: position.phase, week: position.week, day: s.day, with: s)
        }
        UserDefaults.standard.set(true, forKey: responseKey)
        DiagnosticsLog.shared.record("plan", "response \(r.verdict.rawValue) ×\(r.factor) applied to this week")
        objectWillChange.send()
    }

    /// The plan's last week is behind us.
    var planFinished: Bool { plan?.meta != nil && week() == nil }
}
