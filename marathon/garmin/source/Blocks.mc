// Run and walk decided by heart rate, not by a clock. A port of HrBlocks.swift (itself a port of
// marathon/tools/hr-blocks.js, which carries the reasoning behind every number); keep the three in
// step. A walk warm-up, then run blocks that end at the ceiling or the block length, each followed
// by a walk that ends when heart rate is back at the floor (or has levelled just above it), then a
// cool-down. Blocks the ceiling cut short are made up with up to three extra ones. Decisions use the
// reading carried `lagS` seconds ahead on its trend: wrist sensors report about 10 s late.

import Toybox.Lang;

module Phase {
    const WARMUP = 0;
    const RUN = 1;
    const WALK = 2;
    const COOLDOWN = 3;
    const DONE = 4;
}

class Blocks {
    // The rules (HrBlockConfig).
    const MIN_RUN_S = 30.0;
    const HARD_OVER_BPM = 15.0;
    const MAX_RUN_S = 2400.0;
    const MIN_WALK_S = 45.0;
    const WALK_EXTRA_S = 90.0;
    const EXTRA_BLOCKS = 3;
    const PLATEAU_BPM = 3.0;
    const PLATEAU_S = 30.0;
    const PLATEAU_RANGE_BPM = 2.0;
    const TREND_S = 12.0;
    const MAX_TREND_BPM_S = 1.5;
    const HR_STALE_S = 12.0;

    var ceiling as Float;
    var floor as Float;
    var runBlockS as Float;
    var walkS as Float;
    var reps as Number;
    var runningTargetS as Float;
    var warmupS as Float;
    var lagS as Float;

    var phase as Number = Phase.WARMUP;
    var phaseStartT as Float? = null;
    var rep as Number = 0;
    var hrAhead as Float? = null;

    // What happened, for the summary.
    var ranS as Float = 0.0;
    var runBlocks as Number = 0;
    var blocksFull as Number = 0;
    var blocksCut as Number = 0;
    var endedBy as String? = null;

    hidden var lastFreshT as Float? = null;
    hidden var recentT as Array<Float> = [] as Array<Float>;
    hidden var recentHr as Array<Float> = [] as Array<Float>;
    hidden var traceS as Array<Float> = [] as Array<Float>;
    hidden var traceHr as Array<Float> = [] as Array<Float>;
    hidden var traceStartT as Float? = null;
    hidden var stalls as Number = 0;
    hidden var skipRequested as Boolean = false;

    function initialize(ceilingBpm as Float, floorBpm as Float, runMin as Float, walkMin as Float,
                        blockCount as Number, warmupMin as Float, lagSeconds as Float) {
        ceiling = ceilingBpm;
        floor = floorBpm;
        runBlockS = runMin * 60.0;
        walkS = walkMin * 60.0;
        reps = blockCount;
        runningTargetS = runBlockS * blockCount;
        warmupS = warmupMin * 60.0;
        lagS = lagSeconds;
        if (warmupS <= 0.0) { skipRequested = true; }
    }

    function elapsed(t as Float) as Float {
        return phaseStartT == null ? 0.0 : t - (phaseStartT as Float);
    }

    function hrLive(t as Float) as Boolean {
        return lastFreshT != null && t - (lastFreshT as Float) <= HR_STALE_S;
    }

    // Only the warm-up can be skipped: the walks between blocks are what let heart rate govern the next one.
    function skipWarmup() as Boolean {
        if (phase != Phase.WARMUP) { return false; }
        skipRequested = true;
        return true;
    }

