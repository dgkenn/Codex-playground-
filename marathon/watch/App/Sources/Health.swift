// Readiness inputs from Health: the Apple Watch's overnight HRV (SDNN), resting heart rate and sleep,
// one ReadinessNight per morning for the last 60 days (the baseline window). The athlete's own
// check-in (soreness, fatigue, stress, illness) is merged in by CoachStore.

import Foundation
import HealthKit
import CoachCore

struct HealthPoint: Identifiable, Equatable {
    var id: Date { date }
    let date: Date
    let value: Double
}

final class Health {
    static let shared = Health()
    let store = HKHealthStore()

    var available: Bool { HKHealthStore.isHealthDataAvailable() && !AppInfo.isDemo }

    func requestAuthorization() async -> Bool {
        guard available else { return false }
        let read: Set<HKObjectType> = [
            HKQuantityType(.heartRateVariabilitySDNN),
            HKQuantityType(.restingHeartRate),
            HKQuantityType(.vo2Max),
            HKQuantityType(.heartRateRecoveryOneMinute),
            HKCategoryType(.sleepAnalysis),
            HKObjectType.workoutType(),
            // Runs recorded by other apps and watches (Garmin, Strava, Workout…), to import.
            HKQuantityType(.heartRate),
            HKQuantityType(.distanceWalkingRunning),
            HKQuantityType(.runningSpeed),
            HKQuantityType(.runningPower),
            HKQuantityType(.stepCount),
            HKSeriesType.workoutRoute(),
            // Set-up: age and sex for the heart-rate limits, so nobody has to type them.
            HKCharacteristicType(.dateOfBirth),
            HKCharacteristicType(.biologicalSex),
        ]
        do {
            try await store.requestAuthorization(toShare: [HKObjectType.workoutType()], read: read)
            return true
        } catch {
            DiagnosticsLog.shared.record("health", "authorization: \(error.localizedDescription)")
            return false
        }
    }

    /// The morning a sample belongs to: anything after 6 pm counts towards the next morning.
    static func morning(_ d: Date, cal: Calendar = .current) -> String {
        let shifted = cal.component(.hour, from: d) >= 18 ? d.addingTimeInterval(86_400) : d
        return CoachBook.day(shifted)
    }

    /// One night per morning, last `days` days.
    func nights(days: Int = 60) async -> [ReadinessNight] {
        guard available else { return [] }
        let start = Date().addingTimeInterval(-Double(days) * 86_400)
        async let hrv = samples(HKQuantityType(.heartRateVariabilitySDNN), since: start)
        async let rhr = samples(HKQuantityType(.restingHeartRate), since: start)
        async let sleep = sleepSamples(since: start)
        var byDay: [String: (hrv: [Double], rhr: [Double], sleepMin: Double)] = [:]
        for s in await hrv {
            let q = (s as? HKQuantitySample)?.quantity.doubleValue(for: .secondUnit(with: .milli)) ?? 0
            // Overnight readings only: the watch also samples HRV during the day, at rest and not.
            let h = Calendar.current.component(.hour, from: s.startDate)
            if q > 0 && (h >= 22 || h < 9) { byDay[Self.morning(s.startDate), default: ([], [], 0)].hrv.append(q) }
        }
        for s in await rhr {
            let q = (s as? HKQuantitySample)?.quantity.doubleValue(for: HKUnit.count().unitDivided(by: .minute())) ?? 0
            if q > 0 { byDay[CoachBook.day(s.startDate), default: ([], [], 0)].rhr.append(q) }
        }
        for s in await sleep {
            byDay[Self.morning(s.endDate), default: ([], [], 0)].sleepMin += s.endDate.timeIntervalSince(s.startDate) / 60
        }
        return byDay.map { day, v in
            ReadinessNight(day: day,
                           hrvMs: v.hrv.isEmpty ? nil : v.hrv.reduce(0, +) / Double(v.hrv.count),
                           restingHr: v.rhr.last,
                           sleepMin: v.sleepMin > 0 ? v.sleepMin : nil)
        }.sorted { $0.day < $1.day }
    }

    /// Apple's cardio fitness estimate (VO2 max, ml/kg/min), from outdoor walks and runs with the watch.
    func vo2Max(days: Int = 365) async -> [HealthPoint] {
        await points(HKQuantityType(.vo2Max), unit: HKUnit(from: "ml/kg*min"), days: days)
    }

    /// Apple's cardio recovery: heart-rate drop one minute after a workout ends (bpm).
    func cardioRecovery(days: Int = 365) async -> [HealthPoint] {
        await points(HKQuantityType(.heartRateRecoveryOneMinute), unit: HKUnit.count().unitDivided(by: .minute()), days: days)
    }

