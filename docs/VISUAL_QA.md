# Visual QA — deterministic states

`scripts/debug-command.sh renderRC` (Debug build) renders fixed release-
candidate states offscreen from fixtures only. There are no dashboards, no
live stores and no user media, so the output is safe to share and compares
1:1 between builds. Renders land in
`~/Library/Caches/<bundle id>/Renders/`.

States:
- timer wings
- timer strip (paused / running)
- calendar heads-up with Join / without
- timer done
- AirPods levels
- notification peek (with stack hint)
- notification expanded (links + action)
- group peek and group expanded

Demo-track media renders stay in `renderMedia`.

## Passes (2026-09-29)

| Pass | Finding | Change |
|---|---|---|
| 1 | Notification renders looked ~30 % dimmed. A live capture of our own panel with a synthetic notification was crisp, so the cause was offscreen: `ImageRenderer` dims a view containing a multi-representation `NSWorkspace` icon | DEBUG renderer flattens icons to one bitmap; renders now match the screen |
| 1 | Timer strip: 6 pt below the controls vs 12 pt above looked cramped | `TimerMetrics.stripHeightBelowNotch` 40 → 44 |
| 1 | Calendar heads-up repeated the time ("5m" in the wing and "in 5 min" in the strip) | The strip shows where (location, or "Video call"); the wing shows when. VoiceOver still reads both |
| 2 | Re-render: all three fixed. Join capsule, strip padding and group rows are consistent | — |
| 3 | Expanded groups centered the icon on a four-row block, so it floated beside the middle message | Groups top-align the icon with the sender; single notifications stay centered |

## Checked, unchanged

- Timer controls: at least 28 pt tall with a 4 pt hit slop (≥ 32 pt
  targets).
- Pause and Resume swap the glyph; the paused wings dim to secondary.
- The Join button uses the prominent style and shows its destination host
  as a tooltip.
- Settings (our own window, captured by window id): the grouped sidebar,
  the four-state permission rows and the Clipboard pane. The Debug entry
  no longer overlaps the last group.
- Annotation editor (demo image): the toolbar fits at the minimum width,
  and the step badges, text outline and blur render as intended.
