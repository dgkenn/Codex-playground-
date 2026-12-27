// One run, second by second: the block controller's decisions turned into cues for the wrist, and
// everything recorded for the session file. The watch target only reads sensors, plays haptics and
// draws; every decision is here, where `swift test` can reach it on Linux.

import Foundation

/// Something to tell the athlete. The watch maps each to a haptic (and the screen).
public enum Cue: Equatable, Sendable {
    /// A run block starts. `extra` when it is one of the blocks that make up running the ceiling cut.
    case run(rep: Int, of: Int, extra: Bool)
    /// Walk: the block ended (`reason`: full, ceiling, time...).
    case walk(reason: String)
    /// The running is over: walk the cool-down, press Stop when done.
    case cooldown(reason: String)
    /// Heart rate is heading for the ceiling (once a block), so the block is not cut short.
    case easeOff(hr: Int)
    /// Running power is above what the ceiling allows, before heart rate has caught up (once a block).
    case easeOffPower(watts: Int, target: Int)
    /// Out and back: turn now (or soon) to finish the session at the start.
    case turnAround(soon: Bool)
    /// No heart rate for `lostAfterS`: the blocks fall back to the clock.
    case hrLost
    case hrBack
    /// A climb or a descent starts while running (once each; see HillCues).
    case uphill
    case downhill
    /// Time to eat: serving `n` (FuelWatch).
    case fuel(n: Int, grams: Int?)
    /// No heart-rate sensor after a minute: blocks run on the clock, effort by feel.
    case noSensor
    /// No sensor: halfway through a run block, the talk test stands in for the ceiling.
    case talkCheck
}

public final class RunCoach {
    public let plan: RunPlan
    public let blocks: HrBlocks
    public let recorder: SessionRecorder
    /// Seconds without a reading before the athlete is told heart rate is lost.
    public var lostAfterS: Double = 20
    /// Warn this far below the ceiling.
    public var easeOffMarginBpm: Double = 5

    public let grade = AltitudeGrade()
    private let hills = HillCues()
    private var easedThisBlock = false
    private var powerWatch: PowerWatch?
    private var fuelWatch: FuelWatch?
    /// Everything the coach is fed is also written here, so a killed app can pick the run up again.
    public var journal: RunJournal?
    /// Without out-and-back guidance the same estimate still says how long the session has left.
    private var estimator = HomeGuide()
    /// Seconds the rest of the session should take, cool-down included.
    public private(set) var remainingS: Double?
    /// Out-and-back guidance, when the runner asked for it.
    public var homeGuide: HomeGuide?
    public private(set) var home: HomeGuide.Status?
    private var hrLostSaid = false
    /// No heart rate has come in at all: the run is by time and feel (blocks fall back to the clock).
    public private(set) var noSensor = false
    public var noSensorAfterS: Double = 60
    private var talkCheckedRep = 0
    private var lastHrT: Double?
    private var hadHr = false
    private(set) public var lastT: Double = 0
    private(set) public var lastHr: Double?

    public init(plan: RunPlan, startedAt: Date, lagS: Double = 10, device: String = "Apple Watch") {
        self.plan = plan
        powerWatch = plan.ceilingWatts.map { PowerWatch(ceilingWatts: $0) }
        if let every = plan.fuelEveryMin { fuelWatch = FuelWatch(everyMin: every, startMin: plan.fuelStartMin ?? 40) }
        blocks = plan.makeBlocks(lagS: lagS)
        recorder = SessionRecorder(startedAt: startedAt, plan: plan, device: device)
        recorder.log(0, "heart rate calls the blocks — each ends at \(Int(plan.ceilingBpm)) bpm or "
                       + "\(RunPlan.minutesText(plan.runMin)) min, walks down to \(Int(plan.floorBpm))")
        if plan.warmupMin > 0 {
            recorder.log(0, "warm-up — walk \(RunPlan.minutesText(plan.warmupMin)) min")
        } else {
            blocks.skipWarmup()
        }
        recorder.label(0, "")
    }

    public var phase: BlockPhase { blocks.phase }
    public var rep: Int { blocks.rep }
    public var phaseElapsed: Double { blocks.elapsed(lastT) }
    public var isExtraBlock: Bool { blocks.rep > plan.reps }

