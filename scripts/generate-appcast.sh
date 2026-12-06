#!/bin/bash
# Generates / updates the Sparkle appcast for a release folder.
#
#   DOWNLOAD_PREFIX=https://<host>/downloads/ scripts/generate-appcast.sh dist/1.0.0
#
# Reads the feed URL and public key from the *built* app (they come from the
# BARTU_UPDATE_FEED_URL / BARTU_UPDATE_PUBLIC_KEY build settings). A build
# without a feed has no updater, so no appcast is produced for it (exit 2).
# The EdDSA private key stays in the login Keychain (scripts/sparkle-keys.sh).
set -euo pipefail
cd "$(dirname "$0")/.."

FOLDER="${1:?usage: generate-appcast.sh dist/<version>}"
PLIST="$FOLDER/Bartu.app/Contents/Info.plist"
pb() { /usr/libexec/PlistBuddy -c "Print :$1" "$PLIST" 2>/dev/null || true; }
FEED_URL="$(pb SUFeedURL)"; KEY="$(pb SUPublicEDKey)"
if [[ "$FEED_URL" != https://* || -z "$KEY" ]]; then
  echo "This build has no updater (set BARTU_UPDATE_FEED_URL when running release.sh): no appcast." >&2
  exit 2
fi
BIN="${SPARKLE_BIN:-build/xcode/SourcePackages/artifacts/sparkle/Sparkle/bin}"
[ -x "$BIN/generate_appcast" ] || { echo "Set SPARKLE_BIN to Sparkle's bin folder." >&2; exit 2; }
"$BIN/generate_appcast" --download-url-prefix "${DOWNLOAD_PREFIX:?set DOWNLOAD_PREFIX to the HTTPS folder hosting the DMGs}" \
  --maximum-versions 3 "$FOLDER"
echo "✓ appcast.xml in $FOLDER (publish it at $FEED_URL)"
