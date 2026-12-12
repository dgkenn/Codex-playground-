// The run on the iPhone's lock screen and Dynamic Island (ActivityKit): shared by the app, which
// starts and updates it from the watch's messages, and the widget extension, which draws it.

import ActivityKit
import Foundation

struct LiveRunAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        /// "run", "walk", "warmup", "cooldown", "paused".
        var phase: String
        var rep: Int
        var reps: Int
        /// When the block should end at the latest (heart rate may end it sooner).
        var blockEnds: Date?
        var hr: Int?
        var distanceM: Double
        var ceiling: Int
        var floor: Int
        var miles: Bool

        var phaseWord: String {
            switch phase {
            case "run": return "RUN"
            case "walk": return "WALK"
            case "warmup": return "WARM-UP"
            case "cooldown": return "COOL-DOWN"
            case "paused": return "PAUSED"
            default: return phase.uppercased()
            }
        }

        var distanceText: String {
            miles ? String(format: "%.2f mi", distanceM / 1609.344) : String(format: "%.2f km", distanceM / 1000)
        }

        static let idle = ContentState(phase: "warmup", rep: 0, reps: 0, blockEnds: nil, hr: nil, distanceM: 0, ceiling: 0, floor: 0, miles: true)
    }

    var title: String
}
