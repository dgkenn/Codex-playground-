// The coach on the iPhone: CoachCore.CoachBook kept in a file, the bundled training plan, Health
// readiness, niggles, and every run (watch runs and imported Bluefy runs). A watch run is judged
// once; when the step changes, the new plan goes to the watch straight away.

import Foundation
import SwiftUI
import CoachCore

final class CoachStore: ObservableObject {
    static let shared = CoachStore()

    @Published private(set) var book: CoachBook
    @Published var runs: [CompactSession] = []
    @Published private(set) var latest: CoachRecord?
    @Published private(set) var healthStatus = "not read yet"
    /// Apple's cardio fitness (VO2 max) and one-minute cardio recovery, read from Health.
    @Published private(set) var vo2: [HealthPoint] = []
    @Published private(set) var cardioRecovery: [HealthPoint] = []
    /// The runner's plan: one built in onboarding (stored), else the engine's bundled plan.
    @Published private(set) var plan: TrainingPlan?
    /// Fuelling reminders (More → Fuelling), carried to the watch in the plan.
    @Published var fuel: FuelSettings = CoachStore.loadFuel() { didSet { saveFuel(); pushPlan() } }
    /// Shoes and the pairs each run wore (More → Shoes).
    @Published var shoes: ShoeBook = CoachStore.loadShoes() { didSet { saveShoes() } }
    /// Heat and humidity now, and the coolest time today (Open-Meteo, where the runner last ran).
    @Published var heatAdvice: String?
    var weatherFetchedAt: Date?

    private let planURL: URL = {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("my-plan.json")
    }()

    /// Distances and paces in miles (default) or kilometres.
    static let milesKey = "zonetwo.units.miles"
    var miles: Bool { UserDefaults.standard.object(forKey: Self.milesKey) as? Bool ?? true }

