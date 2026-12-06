#!/bin/bash
# Merges every localizable string used in source (SwiftUI literals,
# String(localized:), LocalizedStringResource) into the app's string
# catalog, Bartu/Localizable.xcstrings.
#
# The strings are extracted by the compiler (SWIFT_EMIT_LOC_STRINGS=YES)
# into .stringsdata files during a Debug build; `xcstringstool sync` then
# adds new keys and marks removed ones stale. Translations are never
# touched. Run after changing user-facing text, then commit the catalog.
set -euo pipefail
cd "$(dirname "$0")/.."

DERIVED="build/strings"
unset DEVELOPER_DIR
xcodegen generate >/dev/null
xcodebuild -project Bartu.xcodeproj -scheme Bartu -configuration Debug \
  -derivedDataPath "$DERIVED" -destination 'platform=macOS' build >/dev/null

DATA=()
while IFS= read -r -d '' file; do
  DATA+=(--stringsdata "$file")
done < <(find "$DERIVED/Build/Intermediates.noindex" -name '*.stringsdata' \
           \( -path '*BartuKit.build*' -o -path '*Bartu.build*' \) \
           -not -path '*Tests*' -print0)

if [ ${#DATA[@]} -eq 0 ]; then
  echo "No .stringsdata found — is SWIFT_EMIT_LOC_STRINGS on?" >&2
  exit 1
fi

xcrun xcstringstool sync Bartu/Localizable.xcstrings "${DATA[@]}"
COUNT=$(xcrun xcstringstool print Bartu/Localizable.xcstrings | grep -c '^' || true)
echo "Localizable.xcstrings: $COUNT lines of keys ($(( ${#DATA[@]} / 2 )) stringsdata files)"
