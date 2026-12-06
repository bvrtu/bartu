#!/bin/bash
# Prints Bartu's Sparkle EdDSA public key, creating the key pair on first
# run. The private key lives only in this Mac's login Keychain (item
# "https://sparkle-project.org"); back it up with
#   generate_keys -x sparkle-private-key.txt   (then store it offline)
# Losing it means existing installs can't verify new updates.
set -euo pipefail
cd "$(dirname "$0")/.."
BIN="${SPARKLE_BIN:-build/xcode/SourcePackages/artifacts/sparkle/Sparkle/bin}"
[ -x "$BIN/generate_keys" ] || { echo "Build once in Xcode (resolves Sparkle) or set SPARKLE_BIN." >&2; exit 1; }
"$BIN/generate_keys" 2>&1 | grep -A1 -i "SUPublicEDKey\|public key" | grep -o '[A-Za-z0-9+/=]\{40,\}' | head -1
