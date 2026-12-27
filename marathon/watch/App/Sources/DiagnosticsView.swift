import SwiftUI
import UIKit
import CoachCore

/// The phone-only workflow's console: shows version/build and recent DiagnosticsLog events,
/// with Copy and Share buttons so the user can paste the log into the Claude app.
struct DiagnosticsView: View {
    @State private var lines: [String] = []
    @State private var copied = false

    var body: some View {
        List {
            Section {
                LabeledContent("Version", value: AppInfo.versionString)
                Button(copied ? "Copied to clipboard" : "Copy iPhone and watch logs") {
                    UIPasteboard.general.string = report
                    copied = true
                }
                ShareLink("Share logs", item: report)
                Button("Clear log", role: .destructive) {
                    DiagnosticsLog.shared.clear()
                    reload()
                }
            }
            Section("Recent events (\(lines.count))") {
                ForEach(Array(lines.suffix(300).reversed().enumerated()), id: \.offset) { _, line in
                    Text(line)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                }
            }
        }
        .navigationTitle("Diagnostics")
        .onAppear { reload() }
        .refreshable { reload() }
    }

    private var report: String {
        let device = UIDevice.current
        let header = "\(Bundle.main.bundleIdentifier ?? "app") \(AppInfo.versionString) — \(device.model) \(device.systemName) \(device.systemVersion)"
        let watch = (try? String(contentsOf: DataSync.watchLogURL, encoding: .utf8)) ?? "none received yet"
        return DiagnosticsLog.shared.export(header: header) + "\n\n=== WATCH ===\n" + watch
    }

    private func reload() {
        lines = DiagnosticsLog.shared.snapshot()
        copied = false
    }
}
