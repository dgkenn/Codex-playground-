# Pace Coach (iPhone + Apple Watch): notes for Claude

The native companion to the web run coach in `marathon/tools` (live via Bluefy). The watch runs the
heart-rate-governed run/walk session with taps on the wrist; the iPhone holds the plan and receives
every run, copyable as the web app's compact session JSON (schema_version 2) for the same audits.
Built without a Mac: read the `ios-without-mac` skill (`.claude/skills/ios-without-mac/SKILL.md` at
the repo root) before changing anything.

## Project facts
- Bundle ID: `com.dgkenn.pacecoach` (watch: `com.dgkenn.pacecoach.watchkitapp`) · Apple team: not yet in project.yml (signing is by the API key in CI)
- Targets: `PaceCoach` (iOS 17+), `PaceCoachWatch` (watchOS 10+, embedded in the iPhone app), `PaceCoachTests`
- Shared logic: the `CoachCore` Swift package in `Core/` (Linux-testable; a Swift 6.2 toolchain unpacks to /opt in cloud sessions — `tools/ci.sh core-test` finds it)
  - `HrBlocks` — port of `marathon/tools/hr-blocks.js` (the JS is the reference; keep them in step)
  - `RunCoach` — per-second decisions → `Cue`s; `SessionRecorder` → `CompactSession`; `SessionStore`; `RunPlan`; `DiagnosticsLog`
- `Shared/` is compiled into both apps: WatchConnectivity (plan both ways, runs watch → phone as file transfers), plan storage, `AppInfo`
- Project file: `project.yml` (XcodeGen). `.xcodeproj`, `Info.plist`, `.entitlements` are generated and gitignored.
- Capabilities: HealthKit on the watch (workout session, heart rate, distance); `WKBackgroundModes: workout-processing`.
- Swift 5 language mode in the app targets (see project.yml).

## This repo is not just this app
- The project lives in `marathon/watch`; the workflows are at the repo root: `.github/workflows/{ios-ci,testflight,asc}.yml`,
  running with `working-directory: marathon/watch` and only for pushes under `marathon/watch/**`.
- `tools/ci.sh` works from this folder (`marathon/watch/tools/ci.sh`); run it from anywhere.
- The repo is **public** (the athlete's choice): the `ci-reports` branch is public too. Keep personal
  health data out of anything CI publishes (demo data only in screenshots; never commit a real session).
- Branch: develop on `claude/iphone-marathon-training-app-d2xxuc`.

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

No `SIGNING_PASSPHRASE` and no `signing` branch: TestFlight builds use Apple's cloud-managed signing with the API
key (`.github/scripts/testflight.sh`), a deliberate change from the skill's default because this repo is public.
The Team ID comes from the registered bundle ID (`asc.py team`).
