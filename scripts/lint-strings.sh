#!/bin/bash
# Localization lint (fast, no build). Fails on:
#   - an invalid string catalog, or one whose source language isn't English
#   - catalog entries marked stale (run scripts/sync-strings.sh)
#   - SwiftUI text built by concatenating a literal (can't be translated:
#     use interpolation, or Text(verbatim:) for non-language text)
#   - AppKit menu items with a raw literal title (use String(localized:))
set -euo pipefail
cd "$(dirname "$0")/.."

CATALOG=Bartu/Localizable.xcstrings
status=0

python3 - "$CATALOG" <<'PY' || status=1
import json, sys
path = sys.argv[1]
try:
    catalog = json.load(open(path))
except Exception as error:
    sys.exit(f"{path}: not valid JSON ({error})")
if catalog.get("sourceLanguage") != "en":
    sys.exit(f"{path}: sourceLanguage must be 'en'")
stale = [key for key, value in catalog.get("strings", {}).items() if value.get("extractionState") == "stale"]
if stale:
    print(f"{path}: {len(stale)} stale keys (run scripts/sync-strings.sh):")
    for key in stale[:20]:
        print("   ", repr(key))
    sys.exit(1)
print(f"{path}: {len(catalog.get('strings', {}))} keys, none stale")
PY

if grep -rnE '(^|[^A-Za-z.])(Text|Button|Label|Toggle)\("[^"]*" *\+' BartuKit Bartu --include='*.swift'; then
  echo "↑ Concatenated literal in a localized view: use interpolation or Text(verbatim:)." >&2
  status=1
fi

if grep -rnE 'NSMenuItem\(title: "' BartuKit Bartu --include='*.swift' | grep -v '#if DEBUG' \
     | grep -v 'StatusItemController.swift.*"Debug"'; then
  echo "↑ Raw menu title: wrap it in String(localized:)." >&2
  status=1
fi

exit $status
