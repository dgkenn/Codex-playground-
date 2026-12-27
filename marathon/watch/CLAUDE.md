# Zone Two (iPhone + Apple Watch; formerly Pace Coach): notes for Claude

The native companion to the web run coach in `marathon/tools` (live via Bluefy). The watch runs the
heart-rate-governed run/walk session with taps on the wrist; the iPhone holds the plan and receives
every run, copyable as the web app's compact session JSON (schema_version 2) for the same audits.
Built without a Mac: read the `ios-without-mac` skill (`.claude/skills/ios-without-mac/SKILL.md` at
the repo root) before changing anything.

## Project facts
- Bundle ID: `com.dgkenn.pacecoach` (watch: `com.dgkenn.pacecoach.watchkitapp`) · Apple team `H254LB93Z6` (not in project.yml; CI signs with codemagic's App Store profiles)
- Targets: `PaceCoach` (iOS 17+), `PaceCoachWatch` (watchOS 10+, embedded in the iPhone app), `PaceCoachTests`
- Shared logic: the `CoachCore` Swift package in `Core/` (Linux-testable; a Swift 6.2 toolchain unpacks to /opt in cloud sessions — `tools/ci.sh core-test` finds it)
  - `HrBlocks` — port of `marathon/tools/hr-blocks.js` (the JS is the reference; keep them in step)
  - `RunCoach` — per-second decisions → `Cue`s; `SessionRecorder` → `CompactSession`; `SessionStore`; `RunPlan`; `DiagnosticsLog`
  - `Ladder` / `Progression` — the plan's 12 steps and progression.js (judge, headroom, step rules, talk-test offset); `CoachBook` — the step, limits, talk answers and one verdict per run (the iPhone's coach)
  - `AltitudeGrade` + `HillCues` — barometric grade and climb (watch); `Cue.spoken` — the voice lines
