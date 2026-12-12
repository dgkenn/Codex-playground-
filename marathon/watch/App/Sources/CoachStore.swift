// The coach on the iPhone: CoachCore.CoachBook kept in a file, the bundled training plan, Health
// readiness, niggles, and every run (watch runs and imported Bluefy runs). A watch run is judged
// once; when the step changes, the new plan goes to the watch straight away.

import Foundation
import SwiftUI
import CoachCore

final class CoachStore: ObservableObject {
    static let shared = CoachStore()

    @Published private(set) var book: CoachBook
    @Published private(set) var runs: [CompactSession] = []
    @Published private(set) var latest: CoachRecord?
    @Published private(set) var healthStatus = "not read yet"
    /// Apple's cardio fitness (VO2 max) and one-minute cardio recovery, read from Health.
    @Published private(set) var vo2: [HealthPoint] = []
    @Published private(set) var cardioRecovery: [HealthPoint] = []
    let plan: TrainingPlan?

    private let url: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base.appendingPathComponent("coach.json")
    }()

    init() {
        plan = Bundle.main.url(forResource: "plan", withExtension: "json")
            .flatMap { try? Data(contentsOf: $0) }.flatMap { try? TrainingPlan.decode($0) }
        if AppInfo.isDemo {
            book = DemoData.book
            runs = DemoData.sessions
            vo2 = DemoData.vo2
            latest = book.state.records.last
            return
        }
        book = CoachBook.decoded(try? Data(contentsOf: url))
        latest = book.state.records.last(where: { $0.stepWhy != "imported" })
        powerModel = PowerGuide.fit(Sessions.store.all().filter(\.fromWatch))
        reload()
        autoBackup()
    }

    // MARK: - runs

    /// The athlete's power-to-heart-rate line from recent watch runs with power (PowerGuide).
    private(set) var powerModel: PowerModel?

    /// The plan the watch runs: the book's, plus the watts that settle at the ceiling once learned.
    var outgoingPlan: RunPlan {
        var p = book.plan
        p.ceilingWatts = PowerGuide.ceilingWatts(powerModel, ceilingBpm: p.ceilingBpm)
        return p
    }

    /// Read the runs on the phone and judge any watch run not yet judged, oldest first.
    func reload() {
        guard !AppInfo.isDemo else { return }
        runs = Sessions.store.all()
        var changed = false
        let before = outgoingPlan
        for s in runs.reversed() where s.fromWatch {
            if let rec = book.apply(s) {
                changed = true
                latest = rec
                markDone(on: DateParse.iso(s.startedAt) ?? Date(), type: "run_walk")
                DiagnosticsLog.shared.record("coach", "\(s.startedAt): \(rec.verdict.rawValue) — \(rec.stepWhy)")
            }
        }
        if changed { save(); autoBackup(force: true) }
        if changed { powerModel = PowerGuide.fit(runs.filter(\.fromWatch)) }
        if outgoingPlan != before || Connectivity.shared.plan != outgoingPlan { pushPlan() }
        MorningBrief.reschedule(self)
    }

    func delete(_ s: CompactSession) {
        Sessions.store.delete(s)
        runs = Sessions.store.all()
    }

    func record(for s: CompactSession) -> CoachRecord? {
        book.state.records.last { $0.startedAt == s.startedAt }
    }

    // MARK: - ladder and limits

    func setRung(_ i: Int) {
        book.setRung(i)
        DiagnosticsLog.shared.record("coach", "step set by hand to \(Ladder.rungs[i].label)")
        save(); pushPlan()
    }

    func setProfile(_ p: CoachProfile) {
        if p.ceilingBaseBpm != book.state.profile.ceilingBaseBpm { book.setCeiling(p.ceilingBaseBpm) }
        var q = p
        q.ceilingSetAt = book.state.profile.ceilingSetAt
        book.setProfile(q)
        save(); pushPlan()
    }

    // MARK: - plan

    var position: PlanPosition { book.state.position }

    func week(offset: Int = 0) -> PlanWeek? {
        plan?.week(position.phase, position.week + offset)
    }

    func session(day: Int) -> PlanSession? { week()?.sessions.first { $0.day == day } }

    func isDone(day: Int) -> Bool { position.done.contains(PlanPosition.key(position.phase, position.week, day)) }

    func toggleDone(day: Int) {
        var p = position
        let k = PlanPosition.key(p.phase, p.week, day)
        if let i = p.done.firstIndex(of: k) { p.done.remove(at: i) } else { p.done.append(k) }
        book.setPosition(p); save()
    }

    private func markDone(on date: Date, type: String) {
        let d = TrainingPlan.dayIndex(date)
        guard session(day: d)?.type == type, !isDone(day: d) else { return }
        var p = position
        p.done.append(PlanPosition.key(p.phase, p.week, d))
        book.setPosition(p)
    }

    func setWeek(phase: String, week: Int) {
        var p = position
        p.phase = phase
        p.week = max(1, week)
        book.setPosition(p); save()
    }

    func nextWeek() {
        guard let ph = plan?.phase(position.phase) else { return }
        if position.week < ph.weeks.count { setWeek(phase: ph.phase, week: position.week + 1); return }
        if let i = plan?.phases.firstIndex(where: { $0.phase == ph.phase }), let next = plan?.phases[safe: i + 1] {
            setWeek(phase: next.phase, week: 1)
        }
    }

    // MARK: - readiness and niggles

    func refreshHealth() async {
        guard Health.shared.available else { return }
        _ = await Health.shared.requestAuthorization()
        let nights = await Health.shared.nights()
        let v = await Health.shared.vo2Max()
        let rec = await Health.shared.cardioRecovery()
        await MainActor.run {
            for n in nights { book.record(night: n) }
            healthStatus = nights.isEmpty ? "no overnight data from the watch yet"
                                          : "\(nights.count) nights from Health (\(nights.filter { $0.hrvMs != nil }.count) with HRV)"
            DiagnosticsLog.shared.record("health", healthStatus)
            // Every 14 days: resting heart rate from Health (zones, load and readiness use it).
            if let change = book.refreshRestingFromHealth() {
                DiagnosticsLog.shared.record("profile", change)
                pushPlan()
            }
            vo2 = v
            cardioRecovery = rec
            save()
            MorningBrief.reschedule(self)
        }
        if UserDefaults.standard.object(forKey: Self.autoImportKey) as? Bool ?? true {
            let msg = await importFromHealth()
            if let msg { await MainActor.run { DiagnosticsLog.shared.record("health", msg) } }
        }
    }

    func checkIn(soreness: Int, fatigue: Int, stress: Int, illness: Bool, sleepHours: Double?) {
        let today = CoachBook.day(Date())
        book.record(night: ReadinessNight(day: today, sleepMin: sleepHours.map { $0 * 60 },
                                          soreness: soreness, fatigue: fatigue, stress: stress, illness: illness))
        DiagnosticsLog.shared.record("readiness", "check-in \(today): sore \(soreness) tired \(fatigue) stress \(stress) ill \(illness)")
        save()
    }

    var checkedInToday: Bool {
        book.state.nights.contains { $0.day == CoachBook.day(Date()) && ($0.soreness != nil || $0.illness) }
    }

    func logPain(_ e: PainEntry) {
        book.log(pain: e)
        DiagnosticsLog.shared.record("niggle", "\(e.day) \(e.site) \(e.level)/10 \(e.timing.rawValue)\(e.focal ? " focal" : "")")
        save()
    }

    func deletePain(_ e: PainEntry) { book.deletePain(e); save() }

    // MARK: - backup and import

    func backupData() -> Data { PaceCoachBackup(book: book.state, runs: Sessions.store.all()).data() }

    /// A file or pasted text: this app's backup, a web backup or export, or one web session.
    /// What is here now is backed up first, so an import can always be undone.
    func importData(_ data: Data) -> String {
        let isBackup = PaceCoachBackup.decode(data) != nil
        if isBackup || WebImport.read(data) != nil { autoBackup(force: true, note: "before-import") }
        if let b = PaceCoachBackup.decode(data) {
            book.restore(b.book)
            for r in b.runs { _ = try? Sessions.store.save(r) }
            runs = Sessions.store.all()
            save(); pushPlan()
            return "Restored: \(b.runs.count) runs, step \(book.state.ladder.rung + 1) (\(book.rung.label))."
        }
        if let w = WebImport.read(data) {
            let had = Set(Sessions.store.all().map(\.startedAt))
            for r in w.runs { _ = try? Sessions.store.save(r) }
            book.merge(w)
            let new = w.runs.filter { !had.contains($0.startedAt) }.count
            var msg = "Imported from the web app: \(w.summary)."
            if new < w.runs.count { msg += " \(new) new; \(w.runs.count - new) were already here and were refreshed." }
            if let a = w.age, let rest = w.restingHr,
               a != book.state.profile.age || rest != book.state.profile.restingHr {
                var p = book.state.profile
                p.age = a; p.restingHr = rest
                book.setProfile(p)
                msg += " Profile set to the web app's: age \(Int(a)), resting \(Int(rest))."
            }
            if let r = w.rung, r != book.state.ladder.rung {
                book.setRung(r)
                msg += " Step set to the web app's: \(Ladder.rungs[r].label)."
            }
            runs = Sessions.store.all()
            save(); pushPlan()
            autoBackup(force: true)
            DiagnosticsLog.shared.record("import", msg)
            return msg
        }
        return "That is not a Pace Coach backup, a web-app backup, or a copied session."
    }

    // MARK: - runs from other apps (Apple Health)

    static let autoImportKey = "pacecoach.healthImport.auto"
    private static let importedUntilKey = "pacecoach.healthImport.until"

    /// Running workouts other apps wrote to Health since the last look (90 days the first time).
    /// Returns a sentence when something came in, nil when nothing new.
    @discardableResult
    func importFromHealth(all: Bool = false) async -> String? {
        guard Health.shared.available else { return nil }
        let last = UserDefaults.standard.object(forKey: Self.importedUntilKey) as? Date
        let since = all || last == nil ? Date().addingTimeInterval(-90 * 86_400) : last!.addingTimeInterval(-86_400)
        let existing = Sessions.store.all()
        let found = await Health.shared.externalRuns(since: since, skipping: existing)
        await MainActor.run {
            for s in found { _ = try? Sessions.store.save(s) }
            UserDefaults.standard.set(Date(), forKey: Self.importedUntilKey)
            if !found.isEmpty { runs = Sessions.store.all(); autoBackup(force: true) }
        }
        if found.isEmpty { return all ? "No new runs from other apps in Health." : nil }
        let names = Set(found.map { $0.notes.replacingOccurrences(of: "Imported from Apple Health, recorded by ", with: "").dropLast() })
        return "Brought in \(found.count) run\(found.count == 1 ? "" : "s") from Health (\(names.sorted().joined(separator: ", ")))."
    }

    // MARK: - automatic backups
    //
    // Documents/Backups, visible in the Files app (On My iPhone → Pace Coach): one file a day (the day's
    // latest state), plus one before every import or restore. The newest 20 are kept.

    @Published private(set) var backups: [URL] = []
    private var lastAutoBackup = Date.distantPast

    static let backupsDir: URL = {
        let d = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Backups", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    func autoBackup(force: Bool = false, note: String? = nil) {
        guard !AppInfo.isDemo else { return }
        defer { listBackups() }
        guard force || Date().timeIntervalSince(lastAutoBackup) > 600 else { return }
        guard !Sessions.store.all().isEmpty || !book.state.records.isEmpty else { return }
        lastAutoBackup = Date()
        var name = PaceCoachBackup.fileName()
        if let n = note {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "HHmmss"
            name = name.replacingOccurrences(of: ".json", with: "-\(f.string(from: Date()))-\(n).json")
        }
        do {
            try backupData().write(to: Self.backupsDir.appendingPathComponent(name), options: .atomic)
        } catch {
            DiagnosticsLog.shared.record("backup", "automatic backup failed: \(error.localizedDescription)")
            return
        }
        let all = backupFiles()
        for old in all.dropFirst(20) { try? FileManager.default.removeItem(at: old) }
    }

    private func backupFiles() -> [URL] {
        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(at: Self.backupsDir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        func mod(_ u: URL) -> Date { (try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast }
        return files.filter { $0.pathExtension == "json" }.sorted { mod($0) > mod($1) }
    }

    func listBackups() { backups = backupFiles() }

    func restore(from url: URL) -> String {
        guard let d = try? Data(contentsOf: url) else { return "Could not read \(url.lastPathComponent)." }
        return importData(d)
    }

    // MARK: - watch

    func startOnWatch() async -> String? {
        pushPlan()
        return await Health.shared.startWatchApp()
    }

    private func pushPlan() {
        guard !AppInfo.isDemo else { return }
        Connectivity.shared.setPlan(outgoingPlan)
        objectWillChange.send()
    }

    private func save() {
        guard !AppInfo.isDemo else { objectWillChange.send(); return }
        do { try book.encoded().write(to: url, options: .atomic) } catch {
            DiagnosticsLog.shared.record("coach", "save failed: \(error.localizedDescription)")
        }
        objectWillChange.send()
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
