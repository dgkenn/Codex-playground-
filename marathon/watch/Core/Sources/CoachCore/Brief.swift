// The morning brief: one notification with today's session, the limits it runs to, and how ready the
// body looks. Words only here; the iPhone schedules it (MorningBrief.swift).

import Foundation

public enum Brief {
    public struct Text: Equatable, Sendable {
        public let title: String
        public let body: String
    }

    /// `readiness` and `light` only for today (they are not known for later days).
    public static func make(session: PlanSession?, plan: RunPlan, readiness: ReadinessBand? = nil,
                            light: Light? = nil, holdReason: String? = nil) -> Text {
        var title: String
        var parts: [String] = []
        if let s = session {
            if s.isRunWalk {
                title = "Today: run-walk, \(plan.reps) × \(RunPlan.minutesText(plan.runMin)) min"
                parts.append("Blocks end at \(Int(plan.ceilingBpm)), walks to \(Int(plan.floorBpm)).")
            } else if s.isRun {
                title = "Today: \(s.title.lowercased())"
                if let m = s.minutes { parts.append("About \(Int(m)) min, easy.") }
            } else if s.type == "rest" {
                title = "Today: rest"
                parts.append("A walk is fine. Recovery is when the running sticks.")
            } else {
                title = "Today: \(s.title.lowercased())"
                if let m = s.minutes { parts.append("About \(Int(m)) min.") }
            }
        } else {
            title = "Today: rest"
            parts.append("Nothing planned. A walk is fine.")
        }
        if let h = holdReason {
            parts.append("Hold: \(h).")
        }
        switch readiness {
        case .strained?: parts.append("Readiness is strained: rest or walk today.")
        case .suppressed?: parts.append("Readiness is low: today's step, no extra blocks.")
        case .primed?: parts.append("Readiness looks good.")
        case .normal?: parts.append("Readiness is normal.")
        case .unknown?, nil: if session?.isRun == true { parts.append("Check in when you wake.") }
        }
        if light == .red, holdReason == nil { parts.append("The ladder is on hold.") }
        return Text(title: title, body: parts.joined(separator: " "))
    }
}
