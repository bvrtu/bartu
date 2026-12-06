#!/bin/bash
# Builds a distributable release: archive → Developer ID export → verify →
# DMG → notarize + staple → (appcast, once Sparkle is integrated).
#
#   scripts/release.sh [--skip-notarize] [--allow-dirty]
#
# Output: dist/<version>/  (Bartu.app, .dmg, checksums)
#
# Needs:
#   - a "Developer ID Application" certificate in the login Keychain
#   - the Developer ID provisioning profile for com.bartuerdem.Bartu that
#     authorizes WeatherKit (docs/WEATHERKIT_SETUP.md), at
#     signing/Bartu_Developer_ID.provisionprofile (git-ignored) or given
#     with DEVELOPER_ID_PROFILE=/path/to/profile. It is embedded as
#     Contents/embedded.provisionprofile before the final signature.
#   - for notarization, a notarytool Keychain profile (never credentials in
#     the repo):  xcrun notarytool store-credentials notch-notary ...
#     then  NOTARY_PROFILE=notch-notary scripts/release.sh
# See docs/RELEASE_PIPELINE.md.
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$(pwd)"

SKIP_NOTARIZE=0
ALLOW_DIRTY=0
for argument in "$@"; do
  case "$argument" in
    --skip-notarize) SKIP_NOTARIZE=1 ;;
    --allow-dirty) ALLOW_DIRTY=1 ;;
    *) echo "unknown option: $argument" >&2; exit 64 ;;
  esac
done

unset DEVELOPER_DIR
APP_NAME="Bartu"
VERSION="$(grep -E '^\s*MARKETING_VERSION:' project.yml | head -1 | sed -E 's/.*"(.*)".*/\1/')"
BUILD="$(grep -E '^\s*CURRENT_PROJECT_VERSION:' project.yml | head -1 | sed -E 's/.*"(.*)".*/\1/')"
# Team: $TEAM, or the one in Config/Local.xcconfig (git-ignored).
TEAM="${TEAM:-$(grep -E '^\s*DEVELOPMENT_TEAM\s*=' Config/Local.xcconfig 2>/dev/null | head -1 | sed -E 's/.*=//' | tr -d '[:space:]')}"
[ -n "$TEAM" ] || { echo "Set TEAM=<your team id> or DEVELOPMENT_TEAM in Config/Local.xcconfig." >&2; exit 1; }
BUNDLE_ID="com.bartuerdem.Bartu"
PROFILE="${DEVELOPER_ID_PROFILE:-$ROOT/signing/Bartu_Developer_ID.provisionprofile}"
OUT="$ROOT/dist/$VERSION"
WORK="$ROOT/build/release"

step() { printf '\n▸ %s\n' "$*"; }

# 1. Preflight -------------------------------------------------------------
step "Preflight ($APP_NAME $VERSION ($BUILD), team $TEAM)"
if [ "$ALLOW_DIRTY" -eq 0 ] && [ -n "$(git status --porcelain)" ]; then
  echo "Working tree has uncommitted changes (use --allow-dirty for a trial run)." >&2
  exit 1
fi
if ! security find-identity -v -p codesigning | grep -q "Developer ID Application"; then
  echo "No 'Developer ID Application' certificate in the Keychain." >&2
  exit 1
fi

# The provisioning profile: right app, Developer ID, WeatherKit, not expired,
# and its certificate must be a signing identity in this Keychain.
[ -f "$PROFILE" ] || { echo "No provisioning profile at $PROFILE (see docs/WEATHERKIT_SETUP.md)." >&2; exit 1; }
PROFILE_PLIST="$WORK.profile.plist"
mkdir -p "$(dirname "$PROFILE_PLIST")"
security cms -D -i "$PROFILE" > "$PROFILE_PLIST"
pb() { /usr/libexec/PlistBuddy -c "Print :$1" "$PROFILE_PLIST" 2>/dev/null; }
[ "$(pb Entitlements:com.apple.application-identifier)" = "$TEAM.$BUNDLE_ID" ] \
  || { echo "Profile is not for $TEAM.$BUNDLE_ID" >&2; exit 1; }
[ "$(pb ProvisionsAllDevices)" = "true" ] || { echo "Profile is not a Developer ID profile" >&2; exit 1; }
[ "$(pb Entitlements:com.apple.developer.weatherkit)" = "true" ] \
  || { echo "Profile does not authorize WeatherKit" >&2; exit 1; }
EXPIRES="$(plutil -extract ExpirationDate raw "$PROFILE_PLIST")"
[ "$(date -j -u -f '%Y-%m-%dT%H:%M:%SZ' "$EXPIRES" +%s 2>/dev/null || echo 0)" -gt "$(date +%s)" ] \
  || { echo "Profile expired or unreadable expiry: $EXPIRES" >&2; exit 1; }
pb DeveloperCertificates:0 > "$WORK.profile-cert.der"
SIGNING_SHA="$(openssl x509 -inform DER -in "$WORK.profile-cert.der" -noout -fingerprint -sha1 | sed 's/.*=//; s/://g')"
security find-identity -v -p codesigning | grep -q "$SIGNING_SHA" \
  || { echo "The profile's certificate ($SIGNING_SHA) is not a signing identity in this Keychain" >&2; exit 1; }
echo "profile: $(pb Name) ($(pb UUID)), expires $EXPIRES, signs with $SIGNING_SHA"
scripts/lint-strings.sh
bash scripts/test.sh >/dev/null 2>&1 || { echo "Tests failed: run scripts/test.sh" >&2; exit 1; }
echo "tests and lint passed"

