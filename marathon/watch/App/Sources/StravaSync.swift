// Strava: connect once, then every watch run goes up as an activity with each run and walk block
// as a lap, heart rate, GPS, cadence and power, a heart-led name and description, and a link back.
//
// Strava's OAuth needs an app's client ID and secret. Until Zone Two has a small server to hold the
// secret (needed before launch), the runner registers their own Strava API app (two minutes,
// strava.com/settings/api) and types the ID and secret here; both stay in the Keychain, like the
// tokens. Sign-in runs in an ASWebAuthenticationSession and comes back on zonetwo://localhost.

import AuthenticationServices
import Foundation
import SwiftUI
import CoachCore

@MainActor
final class StravaSync: ObservableObject {
    static let shared = StravaSync()

    static let autoKey = "zonetwo.strava.auto"
    static let idKey = "zonetwo.strava.clientId"
    static let uploadedKey = "zonetwo.strava.uploaded"
    static let athleteKey = "zonetwo.strava.athlete"
    static let callbackScheme = "zonetwo"
    static let redirect = "zonetwo://localhost"

    @Published private(set) var status = "not connected"
    @Published private(set) var busy = false
    /// startedAt → Strava activity id.
    @Published private(set) var uploaded: [String: Int] = (UserDefaults.standard.dictionary(forKey: uploadedKey) as? [String: Int]) ?? [:]

    var clientId: String {
        get { UserDefaults.standard.string(forKey: Self.idKey) ?? "" }
        set { UserDefaults.standard.set(newValue.trimmingCharacters(in: .whitespaces), forKey: Self.idKey) }
    }
    var auto: Bool {
        get { UserDefaults.standard.object(forKey: Self.autoKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: Self.autoKey); objectWillChange.send() }
    }
    var athlete: String? { UserDefaults.standard.string(forKey: Self.athleteKey) }
    var connected: Bool { Keychain.get("strava-refresh") != nil }
    var hasApp: Bool { !clientId.isEmpty && Keychain.get("strava-secret") != nil }

    func setSecret(_ s: String) { Keychain.set("strava-secret", s.trimmingCharacters(in: .whitespacesAndNewlines)) }

    func activityURL(_ s: CompactSession) -> URL? {
        uploaded[s.startedAt].flatMap { URL(string: "https://www.strava.com/activities/\($0)") }
    }

    // MARK: - connect

    var authorizeURL: URL? {
        var c = URLComponents(string: "https://www.strava.com/oauth/authorize")
        c?.queryItems = [.init(name: "client_id", value: clientId), .init(name: "redirect_uri", value: Self.redirect),
                         .init(name: "response_type", value: "code"), .init(name: "approval_prompt", value: "auto"),
                         .init(name: "scope", value: "read,activity:write,activity:read_all")]
        return c?.url
    }

    /// Finish sign-in with the callback URL from the web session.
    func finishConnect(_ callback: URL) async {
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        if let e = items.first(where: { $0.name == "error" })?.value { status = "Strava said: \(e)"; log("connect refused: \(e)"); return }
        guard let code = items.first(where: { $0.name == "code" })?.value else { status = "no code from Strava"; return }
        let scope = items.first(where: { $0.name == "scope" })?.value ?? ""
        guard scope.contains("activity:write") else {
            status = "Allow \"Upload your activities\" so runs can go to Strava."; log("connect without write scope: \(scope)"); return
        }
        await token(["grant_type": "authorization_code", "code": code])
    }

    func disconnect() async {
        if let t = await accessToken() {
            var r = URLRequest(url: URL(string: "https://www.strava.com/oauth/deauthorize")!)
            r.httpMethod = "POST"; r.setValue("Bearer \(t)", forHTTPHeaderField: "Authorization")
            _ = try? await URLSession.shared.data(for: r)
        }
        for k in ["strava-refresh", "strava-access"] { Keychain.set(k, nil) }
        UserDefaults.standard.removeObject(forKey: Self.athleteKey)
        status = "not connected"; log("disconnected")
        objectWillChange.send()
    }

