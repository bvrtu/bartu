#!/bin/bash
# Notarizes a DMG / zip / pkg with Apple and staples the ticket.
#
#   NOTARY_PROFILE=notch-notary scripts/notarize.sh dist/1.0.0/Bartu-1.0.0.dmg
#
# Credentials never live in the repo or in this script. Create the profile
# once (stored in the login Keychain):
#   xcrun notarytool store-credentials notch-notary \
#     --apple-id <you@example.com> --team-id <TEAMID> --password <app-specific password>
# (or --key / --key-id / --issuer for an App Store Connect API key)
set -euo pipefail

FILE="${1:?usage: notarize.sh file.dmg}"
PROFILE="${NOTARY_PROFILE:-}"
if [ -z "$PROFILE" ]; then
  echo "NOTARY_PROFILE isn't set. Create a notarytool Keychain profile (see the header of this script)." >&2
  exit 2
fi

echo "▸ Submitting $(basename "$FILE") (profile $PROFILE)…"
RESULT="$(xcrun notarytool submit "$FILE" --keychain-profile "$PROFILE" --wait --output-format json)"
STATUS="$(printf '%s' "$RESULT" | /usr/bin/python3 -c 'import json,sys; print(json.load(sys.stdin).get("status",""))')"
ID="$(printf '%s' "$RESULT" | /usr/bin/python3 -c 'import json,sys; print(json.load(sys.stdin).get("id",""))')"
echo "  status: $STATUS (id $ID)"
if [ "$STATUS" != "Accepted" ]; then
  xcrun notarytool log "$ID" --keychain-profile "$PROFILE" || true
  exit 1
fi

echo "▸ Stapling"
xcrun stapler staple "$FILE"
xcrun stapler validate "$FILE"
case "$FILE" in
  *.dmg) spctl --assess --type open --context context:primary-signature --verbose=2 "$FILE" ;;
esac
echo "✓ Notarized and stapled"
