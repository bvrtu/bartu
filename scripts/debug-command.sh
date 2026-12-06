#!/bin/bash
# Sends a command to a running DEBUG build (see DebugController.run(command:)).
#
#   scripts/debug-command.sh whatsApp | telegram | mail | generic |
#                            messagesLong | instagram | calendar | next |
#                            burst | sameSender | dump | autodump | postReal |
#                            overlayOn | overlayOff | hudVolume | hudMute |
#                            hudBrightness | hudKeyboard | mediaPlay | mediaNext |
#                            mediaPause | mediaStop | hoverOn | hoverOff
set -euo pipefail
COMMAND="${1:?usage: debug-command.sh <command>}"
BUNDLE_ID="${BUNDLE_ID:-com.bartuerdem.Bartu}"
if ! xcrun --find swift >/dev/null 2>&1 && [ -d /Library/Developer/CommandLineTools ]; then
    export DEVELOPER_DIR=/Library/Developer/CommandLineTools
fi

swift - "$BUNDLE_ID.debug-command" "$COMMAND" <<'SWIFT'
import Foundation
let args = CommandLine.arguments
DistributedNotificationCenter.default().postNotificationName(
    Notification.Name(args[1]), object: args[2], userInfo: nil, deliverImmediately: true
)
SWIFT
