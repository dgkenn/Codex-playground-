# asc provision: RESULT: PASS

- commit: 64b97b2506a035740acb5caaaf529b978b480b29
- branch: claude/iphone-marathon-training-app-d2xxuc
- message: Live Activity: the run on the lock screen and Dynamic Island, fed by the watch; register the extension's bundle ID [test] [asc:provision]
- results: asc=success
- run: https://github.com/dgkenn/Codex-playground-/actions/runs/49041103481
- published: 2026-12-12 23:37 UTC

## Provisioning
- bundle ID `com.dgkenn.pacecoach` already registered
  - capability HealthKit enabled
- bundle ID `com.dgkenn.pacecoach.watchkitapp` already registered
  - capability HealthKit enabled
- registered bundle ID `com.dgkenn.pacecoach.live`
  - capability HealthKit enabled
- signing key: already stored on the `signing` branch (kept as is)

Next: create the app record in App Store Connect (Apps → + → New App, bundle ID `com.dgkenn.pacecoach`), then `tools/ci.sh testflight`.

Files: `tools/ci.sh fetch-report` extracts this folder; full logs live next to this file.