    private let url: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base.appendingPathComponent("coach.json")
    }()

    init() {
        let bundled = Bundle.main.url(forResource: "plan", withExtension: "json")
            .flatMap { try? Data(contentsOf: $0) }.flatMap { try? TrainingPlan.decode($0) }
        if AppInfo.isDemo {
            plan = DemoData.plan
            book = DemoData.book
            if let here = DemoData.plan.position(on: Date()) {
                var pos = PlanPosition(); pos.phase = here.phase; pos.week = here.week
                pos.done = (0..<TrainingPlan.dayIndex(Date())).map { PlanPosition.key(here.phase, here.week, $0) }
                book.setPosition(pos)
            }
            runs = DemoData.sessions
            vo2 = DemoData.vo2
            latest = book.state.records.last
            var demo = book.state.profile
            demo.limitsAuto = true; demo.sex = .male
            book.setProfile(demo)
            book.updateLimits(sessions: runs, vdot: plan?.meta?.paces?.vdot)
            return
        }
        plan = (try? Data(contentsOf: planURL)).flatMap { try? TrainingPlan.decode($0) } ?? bundled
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
        return fuel.apply(to: p, expectedMinutes: p.expectedMinutes)
    }

    /// Read the runs on the phone and judge any watch run not yet judged, oldest first.
    func reload() {
        guard !AppInfo.isDemo else { return }
        syncPositionToDate()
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
        applyTreadmillFactor()
        assignShoes()
        recomputeLimits(pushIfChanged: false)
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

    /// Tick off the planned run on this day of the current week, whatever kind of run it was.
    private func markRunDone(on date: Date) {
        let cal = Calendar.current
        let monday = cal.date(byAdding: .day, value: -TrainingPlan.dayIndex(Date()), to: cal.startOfDay(for: Date())) ?? Date()
        guard date >= monday, date < monday.addingTimeInterval(7 * 86_400) else { return }
        let d = TrainingPlan.dayIndex(date)
        guard session(day: d)?.isRun == true, !isDone(day: d) else { return }
        var p = position
        p.done.append(PlanPosition.key(p.phase, p.week, d))
        book.setPosition(p)
        DiagnosticsLog.shared.record("plan", "day \(d) done by a run from Health")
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

    // MARK: - building and editing the plan

    /// Runs or verdicts on record: limits come from evidence rather than onboarding answers.
    var hasHistory: Bool { !runs.isEmpty || !book.state.records.isEmpty }

    /// True for a plan built in the app (it has a start date, paces and a goal).
    var hasBuiltPlan: Bool { plan?.meta != nil }

    /// Start a new plan: stored, placed at today's week, the watch told.
    func adopt(_ p: TrainingPlan) {
        plan = p
        try? p.encoded().write(to: planURL, options: .atomic)
        var pos = PlanPosition()
        if let here = p.position(on: Date()) { pos.phase = here.phase; pos.week = here.week }
        book.setPosition(pos)
        // A new runner starts the ladder where onboarding put them; a runner with history keeps theirs.
        if let r = p.meta?.startRung, book.state.records.isEmpty { book.setRung(r) }
        if let a = p.meta?.request {
            var prof = book.state.profile
            prof.age = a.age
            prof.restingHr = a.restingHr
            book.setProfile(prof)
        }
        DiagnosticsLog.shared.record("plan", "new plan: \(p.meta?.request.goal.label ?? "?"), \(p.totalWeeks) weeks")
        save(); pushPlan(); autoBackup(force: true)
        MorningBrief.reschedule(self)
    }

    func storePlan(_ p: TrainingPlan) {
        plan = p
        if !AppInfo.isDemo { try? p.encoded().write(to: planURL, options: .atomic) }
        MorningBrief.reschedule(self)
    }

    /// A dated plan follows the calendar: this week is the week today falls in.
    func syncPositionToDate() {
        guard let p = plan, let here = p.position(on: Date()) else { return }
        if here.phase != position.phase || here.week != position.week {
            var pos = position
            pos.phase = here.phase; pos.week = here.week
            book.setPosition(pos); save()
        }
    }

    func moveSession(phase: String, week: Int, from: Int, to: Int) {
        guard var p = plan else { return }
        p.move(phase: phase, week: week, from: from, to: to)
        storePlan(p)
        DiagnosticsLog.shared.record("plan", "moved \(phase) w\(week) day \(from) → \(to)")
    }

    func isSkipped(phase: String, week: Int, day: Int) -> Bool {
        position.skipped?.contains(PlanPosition.key(phase, week, day)) == true
    }

    func toggleSkip(phase: String, week: Int, day: Int) {
        var pos = position
        let k = PlanPosition.key(phase, week, day)
        var list = pos.skipped ?? []
        if let i = list.firstIndex(of: k) { list.remove(at: i) } else { list.append(k) }
        pos.skipped = list
        book.setPosition(pos); save()
    }

    func replaceSession(phase: String, week: Int, day: Int, with session: PlanSession?) {
        guard var p = plan else { return }
        p.replace(phase: phase, week: week, day: day, with: session)
        storePlan(p)
        DiagnosticsLog.shared.record("plan", "\(phase) w\(week) day \(day) → \(session?.displayName(miles: false) ?? "rest")")
    }

    /// Kilometres a week lately: the mean of the last two finished weeks (nil without runs).
    var recentWeeklyKm: Double? {
        let prof = book.state.profile
        let weeks = ProgressReport(sessions: runs, restingHr: prof.restingHr, hrMax: prof.hrMax).weeks.dropLast().suffix(2)
        guard !weeks.isEmpty, weeks.contains(where: { $0.runs > 0 }) else { return nil }
        return weeks.reduce(0) { $0 + Double($1.distanceM) / 1000 } / Double(weeks.count)
    }

    /// Last week, if most of it did not happen.
    var lastWeekReview: WeekReview? {
        guard let p = plan, p.meta != nil else { return nil }
        let abs = absoluteWeek(position.phase, position.week)
        guard abs > 1 else { return nil }
        var n = 0
        for ph in p.phases {
            if abs - 1 <= n + ph.weeks.count {
                let wk = abs - 1 - n
                let w = ph.weeks[wk - 1]
                let done = (0..<7).filter { position.done.contains(PlanPosition.key(ph.phase, wk, $0)) }
                // Runs recorded that week count as done even if not ticked.
                let monday = p.weekStart(ph.phase, wk) ?? Date.distantPast
                let ran = runs.compactMap { DateParse.iso($0.startedAt) }.filter { $0 >= monday && $0 < monday.addingTimeInterval(7 * 86_400) }
                    .map { TrainingPlan.dayIndex($0) }
                return PlanBuilder.review(planned: w, doneDays: Array(Set(done + ran)), skippedDays: [])
            }
            n += ph.weeks.count
        }
        return nil
    }

    /// Rebuild from this week on what was really run (after a week that did not happen).
    func rebuildFromHere() {
        guard let r = plan?.meta?.request else { return }
        adopt(PlanBuilder.replan(r, from: Date(), recentWeeklyKm: recentWeeklyKm,
                                 continuousMinutes: book.state.ladder.rung >= GoalEstimate.goalRung ? 30 : nil))
    }

    /// "Not feeling 100%": today adjusted for the reason (nil from the library means rest).
    func adjustToday(_ reason: DayAdjustment) {
        let d = TrainingPlan.dayIndex(Date())
        guard let meta = plan?.meta, let lib = Workouts(meta: meta), let s = session(day: d) else { return }
        replaceSession(phase: position.phase, week: position.week, day: d, with: lib.adjust(s, for: reason))
    }

    /// Holiday or travel: the week becomes a few short easy runs.
    func holidayWeek(phase: String, week: Int) {
        guard var p = plan, let meta = p.meta, let lib = Workouts(meta: meta), let ph = p.phase(phase), week <= ph.weeks.count else { return }
        let w = ph.weeks[week - 1]
        for s in w.sessions where s.isRun { p.replace(phase: phase, week: week, day: s.day, with: nil) }
        for s in lib.holiday(w) { p.replace(phase: phase, week: week, day: s.day, with: s) }
        storePlan(p)
        DiagnosticsLog.shared.record("plan", "holiday week \(phase) w\(week)")
    }

    /// From onboarding: who the runner is. New runners get automatic limits from the start.
    func applyOnboardingProfile(sex: Sex, heartMeds: Bool) {
        var p = book.state.profile
        p.sex = sex
        p.heartMeds = heartMeds
        if book.state.records.isEmpty { p.limitsAuto = true }
        book.setProfile(p)
        recomputeLimits()
    }

    /// Re-estimate the personal ceiling and floor from every run and talk test; tell the watch if
    /// the limits in force changed.
    func recomputeLimits(pushIfChanged: Bool = true) {
        guard !AppInfo.isDemo || book.state.limits == nil else { return }
        let before = outgoingPlan
        for n in book.updateLimits(sessions: runs, vdot: plan?.meta?.paces?.vdot) { DiagnosticsLog.shared.record("limits", n) }
        save()
        if pushIfChanged, outgoingPlan != before { pushPlan() }
    }

    /// The cycle from Health (asked for only when the runner turns it on).
    func readCycle() async {
        guard book.state.profile.trackCycle, let start = await Health.shared.lastPeriodStart() else { return }
        await MainActor.run {
            var p = book.state.profile
            p.lastPeriodStart = start
            book.setProfile(p)
            save(); pushPlan()
        }
    }

    /// Today's gentler version when readiness says so.
    var easierToday: (session: PlanSession, why: String)? {
        guard let meta = plan?.meta, let lib = Workouts(meta: meta),
              let s = session(day: TrainingPlan.dayIndex(Date())), !isDone(day: TrainingPlan.dayIndex(Date())) else { return nil }
        return lib.easier(s, band: book.readiness().band)
    }

    /// The plan's paces follow a new race or time-trial result from this week on.
    func updateFitness(_ race: RecentRace) -> String {
        guard let p = plan, p.meta != nil else { return "Build a plan first." }
        let vdot = Daniels.vdot(distanceM: race.distanceM, seconds: race.seconds)
        let week = absoluteWeek(position.phase, position.week)
        storePlan(PlanBuilder.recalibrate(p, vdot: vdot, fromWeek: week))
        DiagnosticsLog.shared.record("plan", String(format: "paces recalibrated to VDOT %.1f from week %d", vdot, week))
        return String(format: "Paces updated from this week on (fitness score %.1f).", vdot)
    }

    func absoluteWeek(_ phase: String, _ week: Int) -> Int {
        var n = 0
        for ph in plan?.phases ?? [] {
            if ph.phase == phase { return n + week }
            n += ph.weeks.count
        }
        return week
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
            recomputeLimits()
            vo2 = v
            cardioRecovery = rec
            save()
            MorningBrief.reschedule(self)
        }
        if book.state.profile.trackCycle { await readCycle() }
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
        return "That is not a Zone Two backup, a web-app backup, or a copied session."
    }

    // MARK: - runs from other apps (Apple Health)

    static let autoImportKey = "pacecoach.healthImport.auto"
    private static let importedUntilKey = "pacecoach.healthImport.until"

    /// Running workouts other apps wrote to Health since the last look (90 days the first time).
    /// Returns a sentence when something came in, nil when nothing new.
    @discardableResult
    func importFromHealth(all: Bool = false, days: Int = 90) async -> String? {
        guard Health.shared.available else { return nil }
        let last = UserDefaults.standard.object(forKey: Self.importedUntilKey) as? Date
        let since = all || last == nil ? Date().addingTimeInterval(-Double(days) * 86_400) : last!.addingTimeInterval(-86_400)
        let existing = Sessions.store.all()
        let found = await Health.shared.externalRuns(since: since, skipping: existing)
        await MainActor.run {
            for s in found { _ = try? Sessions.store.save(s) }
            UserDefaults.standard.set(Date(), forKey: Self.importedUntilKey)
            // A run from any app on a planned run day this week ticks that day off.
            for s in found { if let d = DateParse.iso(s.startedAt) { markRunDone(on: d) } }
            if !found.isEmpty { runs = Sessions.store.all(); save(); autoBackup(force: true) }
        }
        if found.isEmpty { return all ? "No new runs from other apps in Health." : nil }
        let names = Set(found.map { $0.notes.replacingOccurrences(of: "Imported from Apple Health, recorded by ", with: "").dropLast() })
        return "Brought in \(found.count) run\(found.count == 1 ? "" : "s") from Health (\(names.sorted().joined(separator: ", ")))."
    }

    // MARK: - set-up from Apple Health

    /// What set-up learned from Health: the runner's history read, and the profile it filled in.
    struct HealthSetup {
        var insight: HistoryInsight?
        var imported: String?
        var age: Double?
        var sex: Sex?
        var restingHr: Double?
        var vo2max: Double?
    }

    /// One tap: ask for Health, bring in six months of runs from every app that writes there, read
    /// age, sex, resting heart rate and VO2 max into the profile, and analyse the running. Runs then
    /// feed progress, load, the heart-rate limits and summaries like any other; new ones keep coming
    /// in automatically.
    func setUpFromHealth() async -> HealthSetup {
        var out = HealthSetup()
        if AppInfo.isDemo {
            // Screenshots: the demo runs stand in for a Health history.
            try? await Task.sleep(for: .milliseconds(600))
            return await MainActor.run {
                HealthSetup(insight: HistoryAnalysis.analyze(runs, vo2max: 41.8, miles: miles), imported: nil, age: 30, sex: .male, restingHr: 58, vo2max: 41.8)
            }
        }
        guard Health.shared.available, await Health.shared.requestAuthorization() else {
            DiagnosticsLog.shared.record("setup", "Health not available or not allowed")
            return out
        }
        out.imported = await importFromHealth(all: true, days: 180)
        UserDefaults.standard.set(true, forKey: Self.autoImportKey)
        let ch = Health.shared.characteristics()
        out.age = ch.age; out.sex = ch.sex
        out.restingHr = await Health.shared.latestRestingHr()
        out.vo2max = await Health.shared.vo2Max(days: 180).last?.value
        let found = out
        out.insight = await MainActor.run { () -> HistoryInsight? in
            var p = book.state.profile
            if let a = found.age { p.age = a }
            if let s = found.sex, p.sex == .unspecified { p.sex = s }
            if let r = found.restingHr { p.restingHr = r.rounded() }
            book.setProfile(p)
            if let v = found.vo2max { vo2 = vo2.isEmpty ? [HealthPoint(date: Date(), value: v)] : vo2 }
            save()
            recomputeLimits()
            return HistoryAnalysis.analyze(runs, vo2max: found.vo2max, miles: miles)
        }
        DiagnosticsLog.shared.record("setup", "from Health: \(out.insight?.runs ?? 0) runs, age \(out.age.map { "\(Int($0))" } ?? "-"), sex \(out.sex?.rawValue ?? "-"), resting \(out.restingHr.map { "\(Int($0))" } ?? "-"), VO2 \(out.vo2max.map { String(format: "%.1f", $0) } ?? "-"), goal \(out.insight?.suggestedGoal.rawValue ?? "-")")
        return out
    }

    // MARK: - automatic backups
    //
    // Documents/Backups, visible in the Files app (On My iPhone → Zone Two): one file a day (the day's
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

    func pushPlan() {
        guard !AppInfo.isDemo else { return }
        Connectivity.shared.setPlan(outgoingPlan)
        Task { @MainActor in GarminLink.shared.send(self.outgoingPlan) }
        objectWillChange.send()
    }

    func save() {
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
