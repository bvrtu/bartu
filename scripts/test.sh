#!/bin/bash
# Runs the unit tests with SwiftPM (works with only the Command Line Tools).
# In Xcode: Product › Test (⌘U) runs the same tests.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

EXTRA=()
if ! xcrun --find swift >/dev/null 2>&1 && [ -d /Library/Developer/CommandLineTools ]; then
    export DEVELOPER_DIR=/Library/Developer/CommandLineTools
fi
# The Command Line Tools ship swift-testing outside the default search paths.
if [ "${DEVELOPER_DIR:-}" = "/Library/Developer/CommandLineTools" ]; then
    F=/Library/Developer/CommandLineTools/Library/Developer/Frameworks
    L=/Library/Developer/CommandLineTools/Library/Developer/usr/lib
    EXTRA=(-Xswiftc -F -Xswiftc "$F" -Xlinker -F -Xlinker "$F" -Xlinker -rpath -Xlinker "$F" -Xlinker -rpath -Xlinker "$L")
fi

swift test ${EXTRA[@]+"${EXTRA[@]}"} "$@"