    private func token(_ extra: [String: String]) async {
        guard let secret = Keychain.get("strava-secret") else { status = "add the client secret first"; return }
        var body = extra; body["client_id"] = clientId; body["client_secret"] = secret
        var r = URLRequest(url: URL(string: "https://www.strava.com/oauth/token")!)
        r.httpMethod = "POST"
        r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        r.httpBody = body.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")" }.joined(separator: "&").data(using: .utf8)
        do {
            let (data, resp) = try await URLSession.shared.data(for: r)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            guard code == 200, let j = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let access = j["access_token"] as? String, let refresh = j["refresh_token"] as? String,
                  let exp = j["expires_at"] as? Double else {
                status = "Strava sign-in failed (HTTP \(code))"; log("token HTTP \(code): \(String(data: data.prefix(200), encoding: .utf8) ?? "")")
                if code == 400 || code == 401 { Keychain.set("strava-refresh", nil) }
                return
            }
            Keychain.set("strava-access", "\(access) \(Int(exp))")
            Keychain.set("strava-refresh", refresh)
            if let a = j["athlete"] as? [String: Any] {
                let name = [a["firstname"] as? String, a["lastname"] as? String].compactMap { $0 }.joined(separator: " ")
                if !name.isEmpty { UserDefaults.standard.set(name, forKey: Self.athleteKey) }
            }
            status = "connected"; log(extra["grant_type"] == "refresh_token" ? "token refreshed" : "connected")
            objectWillChange.send()
        } catch {
            status = error.localizedDescription; log("token error: \(error.localizedDescription)")
        }
    }

    /// A token good for at least another minute, refreshed when needed.
    private func accessToken() async -> String? {
        if let saved = Keychain.get("strava-access") {
            let parts = saved.split(separator: " ")
            if parts.count == 2, let exp = Double(parts[1]), exp > Date().timeIntervalSince1970 + 60 { return String(parts[0]) }
        }
        guard let refresh = Keychain.get("strava-refresh") else { return nil }
        await token(["grant_type": "refresh_token", "refresh_token": refresh])
        return Keychain.get("strava-access").map { String($0.split(separator: " ")[0]) }
    }

    // MARK: - upload

    /// Send any watch runs not yet on Strava (newest first, at most `limit`).
    func uploadPending(_ coach: CoachStore, limit: Int = 3) {
        guard auto, connected, !busy, !AppInfo.isDemo else { return }
        let todo = coach.runs.filter { $0.fromWatch && uploaded[$0.startedAt] == nil }.prefix(limit)
        guard !todo.isEmpty else { return }
        Task { for s in todo { await upload(s) } }
    }

    func upload(_ s: CompactSession) async {
        guard !busy else { return }
        busy = true; defer { busy = false }
        guard let token = await accessToken() else { status = "connect Strava first"; return }
        status = "sending to Strava…"
        let boundary = "zonetwo-\(UUID().uuidString)"
        var body = Data()
        func field(_ name: String, _ value: String) {
            body.append("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".data(using: .utf8)!)
        }
        field("data_type", "tcx")
        field("name", StravaExport.name(s))
        field("description", StravaExport.description(s))
        field("external_id", StravaExport.externalId(s))
        field("sport_type", "Run")
        body.append("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(StravaExport.externalId(s)).tcx\"\r\nContent-Type: application/xml\r\n\r\n".data(using: .utf8)!)
        body.append(StravaExport.tcx(s).data(using: .utf8)!)
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)

        var r = URLRequest(url: URL(string: "https://www.strava.com/api/v3/uploads")!)
        r.httpMethod = "POST"
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        r.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        r.httpBody = body
        do {
            let (data, resp) = try await URLSession.shared.data(for: r)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(code), let j = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let id = (j["id"] as? Int) ?? (j["id_str"] as? String).flatMap(Int.init) else {
                status = "Strava upload failed (HTTP \(code))"; log("upload HTTP \(code): \(String(data: data.prefix(300), encoding: .utf8) ?? "")")
                return
            }
            log("upload \(id) accepted for \(s.startedAt)")
            await poll(id, token: token, session: s)
        } catch {
            status = error.localizedDescription; log("upload error: \(error.localizedDescription)")
        }
    }

    /// Strava processes uploads in the background: wait for the activity id (or the reason it failed).
    private func poll(_ id: Int, token: String, session s: CompactSession) async {
        var r = URLRequest(url: URL(string: "https://www.strava.com/api/v3/uploads/\(id)")!)
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        for _ in 0..<15 {
            try? await Task.sleep(for: .seconds(2))
            guard let (data, _) = try? await URLSession.shared.data(for: r),
                  let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            if let a = j["activity_id"] as? Int { mark(s, a); status = "on Strava"; log("activity \(a) for \(s.startedAt)"); return }
            if let e = j["error"] as? String, !e.isEmpty {
                // "… duplicate of <a href='/activities/123'>…" : already there, link it.
                if let a = e.range(of: #"activities/(\d+)"#, options: .regularExpression).flatMap({ Int(e[$0].dropFirst(11)) }) {
                    mark(s, a); status = "already on Strava"; log("duplicate of \(a)"); return
                }
                status = "Strava: \(e)"; log("upload \(id) error: \(e)"); return
            }
        }
        status = "Strava is still processing; it will appear shortly"; log("upload \(id) still processing")
    }

    // MARK: - import (Fitbit, Samsung, Coros, Suunto… runs that reach Strava but not Apple Health)

    /// Runs on Strava from the last `days` that aren't here yet, with their heart rate, pace and route.
    /// Zone Two's own uploads and anything already imported (same start ±10 min) are skipped.
    func importRuns(days: Int = 90, limit: Int = 30) async -> String {
        guard let token = await accessToken() else { return "Connect Strava first." }
        let after = Int(Date().addingTimeInterval(-Double(days) * 86_400).timeIntervalSince1970)
        var r = URLRequest(url: URL(string: "https://www.strava.com/api/v3/athlete/activities?after=\(after)&per_page=100")!)
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        guard let (data, resp) = try? await URLSession.shared.data(for: r), (resp as? HTTPURLResponse)?.statusCode == 200,
              let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            log("import: activity list failed"); return "Strava didn't answer; try again."
        }
        let mine = Set(uploaded.values)
        let existing = Sessions.store.all()
        var added: [CompactSession] = [], devices = Set<String>()
        for a in list.prefix(200) where ((a["sport_type"] as? String) ?? (a["type"] as? String) ?? "").contains("Run") {
            guard added.count < limit, let id = a["id"] as? Int, !mine.contains(id),
                  (a["external_id"] as? String)?.hasPrefix("zonetwo-") != true,
                  let startS = a["start_date"] as? String, let start = ISO8601DateFormatter().date(from: startS),
                  !HealthImport.isDuplicate(start, of: existing + added) else { continue }
            let device = (a["device_name"] as? String) ?? "Strava"
            if let s = await session(id, start: start, elapsed: a["elapsed_time"] as? Double ?? 0,
                                     distance: a["distance"] as? Double, device: device, token: token) {
                _ = try? Sessions.store.save(s); added.append(s); devices.insert(device)
            }
        }
        log("import: \(added.count) runs from \(devices.sorted())")
        return added.isEmpty ? "No new runs on Strava." : "Brought in \(added.count) run\(added.count == 1 ? "" : "s") from Strava (\(devices.sorted().joined(separator: ", ")))."
    }

    /// One activity's streams as a session (the same 5-second grid as Health imports).
    private func session(_ id: Int, start: Date, elapsed: Double, distance: Double?, device: String, token: String) async -> CompactSession? {
        var r = URLRequest(url: URL(string: "https://www.strava.com/api/v3/activities/\(id)/streams?keys=time,heartrate,distance,latlng,velocity_smooth&key_by_type=true")!)
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        guard let (data, _) = try? await URLSession.shared.data(for: r),
              let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let time = (j["time"] as? [String: Any])?["data"] as? [Double], !time.isEmpty else { return nil }
        func series(_ k: String) -> [Any]? { (j[k] as? [String: Any])?["data"] as? [Any] }
        var w = WorkoutSamples(start: start, end: start.addingTimeInterval(max(elapsed, time.last ?? 0)), sourceName: device, totalDistanceM: distance)
        w.via = "Strava"
        let hr = series("heartrate") as? [Double], dist = series("distance") as? [Double]
        let vel = series("velocity_smooth") as? [Double], ll = series("latlng") as? [[Double]]
        for (i, t) in time.enumerated() {
            let at = start.addingTimeInterval(t)
            if let h = hr?[safe: i] { w.hr.append((at, h)) }
            if let v = vel?[safe: i] { w.speed.append((at, v)) }
            if let d = dist, i > 0, let a = d[safe: i - 1], let b = d[safe: i], b >= a {
                w.distance.append((start.addingTimeInterval(time[i - 1]), at, b - a))
            }
            if let p = ll?[safe: i], p.count == 2 { w.route.append((at, p[0], p[1])) }
        }
        return HealthImport.session(w)
    }

    private func mark(_ s: CompactSession, _ activity: Int) {
        uploaded[s.startedAt] = activity
        UserDefaults.standard.set(uploaded, forKey: Self.uploadedKey)
    }

    private func log(_ m: String) { DiagnosticsLog.shared.record("strava", m) }
}