# 2. Archive + export ------------------------------------------------------
step "Archive (Release)"
rm -rf "$WORK" "$OUT"
mkdir -p "$WORK" "$OUT"
security cms -D -i "$PROFILE" > "$PROFILE_PLIST"
xcodegen generate >/dev/null
xcodebuild -project "$APP_NAME.xcodeproj" -scheme "$APP_NAME" -configuration Release \
  -derivedDataPath "$WORK/derived" -archivePath "$WORK/$APP_NAME.xcarchive" \
  -destination 'generic/platform=macOS' -allowProvisioningUpdates \
  ${BARTU_UPDATE_FEED_URL:+BARTU_UPDATE_FEED_URL="$BARTU_UPDATE_FEED_URL"} archive \
  | grep -E "error:|warning:|ARCHIVE (SUCCEEDED|FAILED)" | sort -u | tail -20

cat > "$WORK/ExportOptions.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>method</key><string>developer-id</string>
  <key>signingStyle</key><string>automatic</string>
  <key>teamID</key><string>$TEAM</string>
</dict></plist>
PLIST

step "Export (Developer ID)"
xcodebuild -exportArchive -archivePath "$WORK/$APP_NAME.xcarchive" -exportPath "$WORK/export" \
  -exportOptionsPlist "$WORK/ExportOptions.plist" -allowProvisioningUpdates \
  | grep -E "error:|EXPORT (SUCCEEDED|FAILED)" | tail -5
APP="$WORK/export/$APP_NAME.app"
[ -d "$APP" ] || { echo "Export failed: no app" >&2; exit 1; }

# 2b. Embed our Developer ID profile, then the final signature -------------
# The export's own (Xcode-managed) profile is replaced by the one checked
# above. Nested frameworks keep their Developer ID signatures; only the app
# is re-signed (inside-out order is preserved), with explicit entitlements:
# the app's entitlements file plus the identity keys the profile authorizes.
step "Embed provisioning profile + final Developer ID signature"
cp "$PROFILE" "$APP/Contents/embedded.provisionprofile"
FINAL_ENTITLEMENTS="$WORK/Bartu.final.entitlements"
cp Bartu/Bartu-WeatherKit.entitlements "$FINAL_ENTITLEMENTS"
/usr/libexec/PlistBuddy -c "Add :com.apple.application-identifier string $TEAM.$BUNDLE_ID" "$FINAL_ENTITLEMENTS"
/usr/libexec/PlistBuddy -c "Add :com.apple.developer.team-identifier string $TEAM" "$FINAL_ENTITLEMENTS"
codesign --force --sign "$SIGNING_SHA" --options runtime --timestamp \
  --entitlements "$FINAL_ENTITLEMENTS" "$APP"

# 3. Verify ----------------------------------------------------------------
step "Verify signature"
codesign --verify --deep --strict --verbose=2 "$APP" 2>&1 | tail -2
# (Output is captured first: `grep -q` in a pipe + pipefail would fail on SIGPIPE.)
signed_ok() {
  local info
  info="$(codesign -dvv "$1" 2>&1)"
  grep -q "^Authority=Developer ID Application" <<<"$info" && grep -q "^Timestamp=" <<<"$info" \
    && grep -q "flags=.*runtime" <<<"$info"
}
for code in "$APP" "$APP"/Contents/Frameworks/*.framework; do
  signed_ok "$code" || { echo "$(basename "$code"): not Developer ID + hardened runtime + timestamp" >&2; exit 1; }
  echo "  $(basename "$code"): Developer ID, hardened runtime, timestamped"
done
ENTITLEMENTS="$(codesign -d --entitlements - "$APP" 2>/dev/null || true)"
if grep -q "get-task-allow" <<<"$ENTITLEMENTS"; then
  echo "Release build still has get-task-allow" >&2; exit 1
fi
# The embedded profile is ours and covers what the signature claims.
EMBEDDED="$APP/Contents/embedded.provisionprofile"
[ -f "$EMBEDDED" ] && cmp -s "$EMBEDDED" "$PROFILE" || { echo "Embedded profile missing or not the checked one" >&2; exit 1; }
SIGNED_ENTITLEMENTS="$WORK/signed.entitlements.plist"
codesign -d --entitlements - --xml "$APP" > "$SIGNED_ENTITLEMENTS" 2>/dev/null
se() { /usr/libexec/PlistBuddy -c "Print :$1" "$SIGNED_ENTITLEMENTS" 2>/dev/null; }
[ "$(se com.apple.developer.weatherkit)" = "true" ] || { echo "Signed app lacks com.apple.developer.weatherkit" >&2; exit 1; }
[ "$(se com.apple.application-identifier)" = "$TEAM.$BUNDLE_ID" ] || { echo "Signed application-identifier mismatch" >&2; exit 1; }
echo "  embedded profile: $(pb Name) ($(pb UUID)); signed entitlements include WeatherKit"
ditto "$APP" "$OUT/$APP_NAME.app"

# 4. DMG -------------------------------------------------------------------
step "DMG"
DMG="$OUT/$APP_NAME-$VERSION.dmg"
scripts/build-dmg.sh "$OUT/$APP_NAME.app" "$DMG"

# 5. Notarize --------------------------------------------------------------
if [ "$SKIP_NOTARIZE" -eq 1 ]; then
  step "Notarization skipped (--skip-notarize): this DMG is NOT distributable"
else
  step "Notarize"
  scripts/notarize.sh "$DMG"
fi

# 6. Appcast ---------------------------------------------------------------
step "Appcast"
scripts/generate-appcast.sh "$OUT" || echo "(no appcast: see message above)"

# 7. Checksums -------------------------------------------------------------
( cd "$OUT" && shasum -a 256 ./*.dmg > SHA256SUMS )
step "Done: $OUT"
ls -la "$OUT"
