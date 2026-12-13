// The More tab: profile and limits, niggles, readiness history, backup, import from the web app,
// diagnostics.

import SwiftUI
import UniformTypeIdentifiers
import UIKit
import CoachCore

struct MoreView: View {
    @EnvironmentObject var coach: CoachStore
    /// `--screen=limits` (CI screenshots) opens Heart-rate limits.
    @State private var showLimits = ProcessInfo.processInfo.arguments.contains("--screen=limits")

    var body: some View {
        List {
            Section {
                NavigationLink { PromiseView() } label: { Label("Our promise: your data, free forever", systemImage: "lock.open") }
                NavigationLink { ShareCoachView() } label: { Label("Share with coach, club or family", systemImage: "person.2") }
            }
            Section {
                NavigationLink { HeartLimitsView() } label: { Label("Heart-rate limits", systemImage: "heart.circle") }
                NavigationLink { ProfileView() } label: { Label("Profile", systemImage: "person.crop.circle") }
                NavigationLink { NigglesView() } label: { Label("Niggles", systemImage: "bandage") }
                NavigationLink { FuelSettingsView() } label: { Label("Fuelling", systemImage: "takeoutbag.and.cup.and.straw") }
                NavigationLink { ShoesView() } label: { Label("Shoes", systemImage: "shoe.2") }
                NavigationLink { ReadinessHistoryView() } label: { Label("Morning readiness", systemImage: "bed.double") }
            }
            Section {
                NavigationLink { MorningBriefSettings() } label: { Label("Morning brief and runs from other apps", systemImage: "bell.badge") }
                NavigationLink { BackupView() } label: { Label("Backup, restore and import", systemImage: "externaldrive") }
                NavigationLink { DataSyncView() } label: { Label("Sync for Claude", systemImage: "arrow.triangle.2.circlepath.icloud") }
                NavigationLink { StravaView() } label: { Label("Strava", systemImage: "arrow.up.forward.app") }
                NavigationLink { GarminView() } label: { Label("Garmin", systemImage: "applewatch.side.right") }
                ShareLink(item: AllRunsExport.file(coach.runs)) { Label("Export all runs (CSV)", systemImage: "tablecells") }
                NavigationLink { DiagnosticsView() } label: { Label("Diagnostics", systemImage: "stethoscope") }
            }
            Section {
                Toggle("Distances in miles", isOn: Binding(get: { coach.miles }, set: {
                    UserDefaults.standard.set($0, forKey: CoachStore.milesKey); coach.objectWillChange.send()
                }))
            }
            Section {
                LabeledContent("Version", value: AppInfo.versionString)
            }
        }
        .dawnList()
        .navigationTitle("More")
        .navigationDestination(isPresented: $showLimits) { HeartLimitsView() }
    }
}

struct ProfileView: View {
    @EnvironmentObject var coach: CoachStore
    @State private var p = CoachProfile()
    @State private var loaded = false

    var body: some View {
        Form {
            Section(footer: Text("Maximum heart rate from age: \(Int(p.hrMax)). " + Self.restingNote(p))) {
                Stepper("Age \(Int(p.age))", value: $p.age, in: 14...90)
                Stepper("Resting HR \(Int(p.restingHr))", value: $p.restingHr, in: 35...100)
            }
            Section {
                NavigationLink { HeartLimitsView() } label: {
                    LabeledContent("Ceiling and floor", value: "\(Int(coach.outgoingPlan.ceilingBpm)) / \(Int(coach.outgoingPlan.floorBpm))" + (p.limitsAuto ? " · automatic" : ""))
                }
            } footer: { Text("Personal, from your age, sex, resting heart rate, running and talk tests.") }
            Section {
                Stepper("Warm-up walk \(RunPlan.minutesText(p.warmupMin)) min", value: $p.warmupMin, in: 0...15)
            }
            Section {
                Button("Save") { coach.setProfile(p) }
                    .disabled(p == coach.book.state.profile)
            }
        }
        .navigationTitle("Profile")
        .onAppear {
            guard !loaded else { return }
            p = coach.book.state.profile
            if let r = coach.book.state.nights.last(where: { $0.restingHr != nil })?.restingHr { p.restingHr = r.rounded() }
            loaded = true
        }
    }
}

