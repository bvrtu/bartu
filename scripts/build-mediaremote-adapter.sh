#!/bin/bash
# Rebuilds the vendored MediaRemote adapter (ungive/mediaremote-adapter,
# BSD-3-Clause) from the pinned commit into Vendor/MediaRemoteAdapter.
# Needs git and cmake. The result is a universal (arm64 + x86_64) framework.
set -euo pipefail

COMMIT=73f14ab1568371e6e3c44063f21c34c5e2712c4d
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DEST="$ROOT/Vendor/MediaRemoteAdapter"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

git clone --quiet https://github.com/ungive/mediaremote-adapter "$WORK/src"
git -C "$WORK/src" checkout --quiet "$COMMIT"
cmake -S "$WORK/src" -B "$WORK/build" -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_ARCHITECTURES="arm64;x86_64" >/dev/null
cmake --build "$WORK/build" -j 8 >/dev/null

rm -rf "$DEST/MediaRemoteAdapter.framework"
cp -R "$WORK/build/MediaRemoteAdapter.framework" "$DEST/"
cp "$WORK/src/bin/mediaremote-adapter.pl" "$WORK/src/LICENSE" "$DEST/"
echo "$COMMIT" > "$DEST/COMMIT"
echo "Rebuilt MediaRemoteAdapter at $COMMIT"
