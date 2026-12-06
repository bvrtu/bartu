#!/bin/bash
# DEBUG visual audit: renders every island state offscreen from the running
# Debug build (our own pixels only — never a screen capture) and builds a
# contact sheet.
#
#   scripts/visual-audit.sh [output-dir]
#
# Uses demo fixtures (demo files on the shelf, demo clipboard entries, a
# demo timer and demo track with simulated controls). The demo track is
# stopped at the end; remove the demo shelf / clipboard entries by hand if
# you keep the app running.
#
# PRIVACY: dashboards render the app's live stores next to the fixtures —
# the Clipboard, Today and Home renders can include your own clipboard
# entries and calendar events. Don't share those files; review them locally.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="${1:-$ROOT/build/visual-audit}"
RENDERS="$HOME/Library/Caches/com.bartuerdem.Bartu/Renders"
cmd() { "$ROOT/scripts/debug-command.sh" "$1"; }

if ! pgrep -f "Debug/Bartu.app/Contents/MacOS" >/dev/null; then
    echo "Start the Debug build first." >&2
    exit 1
fi

rm -rf "$RENDERS"
cmd timersClear; cmd timer25; cmd todayFixtures; cmd shelfFill; cmd clipFill
cmd mediaNext
sleep 2
cmd renderAll; cmd renderMedia; cmd renderExpanded; cmd renderPill
sleep 3
cmd mediaStop; cmd timersClear

mkdir -p "$OUT"
rm -f "$OUT"/*.png
cp "$RENDERS"/*.png "$OUT"/
echo "$(ls "$OUT"/*.png | wc -l | tr -d ' ') renders in $OUT"

if command -v ffmpeg >/dev/null; then
    # 4-column sheet, each render padded onto a neutral tile.
    ffmpeg -loglevel error -y -pattern_type glob -i "$OUT/*.png" \
        -vf "scale=560:-1:force_original_aspect_ratio=decrease,pad=600:700:(ow-iw)/2:20:color=0x3a3a3a,tile=4x0:padding=4:color=0x222222" \
        -frames:v 1 "$OUT/_sheet.png" 2>/dev/null || true
    [ -f "$OUT/_sheet.png" ] && echo "Sheet: $OUT/_sheet.png"
fi
