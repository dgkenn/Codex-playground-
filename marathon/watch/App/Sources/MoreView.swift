// The More tab: profile and limits, niggles, readiness history, backup, import from the web app,
// diagnostics.

import SwiftUI
import UniformTypeIdentifiers
import UIKit
import CoachCore

struct MoreView: View {
    @EnvironmentObject var coach: CoachStore

    var body: some View {
        List {
            Section {
                NavigationLink { ProfileView() } label: { Label("Profile and heart-rate limits", systemImage: "person.crop.circle") }
                NavigationLink { NigglesView() } label: { Label("Niggles", systemImage: "bandage") }
                NavigationLink { ReadinessHistoryView() } label: { Label("Morning readiness", systemImage: "bed.double") }
            }
            Section {
                NavigationLink { BackupView() } label: { Label("Backup, restore and import", systemImage: "externaldrive") }
                NavigationLink { DiagnosticsView() } label: { Label("Diagnostics", systemImage: "stethoscope") }
            }
            Section {
                LabeledContent("Version", value: AppInfo.versionString)
            }
        }
        .navigationTitle("More")
    }
}

struct ProfileView: View {
    @EnvironmentObject var coach: CoachStore
    @State private var p = CoachProfile()
    @State private var loaded = false

    var body: some View {
        Form {
            Section(footer: Text("Maximum heart rate from age (Tanaka): \(Int(p.hrMax)). Resting heart rate fills in from the watch's overnight readings.")) {
                Stepper("Age \(Int(p.age))", value: $p.age, in: 14...90)
                Stepper("Resting HR \(Int(p.restingHr))", value: $p.restingHr, in: 35...100)
            }
            Section(footer: Text("Run blocks end at the ceiling. Your talk-test answers move it: \"no\" takes 5 off, \"easily\" adds 3, never more than 5 above what you set here. Now in force: \(Int(coach.book.ceilingBpm)).")) {
                Stepper("Run ceiling \(Int(p.ceilingBaseBpm))", value: $p.ceilingBaseBpm, in: 120...195)
            }
            Section(footer: Text("Walks end when heart rate is back here, or has levelled just above it. The web app's formula gives \(Int(p.suggestedFloorBpm)) for your age.")) {
                Stepper("Walk floor \(Int(p.floorBpm))", value: $p.floorBpm, in: 90...170)
                Button("Use \(Int(p.suggestedFloorBpm))") { p.floorBpm = p.suggestedFloorBpm }
                    .disabled(p.floorBpm == p.suggestedFloorBpm)
            }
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
                if coach.book.state.pain.isEmpty { Text("Nothing logged.").foregroundStyle(.secondary) }
                ForEach(coach.book.state.pain.reversed(), id: \.id) { e in
                    HStack {
                        Text(e.day).monospacedDigit().foregroundStyle(.secondary)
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
        v == .watch ? .secondary : v == .holdVolume ? .orange : .red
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
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("Readiness")
        .refreshable { await coach.refreshHealth() }
    }
}

struct BackupView: View {
    @EnvironmentObject var coach: CoachStore
    @State private var importing = false
    @State private var message: String?
    @State private var file: URL?

    var body: some View {
        List {
            Section(footer: Text("One file with everything: the ladder, limits, talk tests, niggles, readiness and every run. Keep one in Files or iCloud.")) {
                if let f = file {
                    ShareLink(item: f) { Label("Save backup…", systemImage: "square.and.arrow.up") }
                } else {
                    Button { file = writeBackup() } label: { Label("Make a backup", systemImage: "doc.badge.plus") }
                }
            }
            Section(footer: Text("Accepts this app's backup, the web app's backup (Save backup in Bluefy: its runs, step, niggles and talk tests come across), or a single session from the web app's Copy session.")) {
                Button { importing = true } label: { Label("Restore or import a file…", systemImage: "square.and.arrow.down") }
                Button {
                    if let s = UIPasteboard.general.string { message = coach.importData(Data(s.utf8)) }
                    else { message = "The clipboard is empty." }
                } label: { Label("Import from the clipboard", systemImage: "doc.on.clipboard") }
            }
            if let m = message { Section { Text(m) } }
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
