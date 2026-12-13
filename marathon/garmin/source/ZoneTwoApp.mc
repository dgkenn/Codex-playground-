// Zone Two on Garmin: the heart-rate-led run/walk coach, recorded as a real Garmin run.
//
// Press START: a walk warm-up, then run blocks that end at the ceiling (or the block length), walks
// that end when heart rate is back at the floor, extra blocks for any the ceiling cut short, and a
// cool-down. Two strong buzzes at every run/walk change, three for the cool-down, a short one as heart
// rate nears the ceiling. Every block is a lap, so Garmin Connect shows the blocks; the run syncs to
// Garmin Connect, and from there to Apple Health and Strava, where the Zone Two iPhone app picks it up.
//
// Buttons: START pause/resume · BACK during the warm-up skips it · BACK while paused saves ·
// MENU (hold UP) save or discard. The plan comes from the app's settings in Garmin Connect.

import Toybox.Activity;
import Toybox.ActivityRecording;
import Toybox.Application;
import Toybox.Attention;
import Toybox.Communications;
import Toybox.Lang;
import Toybox.Position;
import Toybox.Sensor;
import Toybox.System;
import Toybox.Timer;
import Toybox.WatchUi;

class ZoneTwoApp extends Application.AppBase {
    var coach as Coach?;

    function initialize() { AppBase.initialize(); }

    function onStart(state as Dictionary?) as Void {
        Sensor.setEnabledSensors([Sensor.SENSOR_HEARTRATE] as Array<Sensor.SensorType>);
        Position.enableLocationEvents(Position.LOCATION_CONTINUOUS, method(:onPosition));
        // The Zone Two iPhone app sends the plan whenever it changes (Connect IQ Mobile SDK).
        Communications.registerForPhoneAppMessages(method(:onPhone));
    }

    // {ceilingBpm, floorBpm, runMin, reps, walkMin, warmupMin, lagS} from the phone → the app settings.
    function onPhone(msg as Communications.PhoneAppMessage) as Void {
        var d = msg.data;
        if (!(d instanceof Dictionary)) { return; }
        var floats = ["runMin", "walkMin"] as Array<String>;
        var numbers = ["ceilingBpm", "floorBpm", "reps", "warmupMin", "lagS"] as Array<String>;
        for (var i = 0; i < floats.size(); i++) {
            var v = (d as Dictionary).get(floats[i]);
            if (v instanceof Number || v instanceof Float || v instanceof Double) { Application.Properties.setValue(floats[i], (v as Numeric).toFloat()); }
        }
        for (var j = 0; j < numbers.size(); j++) {
            var n = (d as Dictionary).get(numbers[j]);
            if (n instanceof Number || n instanceof Float || n instanceof Double) { Application.Properties.setValue(numbers[j], (n as Numeric).toNumber()); }
        }
        onSettingsChanged();
    }

    function onStop(state as Dictionary?) as Void {
        Position.enableLocationEvents(Position.LOCATION_DISABLE, method(:onPosition));
        if (coach != null) { (coach as Coach).stopTimer(); }
    }

    function onPosition(info as Position.Info) as Void {}

    function getInitialView() as [WatchUi.Views] or [WatchUi.Views, WatchUi.InputDelegates] {
        coach = new Coach();
        var view = new RunView(coach as Coach);
        return [view, new RunDelegate(coach as Coach)];
    }

    function onSettingsChanged() as Void {
        if (coach != null && !(coach as Coach).started) { (coach as Coach).loadPlan(); WatchUi.requestUpdate(); }
    }
}

// The plan, the session and the per-second loop.
class Coach {
    var blocks as Blocks?;
    var session as ActivityRecording.Session?;
    var timer as Timer.Timer?;
    var started as Boolean = false;
    var paused as Boolean = false;
    var finished as Boolean = false;
    var t as Float = 0.0;
    var hr as Number? = null;
    var distanceM as Float = 0.0;
    var speedMps as Float? = null;
    var easedThisBlock as Boolean = false;
    var banner as String? = null;
    var bannerUntil as Float = 0.0;

    var ceiling as Float = 165.0;
    var floor as Float = 133.0;
    var runMin as Float = 4.0;
    var walkMin as Float = 2.0;
    var reps as Number = 5;
    var warmupMin as Float = 5.0;
    var lagS as Float = 10.0;

    function initialize() { loadPlan(); }

    hidden function prop(key as String, fallback as Numeric) as Float {
        var v = Application.Properties.getValue(key);
        return v == null ? fallback.toFloat() : (v as Numeric).toFloat();
    }

    function loadPlan() as Void {
        ceiling = prop("ceilingBpm", 165);
        floor = prop("floorBpm", 133);
        runMin = prop("runMin", 4.0);
        walkMin = prop("walkMin", 2.0);
        reps = prop("reps", 5).toNumber();
        warmupMin = prop("warmupMin", 5);
        lagS = prop("lagS", 10);
    }

    function summary() as String {
        var r = runMin == runMin.toNumber() ? runMin.toNumber().toString() : runMin.format("%.1f");
        return reps + " x " + r + " min  " + ceiling.toNumber() + "/" + floor.toNumber();
    }

    function start() as Void {
        if (started) { return; }
        loadPlan();
        blocks = new Blocks(ceiling, floor, runMin, walkMin, reps, warmupMin, lagS);
        session = ActivityRecording.createSession({ :name => "Zone Two", :sport => Activity.SPORT_RUNNING });
        (session as ActivityRecording.Session).start();
        started = true;
        buzz(1);
        if (warmupMin > 0.0) { say("Walk " + warmupMin.toNumber() + " min to warm up"); }
        timer = new Timer.Timer();
        (timer as Timer.Timer).start(method(:tick), 1000, true);
    }