struct NigglesView: View {
    @EnvironmentObject var coach: CoachStore
    @State private var add = false

    var body: some View {
        let trends = Niggles.trend(coach.book.state.pain, asOf: CoachBook.day(Date()))
        List {
            if !trends.isEmpty {
                Section("Last 14 days") {
                    ForEach(trends, id: \.site) { t in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(t.site.capitalized).font(.headline)
                                Spacer()
                                Text(verdictText(t.verdict)).font(.caption.bold()).foregroundStyle(verdictColor(t.verdict))
                            }
                            Text(t.message).font(.footnote)
                        }
                    }
                }
            }
            Section("Log") {
                if coach.book.state.pain.isEmpty { Text("Nothing logged.").foregroundStyle(Theme.muted) }
                ForEach(coach.book.state.pain.reversed(), id: \.id) { e in
                    HStack {
                        Text(e.day).monospacedDigit().foregroundStyle(Theme.muted)
                        Text(e.site)
                        Spacer()
                        Text("\(e.level)/10\(e.focal ? " · focal" : "")")
                    }
                    .font(.subheadline)
                    .swipeActions { Button("Delete", role: .destructive) { coach.deletePain(e) } }
                }
            }
        }
        .navigationTitle("Niggles")
        .toolbar { Button { add = true } label: { Image(systemName: "plus") } }
        .sheet(isPresented: $add) { NiggleSheet().environmentObject(coach) }
    }

    private func verdictText(_ v: PainVerdict) -> String {
        switch v {
        case .urgent: return "STOP"
        case .stopAndAssess: return "STOP"
        case .holdVolume: return "HOLD"
        case .watch: return "WATCH"
        }
    }

    private func verdictColor(_ v: PainVerdict) -> Color {
        v == .watch ? Theme.muted : v == .holdVolume ? Theme.caution : Theme.bad
    }
}

struct ReadinessHistoryView: View {
    @EnvironmentObject var coach: CoachStore

    var body: some View {
        List {
            Section(footer: Text("From the watch overnight (HRV is SDNN, the watch's measure) and your check-ins. A baseline needs 14 nights with HRV; the band compares the last 7 nights with the last 60.")) {
                Text(coach.healthStatus).font(.footnote)
            }
            ForEach(coach.book.state.nights.reversed(), id: \.day) { n in
                VStack(alignment: .leading, spacing: 2) {
                    Text(n.day).font(.subheadline.bold())
                    Text([n.hrvMs.map { "HRV \(Int($0)) ms" }, n.restingHr.map { "resting \(Int($0))" },
                          n.sleepMin.map { String(format: "sleep %.1f h", $0 / 60) },
                          n.soreness.map { "sore \($0)" }, n.fatigue.map { "tired \($0)" }, n.stress.map { "stress \($0)" },
                          n.illness ? "ill" : nil].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(Theme.muted)
                }
            }
        }
        .navigationTitle("Readiness")
        .refreshable { await coach.refreshHealth() }
    }
}

extension ProfileView {
    static func restingNote(_ p: CoachProfile) -> String {
        guard let at = p.restingFromHealthAt else {
            return "Resting heart rate is taken from Health every two weeks (the median of 14 mornings) once the watch has a week of readings."
        }
        let next = at.addingTimeInterval(Double(CoachProfile.restingRefreshDays) * 86_400)
        return "Resting heart rate from Health on \(at.formatted(date: .abbreviated, time: .omitted)) (median of 14 mornings); next update \(next.formatted(date: .abbreviated, time: .omitted))."
    }
}

struct BackupView: View {
    @EnvironmentObject var coach: CoachStore
    @State private var importing = false
    @State private var message: String?
    @State private var file: URL?
    @State private var restoreTarget: URL?

