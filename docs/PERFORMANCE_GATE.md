# Performance gate (release candidate, 2026-09-29)

Measured on the development Mac: MacBook Pro with notch, macOS 27.0
(26A428), Debug build running as the user's live app. Tool: `top -l 5 -s 3`
per process (CPU %, resident memory, idle wakeups).

| Check | Gate | Baseline (`4afcaa8`) | RC | Result |
|---|---|---|---|---|
| Idle CPU, app | ≤ 0.5 % | 0.0–0.2 % | 0.0 % (5 samples) | ✅ |
| Idle wakeups, app | ~0 | — | 0 | ✅ |
| Idle CPU, media adapter | ≤ 0.5 % | 0.0 % | 0.0 % | ✅ |
| Memory, app (idle) | ≤ 80 MB | 38 MB | 44 MB | ✅ (+6 MB: the string catalog, clipboard policy / boards, permission center and brand assets, measured after a render session) |
| Memory, adapter | ≤ 15 MB | 6.4 MB | 5.9 MB | ✅ |
| Demo track playing (compact) | settles to idle | — | 2.4 % during the arrival animation, then 0.0 % | ✅ |
| Debug build warnings | 0 new | 15 | **0** | ✅ |
| Release build | succeeds | ✅ | ✅ | ✅ |
| Test suite | all pass | 401 in 86 suites | **509 in 111 suites**, 0.7 s | ✅ |
| Release app size | informational | — | 26 MB app, 4.6 MB DMG | — |

## Why idle stays at zero

- The island draws nothing when idle, and the idle hot zone is an event
  monitor, not a timer.
- Clipboard polling is a single `changeCount` read every 0.75 s with 0.25 s
  tolerance. Expiry pruning piggybacks on that at most once a minute, with
  no extra timer.
- Timers tick once per second only while running and visible. The hovered
  strip reuses the same `TimelineView`.
- The element picker's event tap, overlay and mouse monitor exist only
  while picking, and are removed on click or Esc.
- Integration sockets are dispatch sources: no polling.

## Not measured (limits)

- **Real-audio visualizer CPU:** it needs the user's System Audio Recording
  permission. It is off by default, and runs at 10 fps under Reduce Motion.
- **Lyrics follow view while scrolling:** only rendered offscreen. It ticks
  at 4 Hz only while the panel is open and the track plays.
- **Cold launch time:** not instrumented. Watch for it before release.
- **Timers:** not measured with a real running timer, to avoid touching the
  user's timers. The code path is the same `TimelineView` as media's
  elapsed time.
