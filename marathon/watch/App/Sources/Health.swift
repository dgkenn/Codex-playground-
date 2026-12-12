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

    private func points(_ type: HKQuantityType, unit: HKUnit, days: Int) async -> [HealthPoint] {
        guard available else { return [] }
        let start = Date().addingTimeInterval(-Double(days) * 86_400)
        return await samples(type, since: start).compactMap { s in
            (s as? HKQuantitySample).map { HealthPoint(date: $0.startDate, value: $0.quantity.doubleValue(for: unit)) }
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

    /// Open Pace Coach on the watch, ready to start (iOS starts the watch app with this workout).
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
