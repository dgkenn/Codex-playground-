// The run screen, the same three things as the Apple Watch face, in order of importance:
//   1. what we are doing (the phase word in its colour, a ring round the edge for the block) and the block clock;
//   2. heart rate, as big as the screen allows, coloured by where it sits against the limits,
//      with the one limit that matters now under it;
//   3. pace and distance at the bottom.
// Before the start: the plan and "START to run".

import Toybox.Graphics;
import Toybox.Lang;
import Toybox.System;
import Toybox.WatchUi;

module Palette {
    const CORAL = 0xFF6A4D;
    const GOOD = 0x2FBF8A;     // run
    const SKY = 0x7DA8FF;      // walk, recovered
    const CAUTION = 0xF2A93B;  // warm-up, near the ceiling, paused
    const BAD = 0xED3373;      // over the ceiling
    const LAVENDER = 0x9C9CFF; // cool-down
    const SAND = 0xF3E4D3;
    const MUTED = 0x9AA3BD;
}

class RunView extends WatchUi.View {
    var coach as Coach;

    function initialize(c as Coach) {
        View.initialize();
        coach = c;
    }

    function onUpdate(dc as Graphics.Dc) as Void {
        var w = dc.getWidth(), h = dc.getHeight(), cx = w / 2;
        dc.setColor(Graphics.COLOR_BLACK, Graphics.COLOR_BLACK);
        dc.clear();
        if (!coach.started) { drawReady(dc, w, h, cx); return; }
        if (coach.finished) { drawDone(dc, w, h, cx); return; }

        var b = coach.blocks as Blocks;
        var tone = toneColor(b.phase);
        drawRing(dc, w, h, tone);

        // 1. Phase and block clock.
        var word = coach.paused ? "PAUSED" : phaseWord(b.phase);
        var rep = repText(b);
        dc.setColor(tone, Graphics.COLOR_TRANSPARENT);
        dc.drawText(cx, (h * 0.13).toNumber(), Graphics.FONT_SMALL, rep.length() > 0 ? word + "  " + rep : word, Graphics.TEXT_JUSTIFY_CENTER);
        dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
        dc.drawText(cx, (h * 0.24).toNumber(), Graphics.FONT_NUMBER_MILD, clock(coach.blockClock()), Graphics.TEXT_JUSTIFY_CENTER);

        // 2. Heart rate and the limit that matters now.
        var hrText = coach.hr == null ? "--" : (coach.hr as Number).toString();
        dc.setColor(zoneColor(b), Graphics.COLOR_TRANSPARENT);
        dc.drawText(cx, (h * 0.53).toNumber(), Graphics.FONT_NUMBER_THAI_HOT, hrText, Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
        dc.setColor(Palette.MUTED, Graphics.COLOR_TRANSPARENT);
        var line = coach.banner != null && coach.t < coach.bannerUntil ? coach.banner as String : limitLine(b);
        dc.drawText(cx, (h * 0.68).toNumber(), Graphics.FONT_XTINY, line, Graphics.TEXT_JUSTIFY_CENTER);

        // 3. Pace and distance.
        dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
        dc.drawText(cx, (h * 0.78).toNumber(), Graphics.FONT_TINY, pace() + "   " + distance(), Graphics.TEXT_JUSTIFY_CENTER);
    }

    hidden function drawReady(dc as Graphics.Dc, w as Number, h as Number, cx as Number) as Void {
        dc.setColor(Palette.CORAL, Graphics.COLOR_TRANSPARENT);
        dc.drawText(cx, (h * 0.18).toNumber(), Graphics.FONT_MEDIUM, "Zone Two", Graphics.TEXT_JUSTIFY_CENTER);
        dc.setColor(Palette.SAND, Graphics.COLOR_TRANSPARENT);
        dc.drawText(cx, (h * 0.38).toNumber(), Graphics.FONT_SMALL, coach.summary(), Graphics.TEXT_JUSTIFY_CENTER);
        dc.setColor(Palette.MUTED, Graphics.COLOR_TRANSPARENT);
        var warm = coach.warmupMin > 0.0 ? "warm-up " + coach.warmupMin.toNumber() + " min, " : "";
        dc.drawText(cx, (h * 0.52).toNumber(), Graphics.FONT_XTINY, warm + "walks to " + coach.floor.toNumber(), Graphics.TEXT_JUSTIFY_CENTER);
        var hr = coach.hr;
        var info = Toybox.Activity.getActivityInfo();
        if (info != null && info.currentHeartRate != null) { hr = info.currentHeartRate as Number; }
        dc.setColor(Palette.CORAL, Graphics.COLOR_TRANSPARENT);
        dc.drawText(cx, (h * 0.62).toNumber(), Graphics.FONT_TINY, hr == null ? "finding heart rate" : "heart rate " + hr, Graphics.TEXT_JUSTIFY_CENTER);
        dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
        dc.drawText(cx, (h * 0.76).toNumber(), Graphics.FONT_SMALL, "START to run", Graphics.TEXT_JUSTIFY_CENTER);
    }

    hidden function drawDone(dc as Graphics.Dc, w as Number, h as Number, cx as Number) as Void {
        var b = coach.blocks as Blocks;
        dc.setColor(Palette.CORAL, Graphics.COLOR_TRANSPARENT);
        dc.drawText(cx, (h * 0.2).toNumber(), Graphics.FONT_MEDIUM, "Run saved", Graphics.TEXT_JUSTIFY_CENTER);
        dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
        dc.drawText(cx, (h * 0.38).toNumber(), Graphics.FONT_SMALL, b.blocksFull + " of " + b.runBlocks + " blocks full", Graphics.TEXT_JUSTIFY_CENTER);
        dc.drawText(cx, (h * 0.5).toNumber(), Graphics.FONT_SMALL, (b.ranS / 60).toNumber() + " min running", Graphics.TEXT_JUSTIFY_CENTER);
        dc.drawText(cx, (h * 0.62).toNumber(), Graphics.FONT_SMALL, distance(), Graphics.TEXT_JUSTIFY_CENTER);
        dc.setColor(Palette.MUTED, Graphics.COLOR_TRANSPARENT);
        dc.drawText(cx, (h * 0.76).toNumber(), Graphics.FONT_XTINY, "Syncs to Garmin Connect", Graphics.TEXT_JUSTIFY_CENTER);
    }

    // The block's progress as a ring round the edge, clockwise from 12 o'clock.
    hidden function drawRing(dc as Graphics.Dc, w as Number, h as Number, color as Number) as Void {
        var target = coach.blockTarget();
        var p = target > 0.0 ? coach.blockClock() / target : 0.0;
        if (p > 1.0) { p = 1.0; }
        var pen = (w * 0.035).toNumber();
        if (pen < 4) { pen = 4; }
        var r = (w < h ? w : h) / 2 - pen / 2 - 1;
        dc.setPenWidth(pen);
        dc.setColor(0x222222, Graphics.COLOR_TRANSPARENT);
        dc.drawCircle(w / 2, h / 2, r);
        if (p > 0.005) {
            dc.setColor(color, Graphics.COLOR_TRANSPARENT);
            if (p >= 0.999) { dc.drawCircle(w / 2, h / 2, r); }
            else { dc.drawArc(w / 2, h / 2, r, Graphics.ARC_CLOCKWISE, 90, (90 - 360 * p).toNumber()); }
        }
        dc.setPenWidth(1);
    }

    hidden function phaseWord(p as Number) as String {
        if (p == Phase.RUN) { return "RUN"; }
        if (p == Phase.WALK) { return "WALK"; }
        if (p == Phase.WARMUP) { return "WARM"; }
        return "DONE";
    }

    hidden function repText(b as Blocks) as String {
        if (b.phase == Phase.RUN) { return b.rep > b.reps ? "+" + (b.rep - b.reps) : b.rep + "/" + b.reps; }
        if (b.phase == Phase.WALK) { return "> " + (b.rep + 1); }
        return "";
    }

    hidden function toneColor(p as Number) as Number {
        if (coach.paused) { return Palette.CAUTION; }
        if (p == Phase.RUN) { return Palette.GOOD; }
        if (p == Phase.WALK) { return Palette.SKY; }
        if (p == Phase.WARMUP) { return Palette.CAUTION; }
        return Palette.LAVENDER;
    }

    // White in the band, blue once recovered, amber near the ceiling, pink over it.
    hidden function zoneColor(b as Blocks) as Number {
        if (coach.hr == null) { return Palette.MUTED; }
        var hr = (coach.hr as Number).toFloat();
        if (hr > coach.ceiling) { return Palette.BAD; }
        if (hr >= coach.ceiling - 5.0) { return Palette.CAUTION; }
        if (hr <= coach.floor) { return Palette.SKY; }
        return Graphics.COLOR_WHITE;
    }

    hidden function limitLine(b as Blocks) as String {
        if (b.phase == Phase.RUN) { return "ceiling " + coach.ceiling.toNumber(); }
        if (b.phase == Phase.WALK) { return "run again at " + coach.floor.toNumber(); }
        if (b.phase == Phase.WARMUP) { return "walk - BACK skips"; }
        return "walk it home, then save";
    }

    hidden function clock(s as Float) as String {
        var n = s.toNumber();
        if (n < 0) { n = 0; }
        return (n / 60) + ":" + (n % 60).format("%02d");
    }

    hidden function miles() as Boolean {
        return System.getDeviceSettings().distanceUnits == System.UNIT_STATUTE;
    }

    hidden function pace() as String {
        var v = coach.speedMps;
        if (v == null || (v as Float) < 0.5) { return "--:--"; }
        var per = (miles() ? 1609.344 : 1000.0) / (v as Float);
        return clock(per) + (miles() ? "/mi" : "/km");
    }

    hidden function distance() as String {
        var d = coach.distanceM / (miles() ? 1609.344 : 1000.0);
        return d.format("%.2f") + (miles() ? " mi" : " km");
    }
}
