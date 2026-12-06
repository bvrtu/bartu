#!/bin/bash
# Packs a signed app into a compressed, signed DMG with an Applications link.
#
#   scripts/build-dmg.sh path/to/Bartu.app out.dmg
#
# The DMG is signed with the same Developer ID as the app (notarization
# then covers both). Signing identity: SIGN_IDENTITY, else the first
# "Developer ID Application" in the Keychain.
set -euo pipefail

APP="${1:?usage: build-dmg.sh App.app out.dmg}"
DMG="${2:?usage: build-dmg.sh App.app out.dmg}"
NAME="$(basename "$APP" .app)"

IDENTITY="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | grep -m1 'Developer ID Application' | sed -E 's/.*"(.*)"/\1/' || true)}"
[ -n "$IDENTITY" ] || { echo "No Developer ID Application identity" >&2; exit 1; }

STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
ditto "$APP" "$STAGE/$NAME.app"
ln -s /Applications "$STAGE/Applications"

rm -f "$DMG"
hdiutil create -volname "$NAME" -srcfolder "$STAGE" -fs HFS+ -format UDZO -imagekey zlib-level=9 -ov "$DMG" >/dev/null
codesign --force --timestamp --sign "$IDENTITY" "$DMG"
codesign --verify --verbose=1 "$DMG"
hdiutil verify "$DMG" >/dev/null
echo "✓ $DMG ($(du -h "$DMG" | cut -f1))"
