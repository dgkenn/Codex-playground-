# asc provision: RESULT: PASS

- commit: 4c82fe324fea15d8a71aee1cfb574c986fcc27e2
- branch: claude/iphone-marathon-training-app-d2xxuc
- message: TestFlight: the skill's certificate-key signing, passphrase derived from the API key [skip mac] [asc:provision]
- results: asc=success
- run: https://github.com/dgkenn/Codex-playground-/actions/runs/48814258213
- published: 2026-12-11 15:30 UTC

## Provisioning
- bundle ID `com.dgkenn.pacecoach` already registered
  - capability HealthKit enabled
- bundle ID `com.dgkenn.pacecoach.watchkitapp` already registered
  - capability HealthKit enabled
- signing key: generated and stored (encrypted) on the new `signing` branch

Next: create the app record in App Store Connect (Apps → + → New App, bundle ID `com.dgkenn.pacecoach`), then `tools/ci.sh testflight`.

Files: `tools/ci.sh fetch-report` extracts this folder; full logs live next to this file.
