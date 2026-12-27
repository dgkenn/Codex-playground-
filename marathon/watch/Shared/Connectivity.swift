// Watch <-> iPhone, compiled into both apps.
//
//   plan      either side -> the other, as application context (only the latest matters; newest wins)
//   sessions  watch -> iPhone, as file transfers (queued by the system, delivered when the phone is
//             reachable, survive both apps being closed)
//
// Every step is written to the DiagnosticsLog: this is device-only behaviour the simulator cannot show.

import Foundation
import WatchConnectivity
import CoachCore

/// The plan on this device, with the time it was set (so the newer of the two devices' plans wins).
enum PlanStore {
    private static let key = "pacecoach.plan.v2"
    private static let atKey = "pacecoach.plan.v2.at"

    static func load() -> RunPlan {
        guard let data = UserDefaults.standard.data(forKey: key),
              let plan = try? JSONDecoder().decode(RunPlan.self, from: data) else { return .standard }
        return plan.clamped()
    }

    static var savedAt: Double { UserDefaults.standard.double(forKey: atKey) }

    static func save(_ plan: RunPlan, at: Double = Date().timeIntervalSince1970) {
        guard let data = try? JSONEncoder().encode(plan.clamped()) else { return }
        UserDefaults.standard.set(data, forKey: key)
        UserDefaults.standard.set(at, forKey: atKey)
    }
}

/// Finished runs on this device (CoachCore.SessionStore in Application Support/sessions).
enum Sessions {
    static let store: SessionStore = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return SessionStore(directory: base.appendingPathComponent("sessions", isDirectory: true))
    }()
}

final class Connectivity: NSObject, ObservableObject, WCSessionDelegate {
    static let shared = Connectivity()

    @Published private(set) var plan: RunPlan = PlanStore.load()
    @Published private(set) var sessionsChanged = 0
    @Published private(set) var status = "not started"

    func activate() {
        guard WCSession.isSupported() else { status = "not supported"; return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    /// Set the plan here and send it to the other device.
    func setPlan(_ newPlan: RunPlan) {
        let p = newPlan.clamped()
        let at = Date().timeIntervalSince1970
        PlanStore.save(p, at: at)
        plan = p
        DiagnosticsLog.shared.record("plan", "set \(p.summary)")
        sendPlan(p, at: at)
    }

    private func sendPlan(_ p: RunPlan, at: Double) {
        guard WCSession.isSupported(), WCSession.default.activationState == .activated,
              let data = try? JSONEncoder().encode(p) else { return }
        do {
            try WCSession.default.updateApplicationContext(["plan": data, "at": at])
            DiagnosticsLog.shared.record("sync", "plan sent")
        } catch {
            DiagnosticsLog.shared.record("sync", "plan not sent: \(error.localizedDescription)")
        }
    }

    /// Watch: queue a finished run for the iPhone.
    func sendSession(at url: URL) {
        guard WCSession.isSupported(), WCSession.default.activationState == .activated else {
            DiagnosticsLog.shared.record("sync", "session not sent (not activated): \(url.lastPathComponent)")
            return
        }
        WCSession.default.transferFile(url, metadata: ["kind": "session"])
        DiagnosticsLog.shared.record("sync", "session queued: \(url.lastPathComponent)")
    }

    /// Watch: send the diagnostics log to the iPhone (it syncs it for Claude).
    func sendLog() {
        guard WCSession.isSupported(), WCSession.default.activationState == .activated else { return }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("watch-diagnostics.log")
        let text = DiagnosticsLog.shared.export(header: "Zone Two watch \(AppInfo.versionString)")
        guard (try? text.write(to: url, atomically: true, encoding: .utf8)) != nil else { return }
        WCSession.default.transferFile(url, metadata: ["kind": "log"])
    }

    @Published private(set) var logsChanged = 0

    /// Watch: send every stored run again (the iPhone ignores nothing; saving twice overwrites).
    func resendAll() {
        for s in Sessions.store.all() { sendSession(at: Sessions.store.url(for: s)) }
    }

    /// Watch → iPhone during a run: the state for the lock-screen Live Activity. Only while the
    /// phone is reachable; a missed one is harmless, the next comes in seconds.
    func sendLive(_ m: [String: Any]) {
        guard WCSession.default.activationState == .activated, WCSession.default.isReachable else { return }
        WCSession.default.sendMessage(m, replyHandler: nil, errorHandler: nil)
    }

    /// The iPhone is along: in range, with its app woken by our messages.
    var phoneReachable: Bool { WCSession.isSupported() && WCSession.default.activationState == .activated && WCSession.default.isReachable }

    /// Watch: have the iPhone say a cue, if that is where the headphones are. False: say it here.
    func askPhoneToSay(_ text: String, chime: Chime, urgent: Bool, _ answer: @escaping (Bool) -> Void) {
        WCSession.default.sendMessage(["kind": "say", "text": text, "chime": chime.rawValue, "urgent": urgent],
                                      replyHandler: { answer($0["spoke"] as? Bool ?? false) }, errorHandler: { _ in answer(false) })
    }

    /// iPhone: ask the watch for something mid-run (trail, pause, resume, skip).
    func askWatch(_ what: String) {
        guard WCSession.isSupported(), WCSession.default.activationState == .activated, WCSession.default.isReachable else { return }
        WCSession.default.sendMessage(["kind": "ask", "what": what], replyHandler: nil) { e in
            DiagnosticsLog.shared.record("live", "asking the watch (\(what)): \(e.localizedDescription)")
        }
    }

    #if os(iOS)
    /// In the first moments after launch the link is not up yet: assume a watch, Start finds out.
    private var linkUp: Bool { WCSession.isSupported() && WCSession.default.activationState == .activated }
    var watchPaired: Bool { WCSession.isSupported() && (!linkUp || WCSession.default.isPaired) }
    var watchAppInstalled: Bool { watchPaired && (!linkUp || WCSession.default.isWatchAppInstalled) }

    func sessionWatchStateDidChange(_ session: WCSession) {
        DiagnosticsLog.shared.record("sync", "watch paired=\(session.isPaired) app=\(session.isWatchAppInstalled)")
        DispatchQueue.main.async { self.objectWillChange.send() }
    }
    #endif

    func sessionReachabilityDidChange(_ session: WCSession) {
        let r = session.isReachable
        DispatchQueue.main.async {
            #if os(watchOS)
            if WorkoutManager.shared.running {
                DiagnosticsLog.shared.record("live", r ? "iPhone in range" : "iPhone out of range; carrying on alone")
                if r { WorkoutManager.shared.sendTrail() }
            }
            #endif
            self.objectWillChange.send()
        }
    }

    func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        let kind = message["kind"] as? String
        DispatchQueue.main.async {
            #if os(iOS)
            switch kind {
            case "live", "live-end": LiveRun.receive(message, miles: CoachStore.shared.miles)
            case "live-trail": if let d = message["trail"] as? Data { RunCompanion.shared.trail(d) }
            default: break
            }
            #else
            if kind == "ask", let what = message["what"] as? String { WorkoutManager.shared.phoneAsked(what) }
            #endif
        }
    }

    func session(_ session: WCSession, didReceiveMessage message: [String: Any], replyHandler: @escaping ([String: Any]) -> Void) {
        #if os(iOS)
        guard message["kind"] as? String == "say", let text = message["text"] as? String else { replyHandler([:]); return }
        DispatchQueue.main.async {
            guard RunDevices.phoneSpeaks(headphones: Voice.hasHeadphones, speakerWanted: RunCompanion.shared.phoneSpeaker) else {
                replyHandler(["spoke": false]); return
            }
            let chime = (message["chime"] as? String).flatMap(Chime.init(rawValue:)), urgent = message["urgent"] as? Bool ?? true
            if !urgent, Voice.shared.busy {
                // It waits for the line being said; answer now, or the watch would say it as well.
                Voice.shared.say(text, chime: chime, urgent: false, force: true)
                replyHandler(["spoke": true])
            } else {
                Voice.shared.say(text, chime: chime, urgent: urgent, force: true) { ok in replyHandler(["spoke": ok]) }
            }
        }
        #else
        replyHandler([:])
        #endif
    }

    // MARK: - WCSessionDelegate

    func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
        let text = error.map { "error: \($0.localizedDescription)" } ?? "state \(state.rawValue)"
        DiagnosticsLog.shared.record("sync", "activated, \(text)")
        DispatchQueue.main.async {
            self.status = state == .activated ? "connected" : text
            // Our plan may be newer than the last one the other side heard.
            if state == .activated { self.sendPlan(self.plan, at: PlanStore.savedAt) }
        }
        let ctx = session.receivedApplicationContext
        if !ctx.isEmpty { receivePlan(ctx) }
    }

