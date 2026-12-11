# testflight build 18: RESULT: PASS

- commit: fc1019772ae5d4ae15587eb3e746902554faad2a
- branch: claude/iphone-marathon-training-app-d2xxuc
- message: 
- results: upload=success
- run: https://github.com/dgkenn/Codex-playground-/actions/runs/48853250746
- published: 2026-12-11 19:03 UTC

## TestFlight steps  (`testflight/testflight-steps.txt`)
```
build number: 18, version: "0.4.0"
OK   signing key decrypted
OK   certificate + profiles ready
OK   profiles applied to ./PaceCoach.xcodeproj
OK   archived and exported IPA
OK   IPA inspected
OK   uploaded to App Store Connect. Processing takes ~5–30 min, then the build appears in TestFlight
```

## IPA inspection  (`testflight/ipa-inspection.txt`)
```
IPA: PaceCoach.ipa (2.0M)
--- iPhone app: PaceCoach.app
  "CFBundleDisplayName" => "Pace Coach"
  "CFBundleIdentifier" => "com.dgkenn.pacecoach"
  "CFBundleShortVersionString" => "0.4.0"
  "CFBundleVersion" => "18"
  "ITSAppUsesNonExemptEncryption" => false
  "NSHealthShareUsageDescription" => "Pace Coach reads your overnight HRV, resting heart rate and sleep from the watch to judge morning readiness."
  "NSHealthUpdateUsageDescription" => "Pace Coach opens runs on your watch, which saves them as workouts in Health."
entitlements:
{
  "application-identifier" => "H254LB93Z6.com.dgkenn.pacecoach"
  "beta-reports-active" => true
  "com.apple.developer.healthkit" => true
  "com.apple.developer.healthkit.access" => [
  ]
  "com.apple.developer.team-identifier" => "H254LB93Z6"
  "get-task-allow" => false
}
--- watch app: PaceCoachWatch.app
  "CFBundleIdentifier" => "com.dgkenn.pacecoach.watchkitapp"
  "CFBundleShortVersionString" => "0.4.0"
  "CFBundleVersion" => "18"
  "NSHealthShareUsageDescription" => "Pace Coach reads your heart rate and distance during runs to decide when to run and when to walk."
  "NSHealthUpdateUsageDescription" => "Pace Coach saves each run as a workout in Health."
  "NSLocationWhenInUseUsageDescription" => "Pace Coach records your route during runs, to map them on the iPhone."
  "NSMotionUsageDescription" => "Pace Coach reads the barometer to find hills during runs."
  "WKApplication" => true
  "WKBackgroundModes" => [
  "WKCompanionAppBundleIdentifier" => "com.dgkenn.pacecoach"
  "WKRunsIndependentlyOfCompanionApp" => true
entitlements:
{
  "application-identifier" => "H254LB93Z6.com.dgkenn.pacecoach.watchkitapp"
  "beta-reports-active" => true
  "com.apple.developer.healthkit" => true
  "com.apple.developer.healthkit.access" => [
  ]
  "com.apple.developer.team-identifier" => "H254LB93Z6"
  "get-task-allow" => false
}
```

Files: `tools/ci.sh fetch-report` extracts this folder; full logs live next to this file.