    /// Ask to skip the rest of the warm-up; the first block starts on the next tick.
    @discardableResult
    public func skipWarmup() -> Bool {
        let ok = blocks.skipWarmup()
        if ok { journal?.add(.skipWarmup) }
        if ok { recorder.log(lastT, "warm-up skipped — first block starting") }
        return ok
    }

    /// One second. `hr` only when the reading is fresh (the watch decides; a stale value is nil).
    /// The current grade (fraction), from the barometer; nil until enough path is covered.
    public var currentGrade: Double? { grade.grade }

    /// A GPS fix, for the route.
    public func location(t: Double, lat: Double, lon: Double, accuracyM: Double? = nil) {
        recorder.location(t: t, lat: lat, lon: lon, accuracyM: accuracyM)
    }

    /// A full GPS fix (accuracy, Doppler speed and course) for the route, distance and pace filter.
    public func location(_ f: GpsFix) { journal?.add(.fix(f)); recorder.location(f) }

    /// Between fixes: standing still, or moving at the speed the stride says.
    public func gpsStill(at t: Double) { journal?.add(.still(t: t)); recorder.gps.still(at: t) }
    public func gpsHint(_ v: Double, sigma: Double, at t: Double) {
        journal?.add(.hint(t: t, speed: v, sigma: sigma))
        recorder.gps.speedHint(v, sigma: sigma, at: t)
    }

    /// Pauses, for the journal; where the athlete walked while paused is not distance.
    public func paused(at now: Date = Date()) { journal?.add(.paused(at: now.timeIntervalSince1970)) }
    public func resumed(at now: Date = Date()) {
        journal?.add(.resumed(at: now.timeIntervalSince1970))
        recorder.gps.breakSegment()
    }

    /// Seconds until the next gel, when the plan has fuelling.
    public var fuelInS: Double? {
        fuelWatch.map { max(0, $0.startS + Double($0.count) * $0.everyS - lastT) }
    }

    /// A DFA-α1 window from beat-to-beat intervals (chest strap).
    public func dfa(t: Double, hr: Double, alpha1: Double, artifactPct: Double? = nil, optical: Bool = false) {
        journal?.add(.dfa(t: t, hr: hr, alpha1: alpha1, artifactPct: artifactPct, optical: optical))
        recorder.dfa(t: t, hr: hr, alpha1: alpha1, artifactPct: artifactPct, optical: optical)
    }

    /// Pauses are the watch's: the coach only notes them (time while paused is not fed to it).
    public func note(_ t: Double, _ msg: String) { journal?.add(.note(t: t, text: msg)); recorder.log(t, msg) }

