# Notch proximity activation

## Problem (daily use, `0babce2`)

To wake the idle island, the pointer had to enter `NotchSentinel`'s hover
zone:
- the physical notch rect, 4 pt wider on each side, plus **4 pt below**;
- on the 14″ MacBook Pro (notch 185 × 32 pt), a 193 × 36 pt area flush with
  the top edge.

Users therefore pushed the pointer to the very top. In a full-screen app
that is where macOS reveals the hidden menu bar, so the menu bar opened
instead of the island.

## Design

- **`NotchProximityZone`** (pure) is a geometry that hangs from the top
  edge:
  - notch (or the virtual pill strip) ± 12 pt horizontally, **16 pt below
    the notch** by default;
  - scaled by the physical notch height (32 pt reference, clamped
    0.75–1.25×) and snapped to device pixels;
  - **exit zone** 10 pt deeper and 8 pt wider (hysteresis): enter at 48 pt
    from the top, leave only below 58 pt, so grazing the edge never
    flickers.
- **`NotchProximityMonitor`** is passive and event driven:
  - `NSEvent` global + local monitors for `.mouseMoved`; the local monitor
    returns every event unchanged;
  - no window covers the zone, and no timer, polling or display link runs;
  - needs no additional permission;
  - while the island is shown, its rect also counts as "inside", so a
    larger island (glance, Home) never closes itself.
- **One state machine.**
  - The monitor calls `IslandCoordinator.idleHover(_:)`.
  - While the idle presence shows, the island's own tracking area no longer
    decides enter / leave. It used to, and with a deeper zone it would close
    the idle island while the pointer was still near.
  - `NotchSentinel` stays only on the physical notch, for click / swipe →
    Home. It also feeds the monitor when the pointer lands on the notch
    with no global move event in between.
- **Progressive disclosure is unchanged:**
  - approach → slight growth
  - dwell → glance
  - click / swipe / optional long rest → Home
- **Setting:** Appearance › Feel & Home › *Notch hover sensitivity* —
  Precise 8 pt · **Standard 16 pt (default)** · Easy 22 pt below the notch.

## Live validation (2026-09-29, 14″ MBP, macOS 27.0)

The DEBUG `proximityTest` command:
- opens our own window in a **real macOS full-screen Space** (app switched
  to a regular app with File / Edit / View / Window / Help menus for the
  test);
- drives the real pointer, then restores the pointer and the app.

| Check | Result |
|---|---|
| Slow approach from mid-screen | Island reacted at **46 pt from the top** (entry boundary 48 pt), 14 pt below the notch |
| Fast approach (3 steps) | Reacted; pointer stopped at 42 pt |
| Grazing the entry boundary 10× | **1 enter, 0 extra transitions** (no flicker) |
| Move away | Left at 59 pt (exit boundary 58 pt); idle island closed after the grace |
| Click inside the zone, outside the island | **Reached the full-screen window** (clicks 0 → 1) |
| Scroll inside the zone | **Reached the full-screen window** (scrolls 0 → 1) |
| Progressive disclosure | Approach showed the idle island only; Home didn't open |
| Menu bar during activation | Not revealed (top strip black throughout) — but see the limit below |

**Desktop (no full screen)** — DEBUG `proximityTestDesktop`, using a
borderless test window under the menu bar so the test click can only land
on our window:

| Check | Result |
|---|---|
| Slow approach | Entered at 46 pt from the top; left at 110; re-entered at 42 (fast) |
| Grazing ×10 | No extra transitions |
| Click / scroll in the zone | Reached the window underneath (1 / 1) |
| Idle island | Not shown: music was playing, so the island showed compact media. By design the idle approach applies only when nothing else is on the island |

Not testable here: there is no external display attached. External and
notchless-pill zones are covered by unit tests (second display, pill zone).

**Limit of the automated menu-bar check.** The positive control (pointer
moved along the very top edge for 2.5 s) did not reveal the menu bar
either. Synthetic pointer events apparently don't trigger macOS's
full-screen reveal, so the test can't *prove* the negative.

What holds regardless:
- The reveal needs the pointer at the top edge of the display.
- The island now reacts about 40 pt below that edge (8–34 pt below the
  notch's bottom, depending on sensitivity), so the natural gesture stops
  well short of it.

**Manual confirmation in Safari / Xcode full screen is still pending** and
is listed in the final report.

Unit tests (`NotchProximityTests`, `IdleApproachOwnershipTests`) cover:
- zone geometry for the physical notch, the notchless pill and a second
  display
- sensitivity depths and notch-height scaling
- hysteresis and duplicate-event suppression
- the shown island counting as inside
- the idle island not being closed by its own tracking
- approach not opening Home

## Follow-up: the zone works for everything on the island (2026-09-29)

**Daily-use report:** the full-screen menu bar still opened together with
the notch. There were two causes:

- **Something already on the island** (e.g. music playing, a timer). The
  approach zone only handled the idle island, so hovering the media wings
  still needed the pointer on the island itself: the notch band, where
  macOS reveals the menu bar.
- **Clicking the idle island** still needed the pointer on it.

**Fix:**

- `IslandCoordinator.proximityChanged` makes the zone count as "on the
  island" for whatever it shows:
  - idle → approach / glance
  - media → the hover strip; a timer → its controls
  - agent card, dashboard → their normal hover logic
  - notifications keep their own pointer handling (island shape only)
- Pointer inside = in the zone (with hysteresis) **or** over the island
  shape, so moving off a strip that grew under the pointer doesn't collapse
  it.
- **Activation area:** while the island reacts to the pointer in the zone,
  a nearly transparent layer over the zone (in the island panel) turns a
  click there into a click on the island: Home, expand the player, Timers.
  - It's empty whenever the pointer isn't in the zone or a notification owns
    the island; then clicks below the notch reach the app underneath.

**Live, full screen, music playing (`proximityTest`):**

| Check | Result |
|---|---|
| Approach, stop 40 pt from the top | media: compact → **hovered** (strip) |
| Click at 40 pt | player **expanded** (the click went to the island, by design) |
| Grazing ×10 | no extra transitions |
| Move away | back to compact |
| Fast approach | hovered |

The pointer never had to enter the notch band.
