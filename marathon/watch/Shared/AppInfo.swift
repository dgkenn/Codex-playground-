import Foundation

/// Small facts the Diagnostics screens and logs need.
enum AppInfo {
    static var versionString: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }

    /// CI screenshots launch with `--demo`: sample data, no HealthKit, no permission prompts.
    static var isDemo: Bool { ProcessInfo.processInfo.arguments.contains("--demo") }

    static func fmtClock(_ s: Double) -> String {
        let n = max(0, Int(s.rounded(.down)))
        return n >= 3600 ? String(format: "%d:%02d:%02d", n / 3600, n / 60 % 60, n % 60)
                         : String(format: "%d:%02d", n / 60, n % 60)
    }

    /// Minutes per mile from metres per second ("12:04"), or "—".
    static func fmtPace(_ mps: Double?) -> String {
        guard let v = mps, v > 0.5 else { return "—" }
        return fmtClock(1609.344 / v)
    }

    static func fmtMiles(_ m: Double) -> String { String(format: "%.2f", m / 1609.344) }
}

extension String {
    /// "repeat this rung" -> "Repeat this rung."
    var sentence: String {
        guard let f = first else { return self }
        return String(f).uppercased() + String(dropFirst()) + (hasSuffix(".") ? "" : ".")
    }
}
