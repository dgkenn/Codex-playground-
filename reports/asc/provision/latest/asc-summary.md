## Provisioning
- bundle ID `com.dgkenn.pacecoach` already registered
  - capability HealthKit enabled
- bundle ID `com.dgkenn.pacecoach.watchkitapp` already registered
  - capability HealthKit enabled
- signing key: generated and stored (encrypted) on the new `signing` branch

Next: create the app record in App Store Connect (Apps → + → New App, bundle ID `com.dgkenn.pacecoach`), then `tools/ci.sh testflight`.