- iPhone: `CoachStore` (book, bundled `App/Resources/plan.json` from the engine, Health readiness, niggles, import/backup) judges arriving watch runs and pushes the new plan; tabs Today, Plan, Runs, Progress, More. `Health` reads overnight HRV/resting HR/sleep and starts the watch app.
- Core v0.4: `Readiness` (readiness.js), `Niggles` (load-watch.js), `Plan` (engine plan model), `Backup` (this app's backup, `WebImport` of the web app's backup/sessions), `RunDisplay` (the run face's logic).
- Watch: `WorkoutManager` (HealthKit workout, altimeter, GPS route, pause), `Voice` (ducks music, then releases it), rating after each run (RPE + talk test), `Outbox` for unsent runs.
- `Shared/` is compiled into both apps: WatchConnectivity (plan both ways, runs watch → phone as file transfers), plan storage, `AppInfo`
- Project file: `project.yml` (XcodeGen). `.xcodeproj`, `Info.plist`, `.entitlements` are generated and gitignored.
- Capabilities: HealthKit on the watch (workout session, heart rate, distance); `WKBackgroundModes: workout-processing`, `UIBackgroundModes: audio`.
- Swift 5 language mode in the app targets (see project.yml).

## This repo is not just this app
- The project lives in `marathon/watch`; the workflows are at the repo root: `.github/workflows/{ios-ci,testflight,asc}.yml`,
  running with `working-directory: marathon/watch` and only for pushes under `marathon/watch/**`.
- `tools/ci.sh` works from this folder (`marathon/watch/tools/ci.sh`); run it from anywhere.
- The repo is **public** (the athlete's choice): the `ci-reports` and `signing` branches are public too (the latter holds only the encrypted certificate key). Keep personal
  health data out of anything CI publishes (demo data only in screenshots; never commit a real session).
- Branch: develop on `claude/iphone-marathon-training-app-d2xxuc`.

## Brand
- Name **Zone Two** (display name only; targets, bundle IDs and the `pacecoach-backup` format keep the old name). App Store Connect's app record name still needs changing (and a trademark/name-availability check before launch).
- Look "Dawn", run by heart: `Shared/Theme.swift` (ink night, coral→gold sunrise heart, sand; SF Rounded titles; `.dawnList()`; `BeatingHeart`). Icon: a sunrise-gradient heart with a heartbeat line, drawn as SVG and rendered with the preinstalled Chromium (Pillow is broken in the container).

## Design rules (the Appllama app-design laws, made ours; tokens in `Shared/Theme.swift`)
- One accent, coral; the sunrise gradient is the brand heart plus one primary action per screen; gold never alone.
- One grey family: `Theme.muted` (never `.secondary`/`.gray` on iPhone screens). Semantic colours mean state only:
  `good`, `caution`, `bad`, `sky` (recovery, walks), `zones`. Charts: coral for the series, sky for comparison.
- Shape lock: capsules for actions and chips, `Theme.Radius.card` 20 / `.tile` 14 / `.bar` 4, continuous corners.
- SF Symbols only, no emoji or sparkles in chrome; numbers rounded + monospaced; one display size per screen.
- Navigation: pushed screens keep the system back and edge swipe; full-screen after a run has an explicit Close.
- Pre-flight before pushing UI: grep for stray `cornerRadius: <number>`, system hues and `.secondary` in App/Sources.
- The Appllama research MCP (mcp.appllama.io) needs the athlete's Appllama account; not connected so far.

## Garmin
- Runs: Garmin Connect → Apple Health → `HealthImport` (More → Garmin explains the toggle; `GarminView`).
- Watch app: `marathon/garmin` (Connect IQ, Monkey C; `Blocks.mc` ports `HrBlocks.swift`, keep in step), built by
  `.github/workflows/garmin.yml` with the SDK manager CLI; needs secrets `GARMIN_USERNAME`/`GARMIN_PASSWORD` (device
  files need a login; the public SDK zip has none), optional `GARMIN_DEVELOPER_KEY`.
- Plan → Garmin: `GarminLink` (Connect IQ Mobile SDK, SPM `garmin/connectiq-companion-app-sdk-ios`, `-ObjC`, URL scheme
  `zonetwo-ciq`, `gcm-ciq` query scheme). More → Garmin → Link opens Garmin Connect to pick the watch; every
  `pushPlan` sends `{ceilingBpm, floorBpm, runMin, reps, walkMin, warmupMin, lagS}`; the Garmin app's `onPhone`
  writes them to its properties. Garmin's workout calendar (Training API) needs Garmin business approval: not built.

## Strava
- `StravaSync` (More → Strava): the athlete's own Strava API app (client ID + secret in the Keychain, callback
  domain `localhost`, redirect `zonetwo://localhost`), OAuth in `webAuthenticationSession`, tokens refreshed,
  watch runs uploaded as TCX (`StravaExport`: a lap per block, HR, GPS, cadence, power, heart-led description),
  automatically after each run; "View on Strava" on the summary. Before launch: a small server to hold the secret.

## Signal quality (heart rate and GPS, 0.14)
- Heart rate: `HrFusion` (armband vs wrist) → `HrCleaner` (spikes held unless the new level holds 5 s; cadence lock
  held ≤ 60 s; 1-D Kalman, band R 4 / wrist R 16; quality 1 / 0.8 / 0.6 settling / 0.4 spike / 0.3 lock) → coach and
  recorder (`hrq` 0–100 per grid point, `stats.hrGoodPct`). Stored runs: `CompactSession.cleanHr` / `.cleaned()`
  (Hampel ±3, cadence lock) — every analysis (Progress, HrLimits drift/max, Power, RouteHeart, exports, Strava,
  the HR chart) reads it, so old and imported runs improve too.
- Beats: `RRClean` = Lipponen & Tarvainen 2019 (as NeuroKit2/Kubios); `Dfa.alpha1` on corrected beats, ≤ 5% corrected;
  dfa rows `[t, hr, α1, artefact %, optical]`; optical armbands (Verity Sense) weigh ×1.7 sd in `HrLimits`.
- GPS: `GpsKalman` (constant velocity, local metres; fixes σ = acc/1.5, Doppler speed + course, χ² 13.8 gate,
  restart after 6 rejects, `still` when no steps + Apple speed < 0.3, `speedHint` from `StrideModel` when no fix 3 s,
  `breakSegment` on resume) → RTS smoother at the finish → route (Douglas–Peucker 2 m) and distance along it.
  `DistanceFusion.combine` weighs the line (1% + 10% × uncovered) against Apple's distance (1.5%) or the iPhone
  pedometer (4%); `reshape` gives the per-second distance its shape; splits interpolated. `stats.gpsCoveragePct`,
  `distanceBy`; the run log says how (`distance … from the …`). Pace: `SpeedFilter` inverse-variance of filter,
  Doppler, Apple and stride speeds. Stride learned per device (`StrideStore`).
- Tests with simulated noisy runs: `SignalQualityTests`. Tune from real runs via Sync for Claude (the log lines
  "heart-rate quality …", "distance … GPS line … watch …").

## On a run: staying on the screen, sound, and the two devices (0.15)
From the athlete's first real run on 0.14 (the face kept leaving the watch; no sounds). No logs reached us, so the
causes below are from the code and Apple's docs; the new `screen`, `ASLEEP`, `SESSION LOST`, `RECOVERY` and `voice` log lines say
which it was next time.
- **No Live Activity during a watch run** (`LiveRun.duringWatchRuns`, off): iOS mirrors it to the watch, where it opens the
  Smart Stack over the run, and an app cannot opt out. The phone shows the run in the app (`CompanionView`) instead.
- **`UIBackgroundModes: audio` on the watch** is required for sound and haptics in a workout with the wrist down (not in
  `WKBackgroundModes`: the upload is refused, error 90362, though the simulator build passes; lint checks it). `Voice`: chime
  (`Chime`, WAV made in Core) then speech; session opened off-main, one retry, closed only when idle; start screen → Test the sound.
- **Journal** (`RunJournal`, Core): every coach input to `run.journal`, flushed every 5 s; `recoverIfNeeded` (on
  `handleActiveWorkoutRecovery`, on launch, and before Start) replays it: < 20 min resume, older ≥ 2 min saved, else dropped.
  Anything new that feeds `RunCoach` or its GPS filter must go through `RunCoach` so it is journaled.
- **Session watchdog**: a session ended from outside is saved and another started when the app is in front.
- **Who does what** (`RunDevices`, `Companion`, Core): watch leads; phone gets `LiveSnapshot` every 5 s, asks for `LiveTrail`
  when it joins late. Cues play on the phone only when it has headphones (or its speaker is switched on), else the watch
  (1.5 s wait). Today's one Start: watch, or after 20 s without an answer this iPhone (10 s countdown). Phone recording along a
  watch run is a silent back-up, speaks after 45 s of silence, dropped if the watch has ≥ 80% of it. Screenshot tag `[shots-companion]`.

## Shipped
- 0.15.0 (79), 27 Dec 2026: the section above (journal and recovery, sound, mid-run companion, one Start). Built and tested in CI; the watch fixes are not yet confirmed on a real run.
- 0.14.0 (73), 13 Dec 2026, with the signal-quality work above: the open coach (Garmin deep dive's five). Promise "never paywalled, always exportable" (`PromiseView`, onboarding).
  Every number explained: `MetricInfo` (how, inputs, confidence from HR coverage and comparison count) → `MetricSheet`
  with its trend, from the run summary. One plan on Garmin (`GarminLink`). Past week 8: `TrainingResponse` (done vs
  planned over 3 weeks, beats per mile, drift, readiness → ×1.05 / hold / ×0.9 on the next weeks, `ResponseCard`);
  race day by heart (`RacePacing`: caps 84/88/91/95% max +2 after halfway, free finish; `RacePlanView` → WorkoutKit).
  Free sharing (`ShareCoachView`): plan as calendar (`PlanCalendar.ics`), week image, CSV, opt-in live tracking via
  ntfy.sh (`LiveTrack`, private random topic, `LiveTrackSender` from the watch's live updates or the phone run).
- 0.13.0 also: any wearable. No-sensor mode (`RunCoach.noSensor` after 60 s without a reading: blocks on the clock, cue `.noSensor`, a `.talkCheck` mid-block, judged by feel `Progression.judgeByFeel`, recorder `governedBy` "time" under 50% HR, route coloured running/walking, summary hides the heart). Run with iPhone (`PhoneRun`, `PhoneRunView`: GPS, any BLE HR sensor via `HeartBand` (now in Shared, with `Voice`), background location/audio/Bluetooth, Live Activity). Strava import (`StravaSync.importRuns`: streams → `HealthImport.session`, via "Strava") for Fitbit/Samsung/Coros/Suunto. Watch: double-tap gesture skips the warm-up (watchOS 11), battery saver GPS. Garmin deep dive: Running USA 2026 Garmin 60% / Apple 25.5%; Runalyze 78% Garmin.
- 0.13.0 (unreleased), runner requests (research: Garmin forums, LetsRun, Strava ideas, HN; Reddit blocks the crawler):
  fuelling reminders (`Fuel`: settings → `RunPlan.fuelEveryMin/StartMin/Grams`, cue `.fuel`, double `.success` haptic; WorkoutKit long runs split into a step per gel via `StructuredWorkout.fuelled`); heat (`Heat`: temp+dew-point °F rule, coolest window; Open-Meteo at the last run's start rounded to 0.1°, no location permission; Today card); treadmill (watch toggle → indoor workout, no GPS/out-and-back, surface "treadmill"; `Treadmill.calibrated` + learned factor applied to new treadmill runs); `Flex` (missed sessions move-or-drop without stacking hard days, ease back after ≥10 days off, re-place the week around unavailable days); shoes (`ShoeBook`, defaults per session type, several per run, wear alerts); exports (`RunExport` GPX/CSV, all-runs CSV); plan shape (`PlanStats` weekly volume, planned vs actual easy %); Live Activity (`Live/` widget extension `com.dgkenn.pacecoach.live`, `LiveRun`; starts on Start on watch, watch `sendLive` every 5 s).
- 0.13.0 (unreleased): set-up from Apple Health. Onboarding step "Bring in your running" (`CoachStore.setUpFromHealth`): six months of runs from any app that writes to Health (imported as sessions, so progress, load, limits and summaries see them; auto-import stays on), age and sex (Health characteristics), latest resting HR, VO2 max; `HistoryAnalysis` reads the last 8 weeks (volume over complete weeks, longest run, continuous minutes, best-effort VDOT floor or VO2 max × 0.85, usual run days and long-run day, observed max HR), suggests a goal and race date (`suggestedWeeks`) and pre-fills every answer. Screenshot tag `[shots-setup]`. Watch on every screen size: `[shots-watch-all]` creates a simulator per size the newest watchOS runtime supports and shoots 9 screens on each (`--watch=start|warmup|run|walk|turn|home|cooldown|controls|rating`) as `watch-<size>mm-<screen>.jpg`.
- 0.12.0 (58), 12 Dec 2026: the map follows the streets: every good GPS fix (±25 m, moved 3 m) with its time (`RouteTrace`, `route_t` in the session), smoothed and simplified (Douglas–Peucker 2 m) at the finish; summary colours, Strava positions and the share card use those times. Demo screenshots run a real out-and-back on public roads (`DemoRoute`, Memorial Drive). Older sparse routes (15 s points) are rebuilt on the iPhone along the streets with Apple Maps walking directions per gap (`RouteSnap`, cached in Application Support, used when ≤ 1.5× the straight line + 30 m).
- 0.11.0 (53), 12 Dec 2026: calmer run face (phase wash, HR that never truncates, one bottom line); strong 2× buzzes on run/walk changes, 3× at cool-down/turnaround; wrist HR fresh 10 s; out-and-back `HomeGuide` (turn soon / turn now, extra blocks included); post-run summary (`RunSummary`, map hero, heart tiles vs 5-run average, zones) shown on arrival; Sync for Claude (`DataSync`, `DataExport`, `zt`, `tools/data.sh`). Screenshot tag `[shots-summary]`.
- 0.10.0 (47), 12 Dec 2026: personal limits (`HrLimits`: prior from age/sex/resting/ability/meds, evidence from talk tests, steady-run drift, DFA-α1 (`Dfa`, chest-strap RR via `HeartBand`), precision-weighted; ceiling = VT1 − ½ SD capped at 87% max; floor = ceiling − block rise, tuned ±2/week; daily readiness −4, luteal +2). `HeartLimitsView` (More → Heart-rate limits); onboarding asks sex/meds (new runners automatic; existing runners keep their hand-set limits until they switch). Screenshot tag `[shots-limits]`.
- 0.9.0 (42), 12 Dec 2026: `PlanOptions` (every customization, all optional/back-compatible); `PlanEditorView` + `PlanOptionsForm` (rebuild from this week via `PlanBuilder.replan`); `SessionPicker` (change/resize/add any day: `Workouts.alternatives`, `TrainingPlan.replace`); holiday weeks; Not feeling 100% (`DayAdjustment`); readiness swaps (`Workouts.easier`); last-week review; fitness/fatigue/form chart; heart icon + `BeatingHeart`, tagline "Run by heart."
- 0.8.0 (38), 12 Dec 2026: `PlanBuilder` (any goal/date/level/days/style/ambition; Daniels paces `Paces.swift`; `StructuredWorkout`); onboarding; dated Plan tab (move/skip/done, workout steps, race predictions, recalibrate); WorkoutKit (`WatchWorkouts`) to the Workout app; rebrand. Screenshot tags `[shots-plan]`, `[shots-onboarding]`.
- 0.7.0 (31), 12 Dec 2026: power-led ease-off (`PowerGuide` fit on the iPhone → `RunPlan.ceilingWatts` → `PowerWatch` in `RunCoach`, cue `.easeOffPower`); runs from other apps via Health (`HealthImport`, `Health.externalRuns`, source "health", not judged); morning brief notifications (`Brief`, `MorningBrief`, More → Morning brief and runs from other apps).
- 0.6.0 (28), 12 Dec 2026: Verity Sense straight to the watch (`HeartBand`, CoreBluetooth 0x180D) fused with the wrist (`HrFusion`, cadence-lock note); pace from Apple running speed → GPS Doppler → distance trace (`SpeedFilter`); cadence + running power recorded (`cad`/`pwr` arrays, stats avgCadence/avgPowerW/hrBandPct); resting HR from Health every 14 days; VO2 max + cardio recovery from Health; Progress: VO2 max, watts per beat, cadence. Not yet verified on a real watch.
- 0.5.0 (24), 12 Dec 2026: Progress (Core `ProgressReport`: beats per mile, walk recovery, drift, pace, load ratio, zones, ladder step, HR coverage, streak, records, headlines) in Fitness / Volume / Records pages; import of the web app's export (`{exported_at, settings, sessions}`) and session lists, false starts dropped, profile taken; automatic backups in Documents/Backups (Files app), restore from More → Backup. `[shots-progress]` screenshots the Progress tab.
- 0.4.0 (18), 11 Dec 2026: Ultra run face (edge-ring interval clock, countdown, zone-coloured HR, live pace); iPhone at web parity: Today, Plan, Runs + import, Progress, More (profile, niggles, readiness from Health, backup); Start on watch.
- 0.3.0, 11 Dec 2026: coach on the phone, voice, hills, route, ratings, charts.
- 0.2.0 (8), 11 Dec 2026: first TestFlight upload (iPhone app + embedded watch app, HealthKit entitlement on the watch).

## The athlete's data: audit and debug without pasting
- The iPhone app (More → Sync for Claude, `DataSync`) uploads runs, `state/coach.json`, the plan, and the phone and
  watch diagnostics logs (crashes/hangs included) to the **private** repo `dgkenn/zone-two-data`, after every run and
  on app open (`DataExport` sets the layout; only changed files go up). Fine-grained token in the iPhone Keychain.
- In a session: attach it (`add_repo dgkenn/zone-two-data`), then `tools/data.sh pull | runs | audit [latest|id] | state | log watch "pattern"`.
  The audit tool is `Core/Sources/zt` (`swift run zt …`); `zt demo <dir>` writes synthetic data for testing it.
- Never copy that data into this public repo.

## Loop
`tools/ci.sh lint` → `tools/ci.sh core-test` → commit (tags: `[test]` `[shots]` `[shots-watch]` `[skip mac]`) → push →
`tools/ci.sh wait` → `tools/ci.sh report`. Ship: `tools/ci.sh testflight`. Crashes: `tools/ci.sh asc crashes`.

## Rules
- Pure logic goes in `Core` with unit tests; Apple-framework code stays thin.
- Log state changes on device-only paths with `DiagnosticsLog.shared.record(category, message)`.
- Credentials: authorized to create, copy and paste this project's API keys (skill's `references/credentials.md`). Never put values in the repo, chat, logs or commits.
- The athlete works from the Claude mobile app: report in a few lines with CI result and build number.

## Credentials (names and locations only, never values)
| Secret | Lives in | Identifiers | Created | Expires |
|---|---|---|---|---|
| App Store Connect API key (Admin) | GitHub secrets `ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_PRIVATE_KEY` (set by the athlete, 2026-12-11) | Key ID: `9FCRBTWST5` · Issuer ID: in the secret only | 2026-12-11 | never (revoke to rotate) |

No `SIGNING_PASSPHRASE` secret: `signing_key.py` derives the encryption key for `cert-key.enc` (public `signing`
branch) from the App Store Connect private key, so the athlete keeps one secret fewer and the blob is guarded by a
256-bit secret. Rotating the API key: delete the `signing` branch, revoke the old Apple Distribution certificate,
`tools/ci.sh asc provision`. (Apple cloud-managed signing was tried first, 11 Dec: it needs a registered device for
the development profile it makes while archiving, and this team has none.)