    func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        receivePlan(applicationContext)
    }

    private func receivePlan(_ ctx: [String: Any]) {
        guard let data = ctx["plan"] as? Data, let p = try? JSONDecoder().decode(RunPlan.self, from: data) else { return }
        let at = ctx["at"] as? Double ?? 0
        DispatchQueue.main.async {
            guard at > PlanStore.savedAt else { return }
            PlanStore.save(p, at: at)
            self.plan = p.clamped()
            DiagnosticsLog.shared.record("sync", "plan received: \(p.summary)")
        }
    }

    func session(_ session: WCSession, didReceive file: WCSessionFile) {
        // The file is deleted when this returns: read it now.
        #if os(iOS)
        if file.metadata?["kind"] as? String == "log" {
            let dest = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("watch-diagnostics.log")
            try? FileManager.default.removeItem(at: dest)
            try? FileManager.default.copyItem(at: file.fileURL, to: dest)
            DiagnosticsLog.shared.record("sync", "watch log received")
            DispatchQueue.main.async { self.logsChanged += 1 }
            return
        }
        #endif
        do {
            let data = try Data(contentsOf: file.fileURL)
            let url = try Sessions.store.saveRaw(data)
            DiagnosticsLog.shared.record("sync", "session received: \(url.lastPathComponent)")
            DispatchQueue.main.async { self.sessionsChanged += 1 }
        } catch {
            DiagnosticsLog.shared.record("sync", "session file rejected: \(error.localizedDescription)")
        }
    }

    func session(_ session: WCSession, didFinish fileTransfer: WCSessionFileTransfer, error: Error?) {
        let name = fileTransfer.file.fileURL.lastPathComponent
        DiagnosticsLog.shared.record("sync", error.map { "transfer failed \(name): \($0.localizedDescription)" }
                                              ?? "transfer done \(name)")
    }

    #if os(iOS)
    func sessionDidBecomeInactive(_ session: WCSession) {
        DiagnosticsLog.shared.record("sync", "inactive")
    }

    func sessionDidDeactivate(_ session: WCSession) {
        // A different watch was paired: reactivate for it.
        DiagnosticsLog.shared.record("sync", "deactivated; reactivating")
        WCSession.default.activate()
    }
    #endif
}
