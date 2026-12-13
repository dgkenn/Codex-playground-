## Provisioning
- bundle ID `com.dgkenn.pacecoach` already registered
  - capability HealthKit enabled
- bundle ID `com.dgkenn.pacecoach.watchkitapp` already registered
  - capability HealthKit enabled
- registered bundle ID `com.dgkenn.pacecoach.live`
  - capability HealthKit enabled
- signing key: already stored on the `signing` branch (kept as is)

Next: create the app record in App Store Connect (Apps → + → New App, bundle ID `com.dgkenn.pacecoach`), then `tools/ci.sh testflight`.
