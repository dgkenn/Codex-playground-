# Zone Two for Garmin

The heart-rate-led run/walk coach as a Connect IQ watch app. `source/Blocks.mc` is a line-for-line
port of `watch/Core/Sources/CoachCore/HrBlocks.swift` (keep them in step). Each block is a Garmin
lap; the run is saved as a normal Garmin run, syncs to Garmin Connect, then to Apple Health, where
the Zone Two iPhone app imports it.

- Buttons: START start / pause / resume · BACK skips the warm-up, or saves when paused · MENU save, pause, discard.
- The plan lives in the app's settings (Garmin Connect → your watch → Activities & Apps → Zone Two →
  Settings). The iPhone app shows the numbers (More → Garmin).

## Build
CI (`.github/workflows/garmin.yml`) builds every device in `manifest.xml`. It needs a free Garmin
developer account and repository secrets `GARMIN_USERNAME` / `GARMIN_PASSWORD` (the SDK manager
downloads device files only after login), and optionally `GARMIN_DEVELOPER_KEY` (base64 DER RSA key)
so store builds keep one signing key. Artifact `zone-two-garmin`: `ZoneTwo-<device>.prg` per watch,
`ZoneTwo.iq` for the Connect IQ Store.

## Install
- Sideload: plug the watch into a computer and copy `ZoneTwo-<your watch>.prg` into `GARMIN/APPS`.
- Store: upload `ZoneTwo.iq` at apps.garmin.com (developer account); a beta listing can be private.

## Next
Send the plan to the watch and runs back to the iPhone directly with Garmin's Connect IQ mobile SDK
(iOS), instead of settings and Apple Health.
