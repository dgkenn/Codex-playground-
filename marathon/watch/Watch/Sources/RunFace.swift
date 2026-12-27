// The run face, drawn for the Ultra's 49 mm screen (205 x 251 pt) and scaled for smaller watches.
//
// Read in a glance mid-stride, in sun:
//   - the screen's edge is the interval clock: a ring in the phase colour that fills as the block
//     runs (in a walk, as heart rate falls to the floor -- that is what ends a walk);
//   - top: what we are doing ("RUN 2 of 5") and one pill per block; under it the countdown;
//   - centre: heart rate, very large, in its zone colour, over a floor-to-ceiling gauge;
//   - bottom: live pace and distance.
// Always-on (wrist down) dims the colours and keeps every number. Second page: the controls.

import SwiftUI
import CoachCore

struct RunView: View {
    @EnvironmentObject var workout: WorkoutManager
    @State private var confirmEnd = false
    @State private var page = AppInfo.isDemo && WorkoutManager.demoScreen == "controls" ? 1 : 0

    var body: some View {
        TabView(selection: $page) {
            RunFace().tag(0)
            controls.tag(1)
        }
        .tabViewStyle(.verticalPage)
    }

    private var controls: some View {
        VStack(spacing: 8) {
            Text(AppInfo.fmtClock(workout.elapsed)).font(.system(size: 30, weight: .semibold, design: .rounded).monospacedDigit())
                .lineLimit(1).minimumScaleFactor(0.6)
            Text(workout.plan.summary).font(.caption2).foregroundStyle(.secondary)
            if let src = workout.hrSource {
                Label(src == .band ? "Heart rate: armband" : "Heart rate: wrist", systemImage: "heart.fill")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            if workout.phase == .warmup && !workout.paused {
                Button("Skip warm-up") { workout.skipWarmup() }.tint(Theme.good)
            }
            Button(workout.paused ? "Resume" : "Pause") { workout.togglePause() }
                .tint(Theme.caution)
            Button("End run", role: .destructive) { confirmEnd = true }
                .tint(Theme.bad)
        }
        .alert("End this run?", isPresented: $confirmEnd) {
            Button("End", role: .destructive) { workout.end() }
            Button("Keep going", role: .cancel) {}
        }
    }
}

enum FacePalette {
    static func tone(_ t: RunDisplay.Tone) -> Color {
        switch t {
        case .run: return Theme.good
        case .walk: return Theme.sky
        case .warmup: return Theme.caution
        case .cooldown: return Color(red: 0.55, green: 0.55, blue: 1.00)
        case .paused: return Theme.caution
        }
    }

    static func zone(_ z: HrZone) -> Color {
        switch z {
        case .recovered: return Theme.sky
        case .steady: return .white
        case .near: return Theme.caution
        case .over: return Theme.bad
        case .unknown: return .gray
        }
    }
}

struct RunFace: View {
    @EnvironmentObject var workout: WorkoutManager
    @Environment(\.isLuminanceReduced) private var dim

    // Three things, in order of importance, nothing else:
    //   1. what we are doing (the whole screen is washed in its colour) and the block clock;
    //   2. heart rate, as big as the screen allows, coloured by where it sits against the limits,
    //      with the one limit that matters right now under it;
    //   3. one line at the bottom: the way home on an out-and-back, else pace and distance.
    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let d = workout.display ?? RunDisplay.make(phase: workout.phase, rep: workout.rep, phaseElapsed: workout.phaseElapsed,
                                                        hr: workout.heartRate, plan: workout.plan, paused: workout.paused)
            let tone = FacePalette.tone(d.tone)
            ZStack {
                LinearGradient(colors: [tone.opacity(dim ? 0.10 : 0.38), .black], startPoint: .top, endPoint: .center)
                    .ignoresSafeArea()
                EdgeRing(progress: d.progress, color: tone, dim: dim)

                VStack(spacing: 0) {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(phaseWord(d.tone))
                            .font(.system(size: w * 0.13, weight: .black, design: .rounded))
                            .foregroundStyle(tone.opacity(dim ? 0.6 : 1))
                        Text(repText)
                            .font(.system(size: w * 0.075, weight: .bold, design: .rounded).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.75))
                        Spacer(minLength: 2)
                        Text(d.clock)
                            .font(.system(size: w * 0.13, weight: .bold, design: .rounded).monospacedDigit())
                            .foregroundStyle(.white.opacity(dim ? 0.7 : 1))
                    }
                    .lineLimit(1).minimumScaleFactor(0.6)