    function togglePause() as Void {
        if (!started || finished) { return; }
        var s = session as ActivityRecording.Session;
        paused = !paused;
        if (paused) { s.stop(); say("Paused"); } else { s.start(); say("Resumed"); }
        buzz(1);
        WatchUi.requestUpdate();
    }

    function skipWarmup() as Boolean {
        if (blocks == null || paused) { return false; }
        var ok = (blocks as Blocks).skipWarmup();
        if (ok) { say("Warm-up skipped"); }
        return ok;
    }

    function stopTimer() as Void {
        if (timer != null) { (timer as Timer.Timer).stop(); timer = null; }
    }

    function finish(save as Boolean) as Void {
        if (!started || finished) { return; }
        stopTimer();
        finished = true;
        if (blocks != null) { (blocks as Blocks).finish(t); }
        var s = session as ActivityRecording.Session;
        if (s.isRecording()) { s.stop(); }
        if (save) { s.save(); buzz(2); } else { s.discard(); }
        session = null;
        WatchUi.requestUpdate();
    }

    function tick() as Void {
        if (paused || finished || blocks == null) { return; }
        t += 1.0;
        var b = blocks as Blocks;
        var info = Activity.getActivityInfo();
        hr = null;
        if (info != null) {
            if (info.currentHeartRate != null) { hr = info.currentHeartRate as Number; }
            if (info.elapsedDistance != null) { distanceM = (info.elapsedDistance as Float); }
            speedMps = info.currentSpeed as Float?;
        }
        var tr = b.update(t, hr == null ? null : (hr as Number).toFloat());
        if (tr != null) {
            easedThisBlock = false;
            var next = tr[:phase] as Number;
            var rep = tr[:rep] as Number;
            if (session != null) { (session as ActivityRecording.Session).addLap(); }
            if (next == Phase.RUN) {
                buzz(2);
                say(rep > reps ? "Run - extra block " + (rep - reps) : "Run - block " + rep + " of " + reps);
            } else if (next == Phase.WALK) {
                buzz(2);
                say("Walk - recover");
            } else if (next == Phase.COOLDOWN) {
                buzz(3);
                say("Cool-down - walk it in");
            }
        }
        // A heads-up just under the ceiling, once a block.
        if (b.phase == Phase.RUN && !easedThisBlock && hr != null && b.hrAhead != null
            && (b.hrAhead as Float) >= ceiling - 5.0 && (b.hrAhead as Float) < ceiling) {
            easedThisBlock = true;
            buzz(1);
            say("Ease off");
        }
        WatchUi.requestUpdate();
    }

    hidden function say(text as String) as Void {
        banner = text;
        bannerUntil = t + 4.0;
    }

    // Strong buzzes: two for run/walk, three for the cool-down, one for a heads-up.
    function buzz(times as Number) as Void {
        if (!(Attention has :vibrate)) { return; }
        var p = [] as Array<Attention.VibeProfile>;
        for (var i = 0; i < times; i++) {
            if (i > 0) { p.add(new Attention.VibeProfile(0, 250)); }
            p.add(new Attention.VibeProfile(100, 450));
        }
        Attention.vibrate(p);
        if (times >= 2 && Attention has :playTone) { Attention.playTone(Attention.TONE_LAP); }
    }

    // Seconds into the current block, and how far through it (0-1).
    function blockClock() as Float {
        return blocks == null ? 0.0 : (blocks as Blocks).elapsed(t);
    }

    function blockTarget() as Float {
        if (blocks == null) { return warmupMin * 60.0; }
        var p = (blocks as Blocks).phase;
        if (p == Phase.RUN) { return runMin * 60.0; }
        if (p == Phase.WALK) { return walkMin * 60.0; }
        if (p == Phase.WARMUP) { return warmupMin * 60.0; }
        return 300.0;
    }
}

class RunDelegate extends WatchUi.BehaviorDelegate {
    var coach as Coach;

    function initialize(c as Coach) {
        BehaviorDelegate.initialize();
        coach = c;
    }

    // START (or a tap): start, then pause and resume.
    function onSelect() as Boolean {
        if (coach.finished) { System.exit(); }
        if (!coach.started) { coach.start(); } else { coach.togglePause(); }
        return true;
    }

    // BACK: skip the warm-up; save when paused; leave before starting.
    function onBack() as Boolean {
        if (!coach.started || coach.finished) { return false; }
        if (coach.paused) { coach.finish(true); return true; }
        coach.skipWarmup();
        return true;
    }

    function onMenu() as Boolean {
        if (!coach.started || coach.finished) { return false; }
        var menu = new WatchUi.Menu2({ :title => "Zone Two" });
        menu.addItem(new WatchUi.MenuItem("Save run", null, :save, null));
        menu.addItem(new WatchUi.MenuItem(coach.paused ? "Resume" : "Pause", null, :pause, null));
        menu.addItem(new WatchUi.MenuItem("Discard", null, :discard, null));
        WatchUi.pushView(menu, new RunMenuDelegate(coach), WatchUi.SLIDE_UP);
        return true;
    }
}

class RunMenuDelegate extends WatchUi.Menu2InputDelegate {
    var coach as Coach;

    function initialize(c as Coach) {
        Menu2InputDelegate.initialize();
        coach = c;
    }

    function onSelect(item as WatchUi.MenuItem) as Void {
        var id = item.getId();
        WatchUi.popView(WatchUi.SLIDE_DOWN);
        if (id == :save) { coach.finish(true); }
        else if (id == :pause) { coach.togglePause(); }
        else if (id == :discard) { coach.finish(false); }
    }
}