    // Feed one second. `hr` is null when there is no fresh reading. Returns a transition
    // { :phase, :reason, :rep } or null.
    function update(t as Float, rawHr as Float?) as Dictionary? {
        if (phase == Phase.DONE) { return null; }
        if (phaseStartT == null) { phaseStartT = t; }
        var hr = (rawHr != null && rawHr > 0.0) ? rawHr : null;
        var a = null;
        if (hr != null) {
            lastFreshT = t;
            recentT.add(t);
            recentHr.add(hr);
            while (recentT.size() > 0 && recentT[0] < t - TREND_S) {
                recentT = recentT.slice(1, null);
                recentHr = recentHr.slice(1, null);
            }
            a = ahead(hr);
            if ((phase == Phase.WALK || phase == Phase.COOLDOWN) && traceStartT != null) {
                traceS.add(t - (traceStartT as Float));
                traceHr.add(hr);
            }
        }
        if (phase == Phase.COOLDOWN) { return null; }

        var live = hrLive(t);
        var el = elapsed(t);

        if (phase == Phase.WARMUP) {
            if (skipRequested) { return to(Phase.RUN, t, "warm-up skipped", null); }
            if (el < warmupS) { return null; }
            var atFloor = hr != null && a != null && a <= floor;
            if (!live || atFloor || el >= warmupS + WALK_EXTRA_S) { return to(Phase.RUN, t, "warm-up done", null); }
            return null;
        }

        if (phase == Phase.RUN) {
            if (live) {
                if (el >= runBlockS) { return endRun(t, "full"); }
                if (hr != null && hr >= ceiling + HARD_OVER_BPM) { return endRun(t, "well over the ceiling"); }
                if (el >= MIN_RUN_S && hr != null && a != null && a >= ceiling) { return endRun(t, "ceiling"); }
                if (el >= MAX_RUN_S) { return endRun(t, "long enough"); }
                return null;
            }
            if (el >= runBlockS) { return endRun(t, "time"); }
            return null;
        }

        if (phase == Phase.WALK) {
            if (live) {
                if (el >= MIN_WALK_S && hr != null && a != null && (a <= floor || levelledNearFloor(hr))) {
                    stalls = 0;
                    return to(Phase.RUN, t, "recovered", null);
                }
                var cap = walkS + WALK_EXTRA_S;
                if (el >= cap) {
                    stalls += 1;
                    if (stalls >= 2) {
                        endedBy = "stall";
                        return to(Phase.COOLDOWN, t, "not recovering", null);
                    }
                    return to(Phase.RUN, t, "going again", null);
                }
                return null;
            }
            if (el >= walkS) { return to(Phase.RUN, t, "time", null); }
        }
        return null;
    }

    function finish(t as Float) as Void {
        if (phase == Phase.DONE) { return; }
        if (endedBy == null) { endedBy = "athlete"; }
        if (phase == Phase.RUN) { closeRun(elapsed(t), "stopped"); }
        phase = Phase.DONE;
    }

    // The reading carried lagS ahead along its recent trend (least squares, clamped).
    hidden function ahead(hr as Float) as Float {
        hrAhead = hr;
        var n = recentT.size();
        if (lagS <= 0.0 || n < 2 || recentT[n - 1] - recentT[0] < TREND_S / 2.0) { return hr; }
        var mt = 0.0, mh = 0.0;
        for (var i = 0; i < n; i++) { mt += recentT[i]; mh += recentHr[i]; }
        mt /= n; mh /= n;
        var sxy = 0.0, sxx = 0.0;
        for (var i = 0; i < n; i++) {
            sxy += (recentT[i] - mt) * (recentHr[i] - mh);
            sxx += (recentT[i] - mt) * (recentT[i] - mt);
        }
        var slope = sxx > 0.0 ? sxy / sxx : 0.0;
        if (slope > MAX_TREND_BPM_S) { slope = MAX_TREND_BPM_S; }
        if (slope < -MAX_TREND_BPM_S) { slope = -MAX_TREND_BPM_S; }
        var v = (hr + slope * lagS + 0.5).toNumber().toFloat();
        hrAhead = v;
        return v;
    }

    hidden function levelledNearFloor(hr as Float) as Boolean {
        var n = traceS.size();
        if (hr > floor + PLATEAU_BPM || n < 2 || traceS[n - 1] - traceS[0] < PLATEAU_S) { return false; }
        var lo = 999.0, hi = 0.0;
        for (var i = 0; i < n; i++) {
            if (traceS[i] >= traceS[n - 1] - PLATEAU_S) {
                if (traceHr[i] < lo) { lo = traceHr[i]; }
                if (traceHr[i] > hi) { hi = traceHr[i]; }
            }
        }
        return hi - lo <= PLATEAU_RANGE_BPM;
    }

    hidden function endRun(t as Float, reason as String) as Dictionary {
        var ran = ranS + elapsed(t);
        if ((rep >= reps && ran >= runningTargetS) || rep >= reps + EXTRA_BLOCKS) {
            endedBy = "reps";
            return to(Phase.COOLDOWN, t, "blocks done", reason);
        }
        return to(Phase.WALK, t, reason, null);
    }

    hidden function closeRun(durationS as Float, reason as String) as Void {
        ranS += durationS;
        runBlocks += 1;
        if (reason.equals("full")) { blocksFull += 1; }
        if (reason.equals("ceiling") || reason.equals("well over the ceiling")) { blocksCut += 1; }
    }

    hidden function to(next as Number, t as Float, reason as String, closeReason as String?) as Dictionary {
        var previous = phase;
        if (previous == Phase.RUN) {
            closeRun(elapsed(t), closeReason != null ? closeReason : reason);
            traceS = [] as Array<Float>;
            traceHr = [] as Array<Float>;
            traceStartT = t;
        }
        phase = next;
        phaseStartT = t;
        if (next == Phase.RUN) { rep += 1; }
        return { :phase => next, :previous => previous, :reason => reason, :rep => rep };
    }
}