    /// Age and sex from the Health profile (nil when not filled in or not shared).
    func characteristics() -> (age: Double?, sex: Sex?) {
        guard available else { return (nil, nil) }
        var age: Double?
        if let dob = try? store.dateOfBirthComponents(), let d = Calendar.current.date(from: dob) {
            age = Double(Calendar.current.dateComponents([.year], from: d, to: Date()).year ?? 0)
        }
        var sex: Sex?
        switch (try? store.biologicalSex())?.biologicalSex {
        case .female: sex = .female
        case .male: sex = .male
        default: sex = nil
        }
        return (age.flatMap { $0 >= 10 && $0 <= 100 ? $0 : nil }, sex)
    }

    /// The latest resting heart rate Apple measured (last 30 days).
    func latestRestingHr() async -> Double? {
        await points(HKQuantityType(.restingHeartRate), unit: HKUnit.count().unitDivided(by: .minute()), days: 30).last?.value
    }

    private func points(_ type: HKQuantityType, unit: HKUnit, days: Int) async -> [HealthPoint] {
        guard available else { return [] }
        let start = Date().addingTimeInterval(-Double(days) * 86_400)
        return await samples(type, since: start).compactMap { s in
            (s as? HKQuantitySample).map { HealthPoint(date: $0.startDate, value: $0.quantity.doubleValue(for: unit)) }
        }
    }

    // MARK: - the cycle (opt-in)

    /// The most recent start of a period in the last 60 days, asking for the one permission it needs.
    func lastPeriodStart() async -> Date? {
        guard available else { return nil }
        let type = HKCategoryType(.menstrualFlow)
        try? await store.requestAuthorization(toShare: [], read: [type])
        let days = await samples(type, since: Date().addingTimeInterval(-60 * 86_400)).compactMap { $0 as? HKCategorySample }
            .filter { $0.value != 5 }   // 5 = "none" (no flow) in both the old and new enums
            .map { Calendar.current.startOfDay(for: $0.startDate) }
        // A start is a flow day with no flow in the five days before it.
        let sorted = Array(Set(days)).sorted()
        return sorted.last { d in !sorted.contains { $0 < d && d.timeIntervalSince($0) <= 5 * 86_400 } }
    }

    // MARK: - runs from other apps

