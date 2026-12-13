// The same plan on a Garmin: Garmin's Connect IQ Mobile SDK sends the plan the Apple Watch gets
// straight to the Zone Two Garmin app (marathon/garmin), whenever it changes. The runner picks their
// watch once in Garmin Connect (it hands the device list back through the zonetwo-ciq URL scheme);
// after that the phone talks to the watch over Bluetooth on its own.

import ConnectIQ
import Foundation
import CoachCore

@MainActor
final class GarminLink: NSObject, ObservableObject, IQUIOverrideDelegate, IQDeviceEventDelegate {
    static let shared = GarminLink()
    static let scheme = "zonetwo-ciq"
    /// The Garmin app's id (marathon/garmin/manifest.xml).
    static let appId = UUID(uuidString: "5f0d2b7a-9c4e-4e1b-8a6d-3c2b1a0f9e8d")!
    private static let devicesKey = "zonetwo.garmin.devices"

    struct Stored: Codable, Equatable { let id: String; let model: String; let name: String }

    @Published private(set) var devices: [Stored] = (UserDefaults.standard.data(forKey: devicesKey)).flatMap { try? JSONDecoder().decode([Stored].self, from: $0) } ?? []
    @Published private(set) var status = "not linked"
    private var started = false
    private var pending: RunPlan?

    private var iq: ConnectIQ { ConnectIQ.sharedInstance() }

    func setUp() {
        guard !started, !AppInfo.isDemo else { return }
        started = true
        iq.initialize(withUrlScheme: Self.scheme, uiOverrideDelegate: self)
        for d in iqDevices { iq.register(forDeviceEvents: d, delegate: self) }
        if !devices.isEmpty { status = "linked to \(devices.map(\.name).joined(separator: ", "))" }
    }

    /// Opens Garmin Connect to choose the watch; it comes back through `handle`.
    func chooseWatch() {
        setUp()
        _ = iq.perform(NSSelectorFromString("showConnectIQDeviceSelection"))
    }

    func handle(_ url: URL) -> Bool {
        guard url.scheme == Self.scheme else { return false }
        let list = iq.perform(NSSelectorFromString("parseDeviceSelectionResponseFromURL:"), with: url)?.takeUnretainedValue() as? [IQDevice] ?? []
        devices = list.map { Stored(id: $0.uuid.uuidString, model: $0.modelName ?? "", name: $0.friendlyName ?? $0.modelName ?? "Garmin") }
        if let d = try? JSONEncoder().encode(devices) { UserDefaults.standard.set(d, forKey: Self.devicesKey) }
        for d in iqDevices { iq.register(forDeviceEvents: d, delegate: self) }
        status = devices.isEmpty ? "no watch chosen" : "linked to \(devices.map(\.name).joined(separator: ", "))"
        DiagnosticsLog.shared.record("garmin", "devices: \(devices.map(\.model))")
        send(CoachStore.shared.outgoingPlan)
        return true
    }

    private var iqDevices: [IQDevice] {
        devices.compactMap { s in UUID(uuidString: s.id).map { IQDevice(id: $0, modelName: s.model, friendlyName: s.name) } }
    }

    /// Send the plan to every linked watch (or as soon as one connects).
    func send(_ p: RunPlan) {
        guard started, !devices.isEmpty else { return }
        pending = p
        var msg: [String: Any] = ["ceilingBpm": Int(p.ceilingBpm), "floorBpm": Int(p.floorBpm), "runMin": p.runMin,
                                  "reps": p.reps, "walkMin": p.walkMin, "warmupMin": Int(p.warmupMin), "lagS": 10]
        if let f = p.fuelEveryMin { msg["fuelEveryMin"] = f; msg["fuelStartMin"] = p.fuelStartMin ?? 40 }
        for d in iqDevices where iq.getDeviceStatus(d) == .connected {
            let app = IQApp(uuid: Self.appId, storeUuid: Self.appId, device: d)
            iq.sendMessage(msg, to: app, progress: { _, _ in }) { result in
                Task { @MainActor in
                    self.status = result == .success ? "plan sent to \(d.friendlyName ?? "your Garmin")" : "couldn't reach the watch (\(result.rawValue)); it retries when connected"
                    if result == .success { self.pending = nil }
                    DiagnosticsLog.shared.record("garmin", "plan send \(result.rawValue)")
                }
            }
        }
    }

    nonisolated func needsToInstallConnectMobile() {
        Task { @MainActor in
            self.status = "Garmin Connect is needed to choose your watch"
            ConnectIQ.sharedInstance().showAppStoreForConnectMobile()
        }
    }

    nonisolated func deviceStatusChanged(_ device: IQDevice, status: IQDeviceStatus) {
        Task { @MainActor in
            if status == .connected, let p = self.pending { self.send(p) }
        }
    }
}