    public func tick(t: Double, hr: Double?, distanceM: Double?, altitudeM: Double? = nil,
                     speedMps: Double? = nil, cadence: Double? = nil, powerW: Double? = nil, hrQuality: Double? = nil) -> [Cue] {
        lastT = t
        journal?.add(.tick(t: t, hr: hr, distanceM: distanceM, altitudeM: altitudeM, speedMps: speedMps,
                           cadence: cadence, powerW: powerW, quality: hrQuality))
        powerWatch?.add(powerW, at: t)
        var cues: [Cue] = []
        let reading = (hr ?? 0) > 0 ? hr : nil
        if reading != nil, noSensor {
            noSensor = false
            recorder.log(t, "heart rate found — blocks by heart rate from now")
            cues.append(.hrBack)
        }
        if !hadHr, !noSensor, reading == nil, t >= noSensorAfterS {
            noSensor = true
            recorder.log(t, "no heart-rate sensor — blocks on the clock, effort by feel and the talk test")
            cues.append(.noSensor)
        }
        if let reading {
            lastHrT = t
            lastHr = reading
            hadHr = true
            if hrLostSaid {
                hrLostSaid = false
                recorder.log(t, "heart rate is back")
                cues.append(.hrBack)
            }
        } else if hadHr, !hrLostSaid, let last = lastHrT, t - last >= lostAfterS {
            hrLostSaid = true
            recorder.log(t, "no heart rate for \(Int(t - last)) s — blocks on the clock until it is back")
            cues.append(.hrLost)
        }

        if let tr = blocks.update(t: t, hr: reading) {
            easedThisBlock = false
            switch tr.phase {
            case .run:
                let extra = tr.rep > plan.reps
                recorder.label(t, "run")
                recorder.log(t, "Run — \(extra ? "extra block \(tr.rep - plan.reps)" : "block \(tr.rep)") (\(tr.reason))")
                cues.append(.run(rep: tr.rep, of: plan.reps, extra: extra))
            case .walk:
                recorder.label(t, "walk")
                recorder.log(t, "Walk — recover (\(tr.reason))")
                cues.append(.walk(reason: tr.reason))
            case .cooldown:
                recorder.label(t, "walk")
                recorder.log(t, "Walk — cool-down (\(tr.reason))")
                cues.append(.cooldown(reason: tr.reason))
            default:
                break
            }
        }

        if blocks.phase == .run, !easedThisBlock, reading != nil, let a = blocks.hrAhead,
           a >= plan.ceilingBpm - easeOffMarginBpm, a < plan.ceilingBpm {
            easedThisBlock = true
            recorder.log(t, "“Ease off. Heart rate \(Int(reading!)).”")
            cues.append(.easeOff(hr: Int(reading!)))
        }

        if blocks.phase == .run, !easedThisBlock, let pw = powerWatch, pw.tooHard(blockElapsedS: blocks.elapsed(t)),
           (reading ?? 0) < plan.ceilingBpm - easeOffMarginBpm, let m = pw.mean {
            easedThisBlock = true
            recorder.log(t, "“Ease off a little.” power \(Int(m)) W, the ceiling allows about \(Int(pw.ceilingWatts)) W (heart rate \(reading.map { String(Int($0)) } ?? "--"))")
            cues.append(.easeOffPower(watts: Int(m), target: Int(pw.ceilingWatts)))
        }

        // Out and back: the turn. Either way: how long the session has left.
        do {
            let runs = blocks.blocks.filter { $0.kind == .run }, walks = blocks.blocks.filter { $0.kind == .walk }
            let ran = runs.reduce(0) { $0 + $1.durationS } + (blocks.phase == .run ? blocks.elapsed(t) : 0)
            var g = homeGuide ?? estimator
            let r = g.update(t: t, distanceM: distanceM, phase: blocks.phase, phaseElapsed: blocks.elapsed(t), ranS: ran,
                             runningTargetS: plan.runningTargetS, rep: blocks.rep, plan: plan,
                             meanWalkS: walks.isEmpty ? nil : walks.reduce(0) { $0 + $1.durationS } / Double(walks.count),
                             meanRunS: runs.isEmpty ? nil : runs.reduce(0) { $0 + $1.durationS } / Double(runs.count))
            remainingS = r.status.remainingS
            if homeGuide == nil {
                estimator = g
            } else {
                homeGuide = g
                home = r.status
                if let c = r.cue {
                    recorder.log(t, String(format: "“%@” out %.2f km; the rest reaches %.2f km", c.spoken, r.status.out / 1000, r.status.reach / 1000))
                    cues.append(c)
                }
            }
        }

        if noSensor, blocks.phase == .run, blocks.rep > talkCheckedRep, blocks.elapsed(t) >= plan.runMin * 30 {
            talkCheckedRep = blocks.rep
            recorder.log(t, "“Talk check.” (no sensor)")
            cues.append(.talkCheck)
        }

        if var f = fuelWatch, blocks.phase != .cooldown, blocks.phase != .done, let n = f.update(t: t) {
            fuelWatch = f
            recorder.log(t, "“Fuel.” serving \(n)\(plan.fuelGrams.map { ", \($0) g" } ?? "")")
            cues.append(.fuel(n: n, grams: plan.fuelGrams))
        }

        if let a = altitudeM, let d = distanceM { grade.add(distanceM: d, altitudeM: a) }
        let g = altitudeM == nil ? nil : grade.grade
        if let hill = hills.update(g, running: blocks.phase == .run) {
            recorder.log(t, "“\(hill.spoken)” (\(Int(((g ?? 0) * 100).rounded()))%)")
            cues.append(hill)
        }
        recorder.ascentM = grade.ascentM
        recorder.descentM = grade.descentM
        recorder.sample(t: t, hr: reading, distanceM: distanceM, grade: g, altitudeM: altitudeM,
                        speedMps: speedMps, cadence: cadence, powerW: powerW, hrQuality: reading == nil ? nil : hrQuality)
        return cues
    }

    /// End the run and build the session file.
    public func finish(t: Double) -> CompactSession {
        blocks.finish(t: t)
        recorder.log(t, "Stopped.")
        return recorder.compact(summary: blocks.summary())
    }
}