                    Spacer(minLength: 0)
                    if workout.noSensor {
                        // No sensor: the block's time left is what matters.
                        Text(d.clock)
                            .font(.system(size: w * 0.36, weight: .bold, design: .rounded).width(.condensed).monospacedDigit())
                            .foregroundStyle(tone)
                            .lineLimit(1).minimumScaleFactor(0.5)
                            .frame(maxWidth: .infinity)
                        Text("by time and feel · talk easily")
                            .font(.system(size: w * 0.065, weight: .semibold, design: .rounded))
                            .foregroundStyle(.white.opacity(0.7))
                            .lineLimit(1).minimumScaleFactor(0.7)
                    } else {
                    Text(workout.heartRate.map { String(Int($0)) } ?? "--")
                        .font(.system(size: w * 0.44, weight: .bold, design: .rounded).width(.condensed).monospacedDigit())
                        .foregroundStyle(FacePalette.zone(d.zone).opacity(dim ? 0.7 : 1))
                        .lineLimit(1).minimumScaleFactor(0.5)
                        .frame(maxWidth: .infinity)
                        .contentTransition(.numericText())
                    Text(limitLine)
                        .font(.system(size: w * 0.07, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.7))
                        .lineLimit(1).minimumScaleFactor(0.7)
                    }
                    Spacer(minLength: 0)

                    if workout.phase == .warmup && !workout.paused && !dim {
                        Button { workout.skipWarmup() } label: {
                            Text("Skip warm-up").font(.system(size: w * 0.075, weight: .semibold, design: .rounded))
                                .frame(maxWidth: .infinity)
                        }
                        .tint(FacePalette.tone(.run))
                        .buttonStyle(.borderedProminent)
                        .modifier(PrimaryGesture())
                    } else {
                        bottomLine(w)
                    }
                }
                .padding(.horizontal, w * 0.08)
                .padding(.top, w * 0.04)
                .padding(.bottom, w * 0.08)   // clear of the ring in the rounded corners
            }
        }
    }

    private func phaseWord(_ t: RunDisplay.Tone) -> String {
        switch t {
        case .run: return "RUN"
        case .walk: return "WALK"
        case .warmup: return "WARM"
        case .cooldown: return "DONE"
        case .paused: return "PAUSED"
        }
    }

    private var repText: String {
        let reps = workout.plan.reps
        switch workout.phase {
        case .run: return workout.rep > reps ? "+\(workout.rep - reps)" : "\(workout.rep)/\(reps)"
        case .walk: return "→\(min(workout.rep + 1, max(reps, workout.rep + 1)))"
        default: return ""
        }
    }

    private var limitLine: String {
        let p = workout.plan
        switch workout.phase {
        case .run: return "ceiling \(Int(p.ceilingBpm))"
        case .walk: return "run again at \(Int(p.floorBpm))"
        case .warmup: return "walk · first block soon"
        case .cooldown: return "walk it home, then End"
        case .done: return ""
        }
    }

    @ViewBuilder
    private func bottomLine(_ w: CGFloat) -> some View {
        if let h = workout.home, h.turnInS == nil {
            metricRow(left: (fmtMin(h.remainingS), "home"), right: (AppInfo.fmtMiles(workout.distance), "mi"), w: w, accent: true)
        } else if let h = workout.home, let s = h.turnInS, s < 600 {
            metricRow(left: (AppInfo.fmtClock(s), "turn"), right: (AppInfo.fmtMiles(workout.distance), "mi"), w: w, accent: s < 130)
        } else {
            metricRow(left: (AppInfo.fmtPace(workout.paceMps), "/mi"), right: (AppInfo.fmtMiles(workout.distance), "mi"), w: w, accent: false)
        }
    }

    private func fmtMin(_ s: Double) -> String { "\(max(1, Int((s / 60).rounded())))m" }

    private func metricRow(left: (String, String), right: (String, String), w: CGFloat, accent: Bool) -> some View {
        HStack(alignment: .lastTextBaseline) {
            metric(left.0, unit: left.1, w: w, color: accent ? Theme.coral : .white)
            Spacer()
            metric(right.0, unit: right.1, w: w, color: .white)
        }
    }

    private func metric(_ value: String, unit: String, w: CGFloat, color: Color) -> some View {
        HStack(alignment: .lastTextBaseline, spacing: 2) {
            Text(value)
                .font(.system(size: w * 0.11, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(color.opacity(dim ? 0.7 : 1))
            Text(unit)
                .font(.system(size: w * 0.06, weight: .medium, design: .rounded))
                .foregroundStyle(.secondary)
        }
        .lineLimit(1).minimumScaleFactor(0.7)
    }
}

/// The interval clock on the screen's edge: a track, and the phase colour filling it.
struct EdgeRing: View {
    let progress: Double
    let color: Color
    let dim: Bool

    var body: some View {
        GeometryReader { g in
            let r = min(g.size.width, g.size.height) * 0.22
            ZStack {
                if !dim {
                    RoundedRectangle(cornerRadius: r, style: .continuous)
                        .stroke(color.opacity(0.18), lineWidth: 5)
                }
                RoundedRectangle(cornerRadius: r, style: .continuous)
                    .trim(from: 0, to: max(0.001, min(1, progress)))
                    .stroke(color.opacity(dim ? 0.45 : 1), style: StrokeStyle(lineWidth: 5, lineCap: .round))
                    .animation(dim ? nil : .linear(duration: 0.9), value: progress)
            }
            .padding(2)
        }
        .ignoresSafeArea()
    }
}

/// One pill per block: done (filled), current (filled, wider), to come (outline).
struct BlockPills: View {
    let pills: [RunDisplay.Pill]
    let color: Color
    let dim: Bool

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Array(pills.enumerated()), id: \.offset) { _, p in
                Capsule()
                    .fill(p == .todo ? Color.clear : color.opacity(dim ? 0.5 : (p == .current ? 1 : 0.55)))
                    .overlay(Capsule().stroke(color.opacity(dim ? 0.4 : 0.7), lineWidth: 1))
                    .frame(width: p == .current ? 12 : 6, height: 6)
            }
        }
    }
}

