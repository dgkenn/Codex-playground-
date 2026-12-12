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

    var body: some View {
        TabView {
            RunFace()
            controls
        }
        .tabViewStyle(.verticalPage)
    }

    private var controls: some View {
        VStack(spacing: 8) {
            Text(AppInfo.fmtClock(workout.elapsed)).font(.system(size: 30, weight: .semibold, design: .rounded).monospacedDigit())
            Text(workout.plan.summary).font(.caption2).foregroundStyle(.secondary)
            if workout.phase == .warmup && !workout.paused {
                Button("Skip warm-up") { workout.skipWarmup() }.tint(.green)
            }
            Button(workout.paused ? "Resume" : "Pause") { workout.togglePause() }
                .tint(.yellow)
            Button("End run", role: .destructive) { confirmEnd = true }
                .tint(.red)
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
        case .run: return Color(red: 0.20, green: 0.90, blue: 0.45)
        case .walk: return Color(red: 0.25, green: 0.70, blue: 1.00)
        case .warmup: return Color(red: 1.00, green: 0.62, blue: 0.20)
        case .cooldown: return Color(red: 0.55, green: 0.55, blue: 1.00)
        case .paused: return Color.yellow
        }
    }

    static func zone(_ z: HrZone) -> Color {
        switch z {
        case .recovered: return Color(red: 0.35, green: 0.75, blue: 1.00)
        case .steady: return .white
        case .near: return Color(red: 1.00, green: 0.62, blue: 0.20)
        case .over: return Color(red: 1.00, green: 0.30, blue: 0.30)
        case .unknown: return .gray
        }
    }
}

struct RunFace: View {
    @EnvironmentObject var workout: WorkoutManager
    @Environment(\.isLuminanceReduced) private var dim

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let d = workout.display ?? RunDisplay.make(phase: workout.phase, rep: workout.rep, phaseElapsed: workout.phaseElapsed,
                                                        hr: workout.heartRate, plan: workout.plan, paused: workout.paused)
            let tone = FacePalette.tone(d.tone)
            ZStack {
                EdgeRing(progress: d.progress, color: tone, dim: dim)

                VStack(alignment: .leading, spacing: 0) {
                    // What we are doing, and where in the session.
                    HStack(alignment: .center) {
                        Text(d.title)
                            .font(.system(size: w * 0.085, weight: .heavy, design: .rounded))
                            .foregroundStyle(tone.opacity(dim ? 0.6 : 1))
                            .lineLimit(1).minimumScaleFactor(0.7)
                        Spacer(minLength: 4)
                        BlockPills(pills: d.pills, color: tone, dim: dim)
                    }
                    // The interval clock.
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text(d.clock)
                            .font(.system(size: w * 0.17, weight: .bold, design: .rounded).monospacedDigit())
                            .foregroundStyle(.white.opacity(dim ? 0.7 : 1))
                        Text(d.clockCaption)
                            .font(.system(size: w * 0.058, weight: .medium, design: .rounded))
                            .foregroundStyle(.secondary)
                            .lineLimit(2).minimumScaleFactor(0.7)
                    }
                    Spacer(minLength: 0)
                    // Heart rate: the number that governs the session.
                    HStack(alignment: .firstTextBaseline, spacing: 3) {
                        Text(workout.heartRate.map { String(Int($0)) } ?? "--")
                            .font(.system(size: w * 0.36, weight: .bold, design: .rounded).width(.condensed).monospacedDigit())
                            .foregroundStyle(FacePalette.zone(d.zone).opacity(dim ? 0.7 : 1))
                            .contentTransition(.numericText())
                        VStack(spacing: 0) {
                            Image(systemName: "heart.fill")
                                .font(.system(size: w * 0.07))
                                .foregroundStyle(Color.red.opacity(dim ? 0.5 : 0.9))
                            // Which sensor: the armband, or the wrist filling in.
                            if let src = workout.hrSource {
                                Text(src == .band ? "ARM" : "WRIST")
                                    .font(.system(size: w * 0.042, weight: .semibold, design: .rounded))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer(minLength: 0)
                        if let g = workout.gradePct, abs(g) >= 2 {
                            Text("\(g > 0 ? "▲" : "▼")\(abs(g))%")
                                .font(.system(size: w * 0.07, weight: .semibold, design: .rounded).monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                    ZoneGauge(hr: workout.heartRate, floor: workout.plan.floorBpm, ceiling: workout.plan.ceilingBpm, dim: dim)
                        .frame(height: w * 0.045)
                        .padding(.top, 1)
                    Spacer(minLength: 0)
                    // Pace and distance -- or, in the warm-up, the way out of it.
                    if workout.phase == .warmup && !workout.paused && !dim {
                        Button { workout.skipWarmup() } label: {
                            Text("Skip warm-up").font(.system(size: w * 0.075, weight: .semibold, design: .rounded))
                                .frame(maxWidth: .infinity)
                        }
                        .tint(FacePalette.tone(.run))
                        .buttonStyle(.borderedProminent)
                    } else {
                        HStack(alignment: .lastTextBaseline) {
                            metric(AppInfo.fmtPace(workout.paceMps), unit: "/mi", w: w)
                            Spacer()
                            metric(AppInfo.fmtMiles(workout.distance), unit: "mi", w: w)
                        }
                    }
                }
                .padding(.horizontal, w * 0.07)
                .padding(.top, w * 0.03)
                .padding(.bottom, w * 0.07)   // clear of the ring in the rounded corners
            }
        }
    }

    private func metric(_ value: String, unit: String, w: CGFloat) -> some View {
        HStack(alignment: .lastTextBaseline, spacing: 2) {
            Text(value)
                .font(.system(size: w * 0.115, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(.white.opacity(dim ? 0.7 : 1))
            Text(unit)
                .font(.system(size: w * 0.06, weight: .medium, design: .rounded))
                .foregroundStyle(.secondary)
        }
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
                    .animation(.linear(duration: 0.9), value: progress)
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
                        .init(color: Color(red: 0.20, green: 0.90, blue: 0.45), location: Double(x(floor + 4) / g.size.width)),
                        .init(color: Color(red: 0.20, green: 0.90, blue: 0.45), location: Double(x(ceiling - 6) / g.size.width)),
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
