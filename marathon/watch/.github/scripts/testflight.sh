#!/bin/bash
# Signs, archives, verifies and uploads the app to TestFlight on the macOS runner (bash 3.2 compatible).
#
# Signing: Apple's cloud-managed certificates. xcodebuild signs with the App Store Connect API key
# (-allowProvisioningUpdates), so Apple holds the distribution certificate and nothing of ours is
# stored: no passphrase, no `signing` branch -- which matters in this public repository. (The
# ios-without-mac skill's default keeps an encrypted certificate key on a branch instead.)
# The Team ID is read from the registered bundle ID (asc.py team), so it needs no secret either.
set -uo pipefail
OUT="${CI_OUT:-ci-out}"; mkdir -p "$OUT"
STEPS="$OUT/testflight-steps.txt"; : > "$STEPS"
PROJECT="$(ls -d ./*.xcodeproj 2>/dev/null | head -n 1)"
: "${BUNDLE_ID:?}" "${SCHEME:?}"
step() { echo "== $*"; echo "OK   $*" >> "$STEPS"; }
fail() { echo "FAIL $*" >> "$STEPS"; echo "::error::$*"; rm -f "${KEY:-}"; exit 1; }
errors_from() { # log name
  grep -E ': (fatal )?error: |^error: |^xcodebuild: error|No profiles|Provisioning profile|requires a provisioning profile|doesn.t (include|match)|Signing for|entitlement|No Accounts|not authorized|Cloud signing|certificate' "$1" \
    | sed "s#$(pwd)/##g" | awk '!seen[$0]++' | head -n 80 > "$OUT/$2-errors.txt"
  [ -s "$OUT/$2-errors.txt" ] || tail -n 80 "$1" > "$OUT/$2-errors.txt"
}

echo "build number: ${BUILD_NUMBER:-?}, version: $(grep -E '^ *MARKETING_VERSION:' project.yml | head -n1 | sed 's/.*: *//')" >> "$STEPS"
for v in ASC_KEY_ID ASC_ISSUER_ID ASC_PRIVATE_KEY; do
  [ -n "${!v:-}" ] || fail "missing secret $v (Settings → Secrets and variables → Actions)"
done

KEY="$RUNNER_TEMP/AuthKey_${ASC_KEY_ID}.p8"
printf '%s\n' "$ASC_PRIVATE_KEY" | sed 's/\\n/\n/g' > "$KEY"
AUTH=(-allowProvisioningUpdates -authenticationKeyPath "$KEY" -authenticationKeyID "$ASC_KEY_ID" -authenticationKeyIssuerID "$ASC_ISSUER_ID")

TEAM_ID="${TEAM_ID:-}"
if [ -z "$TEAM_ID" ]; then
  TEAM_ID="$(python3 .github/scripts/asc.py team --bundle-id "$BUNDLE_ID" --out "$OUT" 2> "$OUT/team-errors.txt")" \
    || fail "Team ID lookup (see team-errors.txt; run \`tools/ci.sh asc provision\` if the bundle ID is not registered)"
fi
step "team $TEAM_ID"

xcodebuild archive -project "$PROJECT" -scheme "$SCHEME" -configuration Release \
  -destination 'generic/platform=iOS' -archivePath build/App.xcarchive \
  -skipMacroValidation -skipPackagePluginValidation \
  "${AUTH[@]}" DEVELOPMENT_TEAM="$TEAM_ID" CODE_SIGN_STYLE=Automatic > "$OUT/archive.log" 2>&1 \
  || { errors_from "$OUT/archive.log" archive; fail "archive (see archive-errors.txt)"; }
step "archived (cloud-signed)"

cat > build/ExportOptions.plist <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>method</key><string>app-store-connect</string>
  <key>destination</key><string>export</string>
  <key>signingStyle</key><string>automatic</string>
  <key>teamID</key><string>$TEAM_ID</string>
  <key>manageAppVersionAndBuildNumber</key><false/>
  <key>uploadSymbols</key><true/>
</dict></plist>
PLIST
rm -rf build/ios/ipa
xcodebuild -exportArchive -archivePath build/App.xcarchive -exportOptionsPlist build/ExportOptions.plist \
  -exportPath build/ios/ipa "${AUTH[@]}" > "$OUT/export.log" 2>&1 \
  || { errors_from "$OUT/export.log" export; fail "export (see export-errors.txt)"; }
step "exported IPA"

bash .github/scripts/xc.sh verify-ipa > /dev/null || fail "IPA verification (see ipa-inspection.txt)"
step "IPA inspected"

IPA="$(ls build/ios/ipa/*.ipa | head -n 1)"
app-store-connect publish --path "$IPA" > "$OUT/upload.log" 2>&1
code=$?
rm -f "$KEY"
if [ $code -ne 0 ]; then
  grep -E "ITMS-|ERROR|Error|error" "$OUT/upload.log" | awk '!seen[$0]++' | head -n 40 > "$OUT/upload-errors.txt"
  fail "upload to App Store Connect (see upload-errors.txt)"
fi
step "uploaded to App Store Connect. Processing takes ~5–30 min, then the build appears in TestFlight"