/// Heart rate between the floor and the ceiling: blue below the floor, green between, orange in
/// the last 5 beats, red past the ceiling; a white marker for now.
struct ZoneGauge: View {
    let hr: Double?
    let floor: Double
    let ceiling: Double
    let dim: Bool

    var body: some View {
        GeometryReader { g in
            let lo = floor - 25, hi = ceiling + 10
            let x: (Double) -> CGFloat = { CGFloat(($0 - lo) / (hi - lo)) * g.size.width }
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(LinearGradient(stops: [
                        .init(color: FacePalette.zone(.recovered), location: 0),
                        .init(color: FacePalette.zone(.recovered), location: Double(x(floor) / g.size.width)),
                        .init(color: Theme.good, location: Double(x(floor + 4) / g.size.width)),
                        .init(color: Theme.good, location: Double(x(ceiling - 6) / g.size.width)),
                        .init(color: FacePalette.zone(.near), location: Double(x(ceiling - 3) / g.size.width)),
                        .init(color: FacePalette.zone(.over), location: Double(x(ceiling) / g.size.width)),
                        .init(color: FacePalette.zone(.over), location: 1),
                    ], startPoint: .leading, endPoint: .trailing))
                    .opacity(dim ? 0.35 : 0.85)
                if let hr {
                    Capsule()
                        .fill(Color.white)
                        .frame(width: 4, height: g.size.height + 6)
                        .shadow(color: .black.opacity(0.6), radius: 1)
                        .offset(x: max(0, min(g.size.width - 4, x(hr) - 2)))
                        .animation(.easeOut(duration: 0.4), value: hr)
                }
            }
        }
    }
}

/// Hands-free: on watchOS 11+, a double tap of finger and thumb presses the main button (skip the
/// warm-up), so nothing needs touching mid-run with sweaty or gloved hands.
struct PrimaryGesture: ViewModifier {
    func body(content: Content) -> some View {
        if #available(watchOS 11.0, *) { content.handGestureShortcut(.primaryAction) } else { content }
    }
}