/// Small Keychain helper for this app's secrets.
enum Keychain {
    static func get(_ account: String) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: account,
                                kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    static func set(_ account: String, _ value: String?) {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: account]
        SecItemDelete(base as CFDictionary)
        guard let value, !value.isEmpty else { return }
        var add = base
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }
}

/// More → Strava.
struct StravaView: View {
    @EnvironmentObject var coach: CoachStore
    @ObservedObject var strava = StravaSync.shared
    @Environment(\.webAuthenticationSession) private var webAuth
    @State private var clientId = StravaSync.shared.clientId
    @State private var secret = ""
    @State private var importing = false
    @State private var importMessage: String?

    static let orange = Color(red: 0.988, green: 0.322, blue: 0)   // Strava's own, for their marks only

    var body: some View {
        List {
            Section {
                LabeledContent("Status", value: strava.connected ? "Connected\(strava.athlete.map { " as \($0)" } ?? "")" : strava.status)
                if strava.connected {
                    Toggle("Send every run", isOn: Binding(get: { strava.auto }, set: { strava.auto = $0 }))
                    Button(strava.busy ? "Sending…" : "Send runs not on Strava yet") { strava.uploadPending(coach, limit: 10) }
                        .disabled(strava.busy)
                    Button(importing ? "Bringing in runs…" : "Bring in runs from Strava") {
                        importing = true
                        Task { importMessage = await strava.importRuns(); importing = false; coach.reload() }
                    }
                    .disabled(importing)
                    if let importMessage { Text(importMessage).font(.footnote).foregroundStyle(Theme.muted) }
                    Button("Disconnect", role: .destructive) { Task { await strava.disconnect() } }
                } else {
                    Button {
                        Task { await connect() }
                    } label: {
                        Text("Connect with Strava").font(.headline).foregroundStyle(.white)
                            .frame(maxWidth: .infinity).padding(.vertical, 12)
                            .background(RoundedRectangle(cornerRadius: Theme.Radius.tile, style: .continuous).fill(Self.orange))
                    }
                    .buttonStyle(.plain)
                    .disabled(!strava.hasApp)
                }
            } footer: {
                Text("Each run goes up with every run and walk block as a lap, your heart rate, route, cadence and power, and a note on how much of it you spent in your heart band. Runs from watches that reach Strava but not Apple Health (Fitbit, Samsung, Coros, Suunto…) come in with \u{201C}Bring in runs\u{201D}. If Strava also imports from Apple Health, turn that off in Strava (Settings → Applications) to avoid doubles.")
            }
            if !strava.connected {
                Section {
                    TextField("Client ID", text: $clientId).keyboardType(.numberPad)
                        .onChange(of: clientId) { strava.clientId = clientId }
                    SecureField(strava.hasApp ? "Secret saved — paste to replace" : "Client secret", text: $secret)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button("Save") { strava.clientId = clientId; strava.setSecret(secret); secret = "" }
                        .disabled(secret.isEmpty || clientId.isEmpty)
                } header: { Text("Your Strava API app") } footer: {
                    Text("Once: on strava.com go to Settings → My API Application. Any name and website; Authorization Callback Domain: localhost. Copy the Client ID and Client Secret here. They stay in this iPhone's Keychain.")
                }
            }
        }
        .dawnList()
        .navigationTitle("Strava")
    }

    private func connect() async {
        guard let url = strava.authorizeURL else { return }
        do {
            let cb = try await webAuth.authenticate(using: url, callbackURLScheme: StravaSync.callbackScheme, preferredBrowserSession: .shared)
            await strava.finishConnect(cb)
            strava.uploadPending(coach)
        } catch {
            DiagnosticsLog.shared.record("strava", "sign-in cancelled: \(error.localizedDescription)")
        }
    }
}
