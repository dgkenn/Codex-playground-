# testflight build 79: RESULT: PASS

- commit: ae7f515a8899d855d089bd39b66f9dccc2d81432
- branch: claude/iphone-marathon-training-app-d2xxuc
- message: 
- results: upload=success
- run: https://github.com/dgkenn/Codex-playground-/actions/runs/52178305617
- published: 2026-12-27 22:14 UTC

## TestFlight steps  (`testflight/testflight-steps.txt`)
```
build number: 79, version: "0.15.0"
OK   signing key decrypted
OK   certificate + profiles ready
OK   profiles applied to ./PaceCoach.xcodeproj
OK   archived and exported IPA
OK   IPA inspected
OK   uploaded to App Store Connect. Processing takes ~5–30 min, then the build appears in TestFlight
```

## IPA inspection  (`testflight/ipa-inspection.txt`)
```
IPA: PaceCoach.ipa (7.9M)
--- iPhone app: PaceCoach.app
  "CFBundleDisplayName" => "Zone Two"
  "CFBundleIdentifier" => "com.dgkenn.pacecoach"
  "CFBundleShortVersionString" => "0.15.0"
  "CFBundleVersion" => "79"
  "ITSAppUsesNonExemptEncryption" => false
  "NSBluetoothAlwaysUsageDescription" => "Zone Two reads heart rate from your strap, armband or watch (Garmin, Coros, Polar, Suunto, Whoop, Amazfit) when you run with your iPhone."
  "NSBluetoothPeripheralUsageDescription" => "Zone Two sends your plan to the Zone Two app on your Garmin watch."
  "NSHealthShareUsageDescription" => "Zone Two reads your overnight HRV, resting heart rate and sleep to judge morning readiness, your cardio fitness, and runs other apps saved, so every run counts in your training load."
  "NSHealthUpdateUsageDescription" => "Zone Two opens runs on your watch, which saves them as workouts in Health."
  "NSLocationWhenInUseUsageDescription" => "Zone Two records your route and distance when you run with your iPhone, and finds the weather where you run."
  "NSMotionUsageDescription" => "Zone Two reads your step rate when you run with your iPhone."
  "UIBackgroundModes" => [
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
  "CFBundleInfoDictionaryVersion" => "6.0"
  "CFBundleName" => "PaceCoachWatch"
--
  "CFBundleShortVersionString" => "0.15.0"
  "CFBundleSupportedPlatforms" => [
    0 => "WatchOS"
--
  "CFBundleVersion" => "79"
  "DTCompiler" => "com.apple.compilers.llvm.clang.1_0"
  "DTPlatformBuild" => "23T570"
--
  "NSBluetoothAlwaysUsageDescription" => "Zone Two reads heart rate from your Polar armband during runs."
  "NSHealthShareUsageDescription" => "Zone Two reads your heart rate and distance during runs to decide when to run and when to walk."
  "NSHealthUpdateUsageDescription" => "Zone Two saves each run as a workout in Health."
  "NSLocationWhenInUseUsageDescription" => "Zone Two records your route during runs, to map them on the iPhone."
  "NSMotionUsageDescription" => "Zone Two reads the barometer to find hills and your step rate during runs."
  "UIBackgroundModes" => [
    0 => "audio"
--
  "WKApplication" => true
  "WKBackgroundModes" => [
    0 => "workout-processing"
  ]
  "WKCompanionAppBundleIdentifier" => "com.dgkenn.pacecoach"
  "WKRunsIndependentlyOfCompanionApp" => true
  "WKSupportsLiveActivityLaunchAttributeTypes" => [
  ]
}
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
