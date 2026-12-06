# Sleep / wake reliability

Release Gate A, Phase 4.

## What could be run here

- **Real system sleep was not forced.** `pmset sleepnow` would suspend the
  QA session itself. Scheduling a wake (`pmset schedule wake`) needs root,
  so the Mac could not wake itself for the after-wake checks.
- **No organic system sleep happened today** with a Gate A build running.
  The last full wake in `pmset -g log` is 2026-09-29 23:47.
- The two required cycles are therefore **MANUAL** (checklist below).
- What was done instead:
  - a code audit of every sleep- and wake-relevant path
  - one reproducible defect fixed from Swift runtime semantics
  - tests where the state is pure

## Code audit

| Area | Behavior on sleep / wake | Verdict |
|---|---|---|
| Notification capture | `didWakeNotification` makes it re-attach its AX observers. `attach()` always runs `detachAll()` first, so there are **no duplicate observers**. Losing permission during sleep is caught by the trust watchdog (15 s) and the AX error path. | OK |
| Notch proximity | `didWake`, `didChangeScreenParameters` and `activeSpaceDidChange` refresh the geometry. `start(zone:)` installs monitors only when none exist, and otherwise only retargets. | OK, no duplicates |
| Media helper | Nothing to do on wake: the stream keeps running. On app death the helper exits (Phase 1). Restart after an unexpected exit uses backoff (2/4/8 s, at most 3). Only one helper runs. | OK |
| Camera mirror | Stopped on `willSleep`, `screensDidSleep`, session resign and screen lock. | OK |
| Clipboard monitoring | Change-count based, event-driven. Nothing time-based to go stale. | OK |
| Bluetooth / devices / power | Notification-driven, and re-read on change. | OK (manual confirmation below) |
| Agent socket | A Unix-domain socket in Application Support survives sleep; no network interface is involved. | OK (manual confirmation below) |
| **Timers / Pomodoro / calendar nudges** | **Defect found and fixed.** The single wake-up used `Task.sleep(nanoseconds:)`, which runs on **uptime**, and uptime stops while the Mac sleeps. A countdown due during sleep therefore fired late by the whole length of the sleep. Remaining time was always shown correctly, because it is date-based. `MainActorScheduler` now sleeps on the **continuous clock**, so a due timer fires at wake. | Fixed (`206e0c7`) |
| Stats sampling | Only while the Stats tab or the opt-in compact stats is visible. After wake the next sample uses fresh counters. | OK |

**Tests**
- Timer, calendar and nudge behavior is covered by the existing
  `ManualScheduler` tests, which are date-driven.
- `ReleaseGateATests.scheduledWorkStillFiresAndCancels` checks that the
  continuous-clock scheduler still fires and cancels.

## Manual checklist (two cycles)

**Before sleeping**
- Start a 10-minute countdown.
- Play music in any player.
- Leave the clipboard monitor on.
- Keep Bluetooth headphones connected, if available.
- Run `scripts/debug-command.sh proximityWatch` (Debug build).

**Each cycle**
1. Put the Mac to sleep (Apple menu › Sleep, or close the lid) for at least
   2 minutes.
2. Wake the Mac and unlock it.
3. Check each item below.

| Check after wake | Cycle 1 | Cycle 2 |
|---|---|---|
| A new notification (e.g. from iPhone) appears in the notch | MANUAL ☐ | MANUAL ☐ |
| Approaching the notch still triggers the glance | ☐ | ☐ |
| Media: track changes / play-pause still update | ☐ | ☐ |
| Clipboard: a new copy appears in the Clipboard tab | ☐ | ☐ |
| Timer shows the right remaining time; if it ended during sleep, the completion appears at wake | ☐ | ☐ |
| Bluetooth device connect/disconnect still reported | ☐ | ☐ |
| Agent socket: `scripts/notch-activity status` still reaches Bartu | ☐ | ☐ |
| `pgrep -fl mediaremote-adapter` → exactly **one** Bartu helper | ☐ | ☐ |
| Activity Monitor: Bartu CPU back to ~0 % within 30 s | ☐ | ☐ |
