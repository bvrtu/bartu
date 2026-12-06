# Permission revocation / recovery

Release Gate A, Phase 5.

## Accessibility (highest priority)

**Mechanism** (`AccessibilityPermissionManager`, `PermissionCoordinator`,
`AccessibilityNotificationSource`):

- **Detecting loss.** Two paths:
  - the distributed notification `com.apple.accessibility.api`, re-checked
    0.3 s and 1.3 s after it arrives, because TCC updates slightly later;
  - a 15 s watchdog, which is one `AXIsProcessTrusted()` syscall.
- **On loss:**
  - `source.stop()` cancels the 2 s AX fallback poll task, detaches every
    observer and removes the workspace observers;
  - if an AX call fails first with `apiDisabled`, capture pauses
    (`waitingForPermission`);
  - the status item refreshes and Settings shows the permission as off.
- **No tight loop.** Nothing polls faster than the 15 s watchdog while
  capture is stopped. The 1 Hz fast poll runs only after the user asks for
  help (the prompt or the Settings button), and stops by itself after
  2 minutes or once trusted.
- **No nagging.** The system prompt appears automatically at most once,
  ever; after that only on request.
- **On restore:** the next notification or watchdog tick sees trust, calls
  `startCapture()`, and the observers are re-attached. No relaunch is needed.
- **Other features** (media, HUDs, clipboard, shelf, timers, calendar,
  weather, agent socket, dashboards) don't depend on Accessibility and keep
  running.

**Live revoke test: MANUAL.**
- Revoking needs System Settings UI, and re-granting needs the user again.
- Accessibility lives in the root-owned system TCC database, and
  `tccutil reset` would wipe the user's grant.
- No TCC hacks are used, by policy.

| Step | Expected | Result |
|---|---|---|
| Bartu running, trusted; post a test notification | appears in the notch | MANUAL ☐ |
| System Settings › Privacy & Security › Accessibility › turn Bartu **off** | within ~15 s: no crash; the menu bar item / Settings show capture off; Activity Monitor CPU ~0 % | ☐ |
| Post a notification | not captured (expected); the native banner still shows | ☐ |
| Play or pause media, use the clipboard, open the dashboard | all still work | ☐ |
| Turn Bartu **on** again | capture resumes without relaunch; the next notification appears in the notch | ☐ |
| Log check | `log show --last 5m --predicate 'subsystem == "com.bartuerdem.Bartu" AND category == "permissions"'` shows `Accessibility trust changed: false`, then `true`, and no repeated lines | ☐ |

## Other permissions (code inspection)

| Permission | Requested when | Loss / denial behavior |
|---|---|---|
| Screen Recording | only for capture / OCR tools, via the system `screencapture` | If denied, `screencapture` writes no file. That is handled exactly like a cancelled capture: silently, with no image and no retry loop. Settings › Permissions shows the state (`CGPreflightScreenCaptureAccess`). **Minor UX gap:** there is no explicit "permission is off" message after a denied capture. Not a blocker. |
| Camera | only when opening the mirror (Tools tab) | `MirrorController` checks `authorizationStatus` first, and a denied or restricted status gives state `.denied`, with no capture attempt. The mirror stops on sleep, lock and tab change. |
| Microphone + Speech | only on the first dictation | Denied: a one-time "access is off" message in the notch, and no retry. The permission-callback crash was fixed in `54be5ee`: the closures are formed outside the main actor. |
| Calendar / Reminders | only on "Connect Calendar & Reminders" | Denied: the Calendar tab shows "Calendar access is off" with a Privacy Settings button. An `EKEventStoreChanged` refresh picks up a restored grant. |

All of these are requested lazily, and only on a user action. None is
requested at launch or for an unrelated feature.
