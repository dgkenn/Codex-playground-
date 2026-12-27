// Starts, updates and ends the run's Live Activity. iOS only lets an app start one while it is open,
// so it starts with a run on this iPhone (or, when chosen, on opening the app during a watch run); after that the
// watch's messages, which wake the app in the background, keep it current.

import ActivityKit
import CoachCore
import Foundation

@MainActor
enum LiveRun {
    private static var activity: Activity<LiveRunAttributes>?

    static var enabled: Bool { ActivityAuthorizationInfo().areActivitiesEnabled }

    /// iOS copies every Live Activity to a paired Apple Watch, where it opens the Smart Stack over whatever
    /// is on the screen, and there is no way to opt out per activity. During a watch run that took the run
    /// face off the wrist (December), so a run led by the watch shows on the iPhone in the app instead
    /// (`CompanionView`); the lock-screen card for watch runs is the runner's choice, off to begin with.
    static let watchRunsKey = "zonetwo.live.watchRuns"
    static var duringWatchRuns: Bool {
        get { UserDefaults.standard.bool(forKey: watchRunsKey) }
        set { UserDefaults.standard.set(newValue, forKey: watchRunsKey); if !newValue && !PhoneRun.shared.running { end() } }
    }

    static func start(_ state: LiveRunAttributes.ContentState) {
        guard enabled, activity == nil else { return }
        if let existing = Activity<LiveRunAttributes>.activities.first { activity = existing; update(state); return }
        do {
            activity = try Activity.request(attributes: LiveRunAttributes(title: "Zone Two"),
                                            content: .init(state: state, staleDate: Date().addingTimeInterval(120)))
            DiagnosticsLog.shared.record("live", "started")
        } catch {
            DiagnosticsLog.shared.record("live", "could not start: \(error.localizedDescription)")
        }
    }

    static func update(_ state: LiveRunAttributes.ContentState) {
        guard let a = activity ?? Activity<LiveRunAttributes>.activities.first else { return }
        activity = a
        Task { await a.update(.init(state: state, staleDate: Date().addingTimeInterval(120))) }
    }

    static func end() {
        let all = Activity<LiveRunAttributes>.activities
        activity = nil
        Task { for a in all { await a.end(nil, dismissalPolicy: .after(Date().addingTimeInterval(60))) } }
        DiagnosticsLog.shared.record("live", "ended")
    }

    /// A message from the watch: ["kind": "live", ...] or ["kind": "live-end"].
    static func receive(_ m: [String: Any], miles: Bool) {
        if (m["kind"] as? String) == "live-end" {
            RunCompanion.shared.ended(watchS: m["t"] as? Double ?? 0, startedAt: m["started"] as? Double)
            if !PhoneRun.shared.running { end() }
            LiveTrackSender.shared.update(phase: "done", rep: 0, reps: 0, distanceM: m["distanceM"] as? Double ?? 0, hr: nil,
                                          lat: m["lat"] as? Double, lon: m["lon"] as? Double, miles: miles)
            return
        }
        if let snap = LiveSnapshot(m) { RunCompanion.shared.receive(snap) }
        let s = LiveRunAttributes.ContentState(
            phase: m["phase"] as? String ?? "run", rep: m["rep"] as? Int ?? 0, reps: m["reps"] as? Int ?? 0,
            blockEnds: (m["blockEnds"] as? Double).map { Date(timeIntervalSince1970: $0) },
            hr: m["hr"] as? Int, distanceM: m["distanceM"] as? Double ?? 0,
            ceiling: m["ceiling"] as? Int ?? 0, floor: m["floor"] as? Int ?? 0, miles: miles)
        if !duringWatchRuns {
            if !Activity<LiveRunAttributes>.activities.isEmpty { end() }
        } else if PhoneRun.shared.running {
            // The phone's own recording already feeds the card.
        } else if activity == nil && Activity<LiveRunAttributes>.activities.isEmpty { start(s) } else { update(s) }
        LiveTrackSender.shared.update(phase: s.phase, rep: s.rep, reps: s.reps, distanceM: s.distanceM, hr: s.hr,
                                      lat: m["lat"] as? Double, lon: m["lon"] as? Double, miles: miles)
    }
}
