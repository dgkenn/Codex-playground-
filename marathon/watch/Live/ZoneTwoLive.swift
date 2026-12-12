// The widget extension: only the run's Live Activity. The lock screen shows the phase in its
// colour, the block counting down (drawn by the system, so it ticks without updates), heart rate
// against the limit that matters now, and distance; the Dynamic Island the phase and heart rate.

import ActivityKit
import SwiftUI
import WidgetKit

@main
struct ZoneTwoLiveBundle: WidgetBundle {
    var body: some Widget { LiveRunWidget() }
}

struct LiveRunWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: LiveRunAttributes.self) { ctx in
            LockScreenRun(state: ctx.state)
                .activityBackgroundTint(Theme.inkDeep)
                .activitySystemActionForegroundColor(Theme.sand)
        } dynamicIsland: { ctx in
            let s = ctx.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Text(s.phaseWord).font(.headline.weight(.heavy)).foregroundStyle(LiveTone.color(s.phase))
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Label(s.hr.map { "\($0)" } ?? "--", systemImage: "heart.fill").font(.headline.monospacedDigit()).foregroundStyle(Theme.coral)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack {
                        if let end = s.blockEnds, end > Date() {
                            Text(timerInterval: Date()...end, countsDown: true).font(.title2.monospacedDigit().weight(.bold))
                        }
                        Spacer()
                        Text(s.distanceText).font(.subheadline.monospacedDigit()).foregroundStyle(Theme.sand.opacity(0.8))
                    }
                }
            } compactLeading: {
                Circle().fill(LiveTone.color(s.phase)).frame(width: 10, height: 10)
            } compactTrailing: {
                Text(s.hr.map { "\($0)" } ?? "--").font(.caption.monospacedDigit().weight(.bold)).foregroundStyle(Theme.coral)
            } minimal: {
                Image(systemName: "heart.fill").foregroundStyle(LiveTone.color(s.phase))
            }
        }
    }
}

enum LiveTone {
    static func color(_ phase: String) -> Color {
        switch phase {
        case "run": return Theme.good
        case "walk": return Theme.sky
        case "paused", "warmup": return Theme.caution
        default: return Theme.sand
        }
    }
}

struct LockScreenRun: View {
    let state: LiveRunAttributes.ContentState

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(state.phaseWord).font(.system(size: 20, weight: .black, design: .rounded)).foregroundStyle(LiveTone.color(state.phase))
                    if state.phase == "run", state.reps > 0 {
                        Text(state.rep > state.reps ? "+\(state.rep - state.reps)" : "\(state.rep)/\(state.reps)")
                            .font(.system(size: 15, weight: .bold, design: .rounded).monospacedDigit()).foregroundStyle(Theme.sand.opacity(0.7))
                    }
                }
                if let end = state.blockEnds, end > Date() {
                    Text(timerInterval: Date()...end, countsDown: true)
                        .font(.system(size: 34, weight: .bold, design: .rounded).monospacedDigit()).foregroundStyle(Theme.sand)
                } else {
                    Text(state.distanceText).font(.system(size: 28, weight: .bold, design: .rounded).monospacedDigit()).foregroundStyle(Theme.sand)
                }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Image(systemName: "heart.fill").font(.system(size: 14)).foregroundStyle(Theme.coral)
                    Text(state.hr.map { "\($0)" } ?? "--").font(.system(size: 40, weight: .heavy, design: .rounded).monospacedDigit())
                        .foregroundStyle(Theme.sand)
                }
                Text(state.phase == "walk" ? "run again at \(state.floor)" : "ceiling \(state.ceiling)")
                    .font(.caption.weight(.semibold)).foregroundStyle(Theme.sand.opacity(0.65))
                Text(state.distanceText).font(.caption.monospacedDigit()).foregroundStyle(Theme.sand.opacity(0.65))
            }
        }
        .padding(16)
    }
}
