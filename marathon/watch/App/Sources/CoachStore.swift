// The coach on the iPhone: CoachCore.CoachBook, kept in a file, fed every run the watch sends. A run
// is judged once; when the step changes, the new plan goes to the watch straight away.

import Foundation
import SwiftUI
import CoachCore

final class CoachStore: ObservableObject {
    static let shared = CoachStore()

    @Published private(set) var book: CoachBook
    @Published private(set) var runs: [CompactSession] = []
    /// The latest decision, for the Coach tab's banner.
    @Published private(set) var latest: CoachRecord?

    private let url: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base.appendingPathComponent("coach.json")
    }()

    init() {
        if AppInfo.isDemo {
            book = DemoData.book
            runs = DemoData.sessions
            latest = book.state.records.last
            return
        }
        book = CoachBook.decoded(try? Data(contentsOf: url))
        latest = book.state.records.last
        reload()
    }

    /// Read the runs on the phone and judge any not yet judged, oldest first.
    func reload() {
        guard !AppInfo.isDemo else { return }
        runs = Sessions.store.all()
        var changed = false
        let before = book.plan
        for s in runs.reversed() {
            if let rec = book.apply(s) {
                changed = true
                latest = rec
                DiagnosticsLog.shared.record("coach", "\(s.startedAt): \(rec.verdict.rawValue) — \(rec.stepWhy)")
            }
        }
        if changed { save() }
        if book.plan != before || Connectivity.shared.plan != book.plan { pushPlan() }
    }

    func setRung(_ i: Int) {
        book.setRung(i)
        DiagnosticsLog.shared.record("coach", "step set by hand to \(Ladder.rungs[i].label)")
        save(); pushPlan()
    }

    func setProfile(ceiling: Double, floor: Double, warmupMin: Double) {
        if ceiling != book.state.profile.ceilingBaseBpm { book.setCeiling(ceiling) }
        var p = book.state.profile
        p.floorBpm = floor
        p.warmupMin = warmupMin
        book.setProfile(p)
        save(); pushPlan()
    }

    func delete(_ s: CompactSession) {
        Sessions.store.delete(s)
        runs = Sessions.store.all()
    }

    func record(for s: CompactSession) -> CoachRecord? {
        book.state.records.last { $0.startedAt == s.startedAt }
    }

    private func pushPlan() {
        guard !AppInfo.isDemo else { return }
        Connectivity.shared.setPlan(book.plan)
        objectWillChange.send()
    }

    private func save() {
        do { try book.encoded().write(to: url, options: .atomic) } catch {
            DiagnosticsLog.shared.record("coach", "save failed: \(error.localizedDescription)")
        }
        objectWillChange.send()
    }
}
