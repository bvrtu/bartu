# Full-screen notch activation — manual QA gate

Release Gate A, Phase 2. Automated tests cover the geometry and hysteresis
(`NotchProximityZone` / `NotchProximityTracker` tests). They cannot prove how
macOS's hidden full-screen menu bar behaves under a **real** pointer. A
synthetic pointer (`proximityTest`) does not count as proof. This gate needs
a person moving the real pointer.

## Current geometry (measured live on this Mac)

The values come from the DEBUG `proximityWatch` "armed" line, on
2026-09-30. Display: built-in, 1512 × 982 pt, scale 2.

| Item | Value |
|---|---|
| Physical notch rect (AppKit global) | x 663.5, y 950, 185 × 32 pt (top 32 pt of the display) |
| Sensitivity | Standard (Settings › Appearance › Notch hover sensitivity) |
| Approach depth below notch | 16 pt × (notch height / 32, clamped 0.75…1.25) = **16 pt** |
| Entry region | x 651.5 … 860.5, y 934 … 982: **209 × 48 pt**, i.e. from the top edge down to **48 pt**, 12 pt beyond each side of the notch |
| Exit region (hysteresis) | x 643.5 … 868.5, y 924 … 982: **225 × 58 pt** (+10 pt depth, +8 pt each side). While the island is shown, its own rect also counts as inside. |
| Other sensitivities | Precise 8 pt (entry 40 pt from top), Easy 22 pt (entry 54 pt from top) |
| Dwell | approach → glance: **0.2 s**; glance → Home: **1.1 s** (if "Long hover opens Home" is on); leave grace **0.18 s**; peek → expand dwell 0.45 s |
| Pixel alignment | zone edges snapped to device pixels (0.5 pt) |
| Mechanism | passive global + local `mouseMoved` monitors. No window covers the zone, so clicks and scrolls below reach the app. |

All values live in one place: `NotchInteractionMetrics` and
`NotchHoverSensitivity` in `BartuKit/Notch/NotchProximity.swift`, plus
`IslandCoordinator.glanceDwell` / `homeDwell` / `idleLeaveGrace`.
**Not tuned in this gate**, because there is no real-pointer evidence that
the zone is too aggressive or too weak.

## Why it should pass (reasoning, not proof)

The full-screen menu bar reveals only when the pointer reaches the very top
edge of the display. Bartu's entry region starts **48 pt below** that edge.
A natural upward approach therefore crosses Bartu's zone first, and the
glance appears 0.2 s later, before the reveal edge is reached.

## Deterministic QA mode

1. Run a Debug build of Bartu.
2. Arm the watch mode:
   ```
   scripts/debug-command.sh proximityWatch
   ```
   It moves nothing. Until relaunch it logs every real enter and leave:
   `[ProximityWatch] enter at N pt from top, M pt from notch center; zone entry=… exit=…`
3. Stream the log in a terminal while testing:
   ```
   log stream --predicate 'subsystem == "com.bartuerdem.Bartu"' --style compact | grep ProximityWatch
   ```
4. For an **enter** to pass, N must be **greater than 0** (it fired before
   the top edge) and the island must visibly react before the menu bar
   slides down.

## Manual checklist

For each context, start with the pointer well below the menu bar (≥ 200 pt)
and move naturally toward the notch.

| Context | Slow | Fast | Diagonal | Left edge of notch | Right edge of notch | Leave / re-enter |
|---|---|---|---|---|---|---|
| Safari true full screen (⌃⌘F) | MANUAL PASS: ☐ | ☐ | ☐ | ☐ | ☐ | ☐ |
| Xcode (or other native app) true full screen | MANUAL PASS: ☐ | ☐ | ☐ | ☐ | ☐ | ☐ |
| Full-screen web video (e.g. YouTube full screen) | MANUAL PASS: ☐ | ☐ | ☐ | ☐ | ☐ | ☐ |

| Also check (Bartu idle, pointer just below the entry region) | Result |
|---|---|
| Click on the app underneath reaches it | MANUAL PASS: ☐ |
| Scroll on the app underneath reaches it | MANUAL PASS: ☐ |
| No flicker when grazing the zone boundary (hysteresis) | MANUAL PASS: ☐ |

**Status: MANUAL PASS pending.** Claude cannot physically move the pointer.
Since 2026-09-30 15:3x the watch mode has been armed on the running Debug
build, so any real approach is already being logged.

**If a context fails:** note N (pt from top) at the moment the menu bar
revealed. Adjust only `NotchHoverSensitivity.standard.approachDepth` or
`NotchInteractionMetrics` (one edit), then re-run this checklist.
