// The morning brief: a notification at the athlete's chosen time with today's session, its limits,
// and readiness (CoachCore.Brief for the words). The next seven mornings are scheduled whenever the
// app refreshes, so it arrives even if the app is not opened; today's carries readiness once the
// night's data or a check-in is in.

import SwiftUI
import UserNotifications
import CoachCore

enum MorningBrief {
    static let onKey = "pacecoach.brief.on"
    static let minuteKey = "pacecoach.brief.minuteOfDay"   // minutes after midnight, default 7:00
    private static let prefix = "brief-"

    static var isOn: Bool { UserDefaults.standard.bool(forKey: onKey) }
    static var minuteOfDay: Int { UserDefaults.standard.object(forKey: minuteKey) as? Int ?? 7 * 60 }

    /// Ask permission and turn it on; false when the athlete said no.
    static func enable(_ coach: CoachStore) async -> Bool {
        let ok = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
        UserDefaults.standard.set(ok, forKey: onKey)
        DiagnosticsLog.shared.record("brief", ok ? "on" : "notifications not allowed")
        if ok { await MainActor.run { reschedule(coach) } }
        return ok
    }

    static func disable() {
        UserDefaults.standard.set(false, forKey: onKey)
        clear()
    }

    private static func clear() {
        let c = UNUserNotificationCenter.current()
        c.getPendingNotificationRequests { reqs in
            c.removePendingNotificationRequests(withIdentifiers: reqs.map(\.identifier).filter { $0.hasPrefix(prefix) })
        }
    }

    /// The next seven mornings, each with that day's session.
    static func reschedule(_ coach: CoachStore, now: Date = Date()) {
        guard isOn, !AppInfo.isDemo else { return }
        let cal = Calendar.current
        let c = UNUserNotificationCenter.current()
        var requests: [UNNotificationRequest] = []
        let plan = coach.outgoingPlan
        for offset in 0..<7 {
            guard let day = cal.date(byAdding: .day, value: offset, to: cal.startOfDay(for: now)),
                  let fire = cal.date(byAdding: .minute, value: minuteOfDay, to: day), fire > now else { continue }
            let idx = TrainingPlan.dayIndex(day)
            let todayIdx = TrainingPlan.dayIndex(now)
            // Days past this plan week fall in the next one.
            let weekOffset = offset + todayIdx > 6 ? 1 : 0
            let session = coach.week(offset: weekOffset)?.sessions.first { $0.day == idx }
            let isToday = offset == 0
            let r = isToday ? coach.book.readiness(now: now).band : nil
            let lw = isToday ? coach.book.lightWhy(now: now) : nil
            let text = Brief.make(session: session, plan: plan, readiness: r, light: lw?.light,
                                  holdReason: lw?.light == .red ? lw?.why.first : nil)
            let content = UNMutableNotificationContent()
            content.title = text.title
            content.body = text.body
            content.sound = .default
            let comps = cal.dateComponents([.year, .month, .day, .hour, .minute], from: fire)
            requests.append(UNNotificationRequest(identifier: prefix + CoachBook.day(day), content: content,
                                                  trigger: UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)))
        }
        c.getPendingNotificationRequests { reqs in
            c.removePendingNotificationRequests(withIdentifiers: reqs.map(\.identifier).filter { $0.hasPrefix(prefix) })
            for r in requests { c.add(r) }
        }
    }
}

struct MorningBriefSettings: View {
    @EnvironmentObject var coach: CoachStore
    @State private var on = MorningBrief.isOn
    @State private var time = Calendar.current.date(byAdding: .minute, value: MorningBrief.minuteOfDay,
                                                   to: Calendar.current.startOfDay(for: Date())) ?? Date()
    @State private var note: String?
    @AppStorage(CoachStore.autoImportKey) private var autoImport = true
    @State private var importing = false

    var body: some View {
        List {
            Section(footer: Text("Today's session, its heart-rate limits and how ready your body looks, at the same time each morning.")) {
                Toggle("Morning brief", isOn: $on)
                    .onChange(of: on) {
                        if on {
                            Task {
                                let ok = await MorningBrief.enable(coach)
                                await MainActor.run {
                                    if !ok { on = false; note = "Notifications are off for Zone Two: Settings → Notifications → Zone Two." }
                                }
                            }
                        } else {
                            MorningBrief.disable()
                        }
                    }
                if on {
                    DatePicker("Time", selection: $time, displayedComponents: .hourAndMinute)
                        .onChange(of: time) {
                            let c = Calendar.current.dateComponents([.hour, .minute], from: time)
                            UserDefaults.standard.set((c.hour ?? 7) * 60 + (c.minute ?? 0), forKey: MorningBrief.minuteKey)
                            MorningBrief.reschedule(coach)
                        }
                }
                if let n = note { Text(n).font(.footnote).foregroundStyle(Theme.caution) }
            }
            Section(footer: Text("Running workouts that other apps and watches save to Apple Health (Workout, Garmin Connect, Strava, Polar Flow, Coros, Fitbit…) come in by themselves, so load and progress count every run. They do not move the ladder.")) {
                Toggle("Bring in runs from other apps", isOn: $autoImport)
                Button(importing ? "Looking…" : "Look now (last 90 days)") {
                    importing = true
                    Task {
                        let m = await coach.importFromHealth(all: true)
                        await MainActor.run { note = m; importing = false }
                    }
                }
                .disabled(importing)
            }
        }
        .navigationTitle("Notifications & sync")
    }
}