    static func label(_ url: URL) -> String {
        let n = url.deletingPathExtension().lastPathComponent.replacingOccurrences(of: "pacecoach-backup-", with: "")
        let parts = n.split(separator: "-")
        guard parts.count >= 3 else { return n }
        let day = parts.prefix(3).joined(separator: "-")
        var text = DateParse.day(day).map { $0.formatted(date: .abbreviated, time: .omitted) } ?? day
        if n.hasSuffix("before-import") { text += " · before an import" }
        return text
    }

    static func detail(_ url: URL) -> String {
        let v = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        let when = v?.contentModificationDate?.formatted(date: .omitted, time: .shortened) ?? ""
        let size = ByteCountFormatter.string(fromByteCount: Int64(v?.fileSize ?? 0), countStyle: .file)
        return [when, size].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    var body: some View {
        List {
            Section(footer: Text("One file with everything: the ladder, limits, talk tests, niggles, readiness and every run. Keep one in Files or iCloud.")) {
                if let f = file {
                    ShareLink(item: f) { Label("Save backup…", systemImage: "square.and.arrow.up") }
                } else {
                    Button { file = writeBackup() } label: { Label("Make a backup", systemImage: "doc.badge.plus") }
                }
            }
            Section(footer: Text("Accepts this app's backup, the web app's backup (Save backup in Bluefy: its runs, step, niggles and talk tests come across), the web app's export of all sessions, or a single session from Copy session. Runs already here are refreshed, not doubled.")) {
                Button { importing = true } label: { Label("Restore or import a file…", systemImage: "square.and.arrow.down") }
                Button {
                    if let s = UIPasteboard.general.string { message = coach.importData(Data(s.utf8)) }
                    else { message = "The clipboard is empty." }
                } label: { Label("Import from the clipboard", systemImage: "doc.on.clipboard") }
            }
            if let m = message { Section { Text(m) } }
            Section(header: Text("Automatic backups"),
                    footer: Text("Saved on this iPhone every day the app is used, after each run and before every import, newest 20 kept. Also in the Files app: On My iPhone → Zone Two → Backups.")) {
                if coach.backups.isEmpty { Text("None yet: the first is made when there is a run to keep.").foregroundStyle(Theme.muted) }
                ForEach(coach.backups, id: \.self) { url in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(Self.label(url)).font(.subheadline)
                            Text(Self.detail(url)).font(.caption).foregroundStyle(Theme.muted)
                        }
                        Spacer()
                        ShareLink(item: url) { Image(systemName: "square.and.arrow.up") }.buttonStyle(.borderless)
                        Button("Restore") { restoreTarget = url }.buttonStyle(.borderless)
                    }
                }
            }
        }
        .onAppear { coach.listBackups() }
        .confirmationDialog("Restore this backup?", isPresented: Binding(get: { restoreTarget != nil }, set: { if !$0 { restoreTarget = nil } }),
                            titleVisibility: .visible) {
            Button("Restore") { if let u = restoreTarget { message = coach.restore(from: u) }; restoreTarget = nil }
        } message: {
            Text("The ladder, limits and history go back to this backup; runs in it are put back. What is here now is backed up first.")
        }
        .navigationTitle("Backup")
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json, .plainText, .data]) { result in
            switch result {
            case .success(let url):
                let ok = url.startAccessingSecurityScopedResource()
                defer { if ok { url.stopAccessingSecurityScopedResource() } }
                if let d = try? Data(contentsOf: url) { message = coach.importData(d) } else { message = "Could not read that file." }
            case .failure(let e):
                message = e.localizedDescription
            }
        }
    }

    private func writeBackup() -> URL? {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(PaceCoachBackup.fileName())
        do { try coach.backupData().write(to: url, options: .atomic); return url } catch {
            message = "Could not write the backup: \(error.localizedDescription)"
            return nil
        }
    }
}