    /// Running workouts in Health not written by Zone Two and not already here, as sessions.
    func externalRuns(since: Date, skipping existing: [CompactSession]) async -> [CompactSession] {
        guard available else { return [] }
        let pred = NSCompoundPredicate(andPredicateWithSubpredicates: [
            HKQuery.predicateForWorkouts(with: .running),
            HKQuery.predicateForSamples(withStart: since, end: Date()),
        ])
        let workouts: [HKWorkout] = await withCheckedContinuation { cont in
            let q = HKSampleQuery(sampleType: .workoutType(), predicate: pred, limit: HKObjectQueryNoLimit,
                                  sortDescriptors: [NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: true)]) { _, s, error in
                if let error { DiagnosticsLog.shared.record("health", "workouts: \(error.localizedDescription)") }
                cont.resume(returning: (s as? [HKWorkout]) ?? [])
            }
            store.execute(q)
        }
        var out: [CompactSession] = []
        for w in workouts {
            let bundle = w.sourceRevision.source.bundleIdentifier
            if bundle.hasPrefix("com.dgkenn.pacecoach") { continue }
            if HealthImport.isDuplicate(w.startDate, of: existing + out) { continue }
            if let s = await session(for: w) { out.append(s) }
        }
        DiagnosticsLog.shared.record("health", "\(workouts.count) running workouts since \(CoachBook.day(since)), \(out.count) new from other apps")
        return out
    }

    private func session(for w: HKWorkout) async -> CompactSession? {
        let bpm = HKUnit.count().unitDivided(by: .minute())
        var ws = WorkoutSamples(start: w.startDate, end: w.endDate, sourceName: w.sourceRevision.source.name,
                                totalDistanceM: w.statistics(for: HKQuantityType(.distanceWalkingRunning))?.sumQuantity()?.doubleValue(for: .meter()))
        let src = w.sourceRevision.source
        ws.hr = await during(w, HKQuantityType(.heartRate), source: src).map { ($0.startDate, $0.quantity.doubleValue(for: bpm)) }
        ws.distance = await during(w, HKQuantityType(.distanceWalkingRunning), source: src)
            .map { ($0.startDate, $0.endDate, $0.quantity.doubleValue(for: .meter())) }
        ws.speed = await during(w, HKQuantityType(.runningSpeed), source: src)
            .map { ($0.startDate, $0.quantity.doubleValue(for: HKUnit.meter().unitDivided(by: .second()))) }
        ws.power = await during(w, HKQuantityType(.runningPower), source: src).map { ($0.startDate, $0.quantity.doubleValue(for: .watt())) }
        ws.steps = await during(w, HKQuantityType(.stepCount), source: src).map { ($0.startDate, $0.endDate, $0.quantity.doubleValue(for: .count())) }
        ws.route = await route(for: w)
        return HealthImport.session(ws)
    }

    /// Samples inside the workout: the workout's own app's when it wrote them, else one other source's
    /// (the one with the most), so two devices' distance is never added together.
    private func during(_ w: HKWorkout, _ type: HKQuantityType, source: HKSource) async -> [HKQuantitySample] {
        let all = await samples(type, from: w.startDate, to: w.endDate).compactMap { $0 as? HKQuantitySample }
        let own = all.filter { $0.sourceRevision.source == source }
        if !own.isEmpty { return own }
        let groups = Dictionary(grouping: all) { $0.sourceRevision.source.bundleIdentifier }
        return groups.values.max { $0.count < $1.count } ?? []
    }

    private func route(for w: HKWorkout) async -> [(at: Date, lat: Double, lon: Double)] {
        let routes: [HKWorkoutRoute] = await withCheckedContinuation { cont in
            let q = HKSampleQuery(sampleType: HKSeriesType.workoutRoute(), predicate: HKQuery.predicateForObjects(from: w),
                                  limit: HKObjectQueryNoLimit, sortDescriptors: nil) { _, s, _ in
                cont.resume(returning: (s as? [HKWorkoutRoute]) ?? [])
            }
            store.execute(q)
        }
        guard let r = routes.first else { return [] }
        return await withCheckedContinuation { cont in
            var pts: [(at: Date, lat: Double, lon: Double)] = []
            var done = false
            let q = HKWorkoutRouteQuery(route: r) { _, locations, finished, error in
                if let locations { for l in locations { pts.append((at: l.timestamp, lat: l.coordinate.latitude, lon: l.coordinate.longitude)) } }
                if (finished || error != nil) && !done { done = true; cont.resume(returning: pts) }
            }
            store.execute(q)
        }
    }

    private func samples(_ type: HKSampleType, from: Date, to: Date) async -> [HKSample] {
        await withCheckedContinuation { cont in
            let pred = HKQuery.predicateForSamples(withStart: from, end: to, options: [])
            let q = HKSampleQuery(sampleType: type, predicate: pred, limit: HKObjectQueryNoLimit,
                                  sortDescriptors: [NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: true)]) { _, s, _ in
                cont.resume(returning: s ?? [])
            }
            store.execute(q)
        }
    }

    private func samples(_ type: HKSampleType, since: Date) async -> [HKSample] {
        await withCheckedContinuation { cont in
            let pred = HKQuery.predicateForSamples(withStart: since, end: Date())
            let q = HKSampleQuery(sampleType: type, predicate: pred, limit: HKObjectQueryNoLimit,
                                  sortDescriptors: [NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: true)]) { _, s, error in
                if let error { DiagnosticsLog.shared.record("health", "\(type.identifier): \(error.localizedDescription)") }
                cont.resume(returning: s ?? [])
            }
            store.execute(q)
        }
    }

    /// Asleep intervals only (core, deep, REM, or "asleep" from older sources), not time in bed.
    private func sleepSamples(since: Date) async -> [HKCategorySample] {
        let all = await samples(HKCategoryType(.sleepAnalysis), since: since).compactMap { $0 as? HKCategorySample }
        let asleep: Set<Int> = [HKCategoryValueSleepAnalysis.asleepUnspecified.rawValue, HKCategoryValueSleepAnalysis.asleepCore.rawValue,
                                HKCategoryValueSleepAnalysis.asleepDeep.rawValue, HKCategoryValueSleepAnalysis.asleepREM.rawValue]
        // The watch and the phone can both record a night: keep the watch's when both exist.
        let fromWatch = all.filter { $0.sourceRevision.productType?.hasPrefix("Watch") == true }
        return (fromWatch.isEmpty ? all : fromWatch).filter { asleep.contains($0.value) }
    }

    /// Open Zone Two on the watch, ready to start (iOS starts the watch app with this workout).
    func startWatchApp() async -> String? {
        guard available else { return "Health is not available on this device." }
        let config = HKWorkoutConfiguration()
        config.activityType = .running
        config.locationType = .outdoor
        let store = self.store
        return await withCheckedContinuation { cont in
            store.startWatchApp(with: config) { ok, error in
                let msg = error?.localizedDescription ?? (ok ? nil : "The watch did not open the app.")
                DiagnosticsLog.shared.record("watch", msg.map { "start on watch failed: \($0)" } ?? "asked the watch to start the run")
                cont.resume(returning: msg)
            }
        }
    }
}
