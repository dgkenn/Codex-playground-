// Sync for Claude: every run, the coach's state and both diagnostics logs go to the athlete's
// PRIVATE GitHub repository (DataExport's layout), so a Claude Code session can audit runs and debug
// the apps without anything being pasted. Only changed files are uploaded (git blob ids compared).
// The token is a fine-grained one limited to that repository's contents, kept in the Keychain.

import Foundation
import Security
import SwiftUI
import CoachCore

final class DataSync: ObservableObject {
    static let shared = DataSync()

    static let repoKey = "zonetwo.sync.repo"
    static let onKey = "zonetwo.sync.on"
    static let lastKey = "zonetwo.sync.last"
    private static let keychainAccount = "github-token"

    @Published private(set) var status = "not set up"
    @Published private(set) var busy = false

    var repo: String {
        get { UserDefaults.standard.string(forKey: Self.repoKey) ?? "dgkenn/zone-two-data" }
        set { UserDefaults.standard.set(newValue, forKey: Self.repoKey) }
    }
    var on: Bool {
        get { UserDefaults.standard.object(forKey: Self.onKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: Self.onKey) }
    }
    var lastSync: Date? { UserDefaults.standard.object(forKey: Self.lastKey) as? Date }
    var hasToken: Bool { token != nil }

    static var watchLogURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("watch-diagnostics.log")
    }

    // MARK: - token (Keychain)

    var token: String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: Self.keychainAccount,
                                kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    func setToken(_ t: String?) {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: Self.keychainAccount]
        SecItemDelete(base as CFDictionary)
        if let t, !t.isEmpty {
            var add = base
            add[kSecValueData as String] = Data(t.trimmingCharacters(in: .whitespacesAndNewlines).utf8)
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            SecItemAdd(add as CFDictionary, nil)
        }
        DiagnosticsLog.shared.record("sync-claude", t == nil ? "token removed" : "token saved")
        objectWillChange.send()
    }

    // MARK: - sync

    /// Upload what changed. `force` ignores the half-hour throttle.
    func sync(_ coach: CoachStore, force: Bool = false) {
        guard on, !AppInfo.isDemo, let token, !busy else { return }
        if !force, let l = lastSync, Date().timeIntervalSince(l) < 1800 { return }
        let files = DataExport.files(runs: coach.runs, book: coach.book.state, plan: coach.plan,
                                     phoneLog: DiagnosticsLog.shared.export(header: "Zone Two iPhone \(AppInfo.versionString)"),
                                     watchLog: try? String(contentsOf: Self.watchLogURL, encoding: .utf8),
                                     app: ["version": AppInfo.versionString, "units_miles": "\(coach.miles)",
                                           "out_and_back_watch_default": "see watch.log",
                                           "health_status": coach.healthStatus])
        busy = true
        status = "syncing…"
        Task {
            let result = await Self.upload(files, repo: repo, token: token)
            await MainActor.run {
                busy = false
                status = result
                if result.hasPrefix("synced") { UserDefaults.standard.set(Date(), forKey: Self.lastKey) }
                DiagnosticsLog.shared.record("sync-claude", result)
            }
        }
    }

    private static func request(_ path: String, token: String, method: String = "GET", body: Data? = nil) -> URLRequest {
        var r = URLRequest(url: URL(string: "https://api.github.com" + path)!)
        r.httpMethod = method
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        r.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        r.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        r.httpBody = body
        if body != nil { r.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        return r
    }

    static func upload(_ files: [ExportFile], repo: String, token: String) async -> String {
        // What is there now: path → blob id.
        var existing: [String: String] = [:]
        var branch = "main"
        do {
            let (meta, mr) = try await URLSession.shared.data(for: request("/repos/\(repo)", token: token))
            guard (mr as? HTTPURLResponse)?.statusCode == 200 else {
                return "can't reach \(repo) (\((mr as? HTTPURLResponse)?.statusCode ?? 0)): check the token's access"
            }
            if let j = try? JSONSerialization.jsonObject(with: meta) as? [String: Any], let b = j["default_branch"] as? String { branch = b }
            let (data, resp) = try await URLSession.shared.data(for: request("/repos/\(repo)/git/trees/\(branch)?recursive=1", token: token))
            if (resp as? HTTPURLResponse)?.statusCode == 200,
               let j = try JSONSerialization.jsonObject(with: data) as? [String: Any], let tree = j["tree"] as? [[String: Any]] {
                for e in tree { if let p = e["path"] as? String, let s = e["sha"] as? String { existing[p] = s } }
            }
        } catch {
            return "offline: \(error.localizedDescription)"
        }
        var sent = 0, failed = 0
        var lastError = ""
        for f in files where existing[f.path] != DataExport.gitBlobSha(f.data) {
            var body: [String: Any] = ["message": "Zone Two: \(f.path)", "content": f.data.base64EncodedString(), "branch": branch]
            if let sha = existing[f.path] { body["sha"] = sha }
            guard let json = try? JSONSerialization.data(withJSONObject: body) else { continue }
            do {
                let (_, resp) = try await URLSession.shared.data(for: request("/repos/\(repo)/contents/\(f.path)", token: token, method: "PUT", body: json))
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                if code == 200 || code == 201 { sent += 1 } else { failed += 1; lastError = "\(f.path): HTTP \(code)" }
            } catch {
                failed += 1; lastError = error.localizedDescription
            }
        }
        return failed == 0 ? "synced: \(sent) file\(sent == 1 ? "" : "s") updated" : "synced \(sent), \(failed) failed (\(lastError))"
    }
}

struct DataSyncView: View {
    @EnvironmentObject var coach: CoachStore
    @ObservedObject var sync = DataSync.shared
    @State private var tokenText = ""
    @State private var repo = DataSync.shared.repo
    @State private var on = DataSync.shared.on

    var body: some View {
        List {
            Section {
                Toggle("Sync for Claude", isOn: $on).onChange(of: on) { sync.on = on }
                LabeledContent("Status", value: sync.status)
                if let l = sync.lastSync { LabeledContent("Last sync", value: l.formatted(date: .abbreviated, time: .shortened)) }
                Button(sync.busy ? "Syncing…" : "Sync now") { sync.sync(coach, force: true) }
                    .disabled(sync.busy || !sync.hasToken)
            } footer: {
                Text("After every run (and when you open the app) your runs, the coach's state, and the iPhone and watch diagnostics go to your private GitHub repository. Then you can ask Claude about any run, or a bug, without pasting anything.")
            }
            Section {
                TextField("owner/repository", text: $repo).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .onSubmit { sync.repo = repo }
                SecureField(sync.hasToken ? "Token saved — paste to replace" : "Paste the GitHub token", text: $tokenText)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("Save token") { sync.repo = repo; sync.setToken(tokenText); tokenText = ""; sync.sync(coach, force: true) }
                    .disabled(tokenText.isEmpty)
                if sync.hasToken { Button("Remove token", role: .destructive) { sync.setToken(nil) } }
            } header: { Text("Where") } footer: {
                Text("Make the token on github.com: Settings → Developer settings → Fine-grained tokens → Generate. Repository access: only \(repo). Permissions: Contents, read and write. Nothing else. It stays in this iPhone's Keychain.")
            }
        }
        .dawnList()
        .navigationTitle("Sync for Claude")
    }
}
