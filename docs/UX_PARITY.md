# UX parity — evidence-backed audit (release-candidate pass, 2026-09-29)

This is an engineering gap list, not marketing.

- **Competitor facts** come from public pages only. Nothing was installed,
  decompiled or copied; GPL projects are behaviour references only.
- **Our facts** each cite evidence: a test suite, a live check, or code.
- Where sources are silent or contradict each other, the cell says so
  instead of guessing.

## Sources (fetched 2026-09-29)

- S1: [Notchy — 15 apps ranked](https://notchy.dev/best-mac-notch-apps/).
  A per-feature table, written by a competitor (Notchy marks itself "yes"
  everywhere).
- S2: [MacUpdate — NotchNook vs Alcove](https://www.macupdate.com/comparisons/notchnook-vs-alcove-whats-the-best-macbook-notch-app-in-2026).
- S3: [Droppy — notch apps compared](https://getdroppy.app/blog/best-mac-notch-apps-2026).
  Alcove: HUDs, Now Playing, Focus, calendar, battery, devices, lock
  screen, swipe gestures, shelf with AirDrop, weather, visualizer; $17.
- S4: [NotchNook on Product Hunt](https://www.producthunt.com/products/notchnook)
  and [Seam vs NotchNook](https://getseam.app/blog/seam-vs-notchnook).
  NotchNook: file tray + AirDrop, calendar, Shortcuts widget, mirror,
  system HUDs, timers, to-do; $25 or $3/month.
- S5: [boring.notch releases](https://github.com/TheBoredTeam/boring.notch/releases).
  2026 items: mirror camera selection, a reworked settings navigation with
  sections, permission checks.
- S6: [OneNotch vs Alcove](https://www.tryonenotch.com/blog/onenotch-vs-alcove)
  — OneNotch: clipboard, screenshots / OCR, AI status.
- Earlier sources still used: [MacNotch comparison](https://macnotch.io/compare/best-mac-notch-apps)
  (12+ players, notification inline / voice reply);
  [SlimHUD discussion](https://github.com/AlexPerathoner/SlimHUD/discussions/23)
  (HUD hiding).

## Legend

- **BETTER:** ahead of the best public competitor.
- **PARITY:** matches it.
- **PARTIAL:** present but weaker.
- **MISSING:** not implemented.
- **NOT ROBUST:** only possible through private or brittle means, which we
  decline.
- **NOT PLANNED:** out of scope.

"Before" is `4afcaa8` (start of this pass); "RC" is the end of branch
`release-candidate-hardening`.

## Notifications

| Capability | Best public competitor | Before | RC | Evidence |
|---|---|---|---|---|
| Real macOS + iPhone-mirrored notifications | Alcove, DynamicLake, MacNotch (S1: others "not stated") | BETTER | BETTER | Live: a real Notification Center banner was captured and shown over music; `UnifiedPresentationTests` |
| One presentation system (notifications as activities with priorities) | not public | PARTIAL (two presenters) | BETTER (single `ActivityEngine` + `ActivityPolicy`) | `UnifiedPresentationTests`; live: a notification waited for an open dashboard, then showed |
| Stack / grouped messages | not public | PARTIAL (count only) | PARITY (merged group: the peek shows the newest message, expanded shows up to 4 rows) | `NotificationStackTests`; render |
| Actions / reply | MacNotch (inline + voice reply) | PARTIAL | PARTIAL (the app's own banner actions are forwarded; no in-island text reply, because there is no public API to send one) | `PremiumNotificationTests` |
| Link preview | none public | BETTER | BETTER | domain-first; titles opt-in |

## Media

| Capability | Best public competitor | Before | RC | Evidence |
|---|---|---|---|---|
| Players | MacNotch (12+), boring.notch (MediaRemote) | PARITY | PARITY | mediaremote-adapter; Spotify / Music fallback |
| Lyrics | Notchy (S1 "yes"); others not stated | PARITY (one line) | BETTER (full view that follows the song, pauses on manual scroll, Resume) | `MediaDepthTests`; render |
| Artwork palette | boring.notch | PARITY | PARITY+ (palette engine, WCAG 4.5:1 accents) | `MediaDepthTests`, `BrandTests` |
| Queue | "Up Next" in one app (OneNotch article) | PARTIAL | PARTIAL (position only; MediaRemote exposes no list — shown as a capability, not faked) | `NowPlayingContent.QueueCapability` |
| Visualizer | Alcove (S3), DynamicLake | PARITY | PARITY (10 fps under Reduce Motion) | `AccessibilityMotionTests` |

## Peek-first compact actions

| Capability | Best public competitor | Before | RC | Evidence |
|---|---|---|---|---|
| Timer: pause / +1 min / cancel from the wings | NotchNook timers (S4), Notchy | MISSING (dashboard only) | PARITY | `PeekFirstTests` |
| Calendar: Join from the heads-up | not public | MISSING | BETTER (known https meeting hosts only, so it never opens arbitrary pages) | `PeekFirstTests` |
| Agent approve from the card | OneNotch / Notchy "AI status" (S1, S6) | BETTER | BETTER (+ signed registration, see `INTEGRATION_SECURITY.md`) | `IntegrationSecurityTests`; live round trip |
| AirPods battery, weather, media seek, notification action | Alcove (S3) | PARITY | PARITY | existing suites |

## Clipboard

| Capability | Best public competitor | Before | RC | Evidence |
|---|---|---|---|---|
| History, search, previews | Atoll, Droppy, OneNotch, Notchy (S1) | PARITY | PARITY | `Milestone4Tests` |
| Boards / collections | Paste-style apps; no notch competitor states it | MISSING | BETTER | `ClipboardDepthTests` |
| Ignore list, private mode, expiry, limits, image / file exclusion | not stated (S1) | PARTIAL (concealed types only) | BETTER | `ClipboardDepthTests` |
| Encrypted history at rest | not stated | MISSING | BETTER (AES-GCM, key in the Keychain; honest scope in Settings) | `ClipboardDepthTests` (round trip, tamper, key loss) |

## Screenshots

| Capability | Best public competitor | Before | RC | Evidence |
|---|---|---|---|---|
| Area / window / screen, OCR | OneNotch, Notchy, Brow (S1, S6) | PARITY | PARITY | `ScreenshotWorkspaceTests` |
| Annotation: blur, text, numbered steps, redact | CleanShot-class apps; notch apps not stated | PARTIAL | PARITY | `ScreenshotDepthTests`; render |
| Background / padding export | CleanShot-class apps | MISSING | PARITY | `ScreenshotDepthTests` |
| UI element capture (Accessibility) | not public | MISSING | PARTIAL — EXPERIMENTAL (live probe: the hit test sees through the overlay and the event tap is created; a full click-through wasn't driven, to avoid clicking in the user's apps) | `ScreenshotDepthTests`; `elementProbe` |
| Scrolling capture | CleanShot | MISSING | NOT ROBUST (it would mean driving other apps' scroll views) | — |

## Live activities and HUDs

| Capability | Best public competitor | Before | RC | Evidence |
|---|---|---|---|---|
| Volume / brightness HUD | Alcove, NotchNook (S3, S4) | PARTIAL | PARTIAL (volume replacement is opt-in experimental; brightness is NOT ROBUST) | Settings badges it "Experimental" |
| Battery, devices, privacy, Focus | Alcove (S3), Atoll | PARITY / PARTIAL (Focus) | unchanged | existing suites |
| Lock screen | Alcove, Atoll (S1) | NOT ROBUST | NOT ROBUST (private SkyLight) | — |

## Product quality

| Capability | Best public competitor | Before | RC | Evidence |
|---|---|---|---|---|
| Settings organisation | boring.notch reworked sections (S5) | PARITY | BETTER (grouped sidebar, Off / permission warnings, per-row Experimental / shortcut / permission) | `SettingsPaneTests`; screenshot of our own window |
| Permission center | not public | PARITY | BETTER (Granted / Not Granted / Unavailable / Not Needed; Automation read without prompting) | `PermissionCenterTests` |
| System accessibility settings (Reduce Motion / Transparency, Increase Contrast, Differentiate Without Color) | not stated anywhere | PARTIAL | PARITY+ | `AccessibilityMotionTests` |
| Localization readiness | not stated | MISSING | PARTIAL (catalog + lint + tests; English only; model strings pending) | `LocalizationTests`, `docs/LOCALIZATION.md` |
| Integration security | not public | PARTIAL (allow list) | BETTER (per-integration tokens, only SHA-256 digests stored in the Keychain, code-signing binding, rate limits, replay guard) | `IntegrationSecurityTests` |
| Updates | Alcove / NotchNook (paid apps ship updaters) | MISSING | MISSING (deliberate; Sparkle evaluated, no fake updater) | `docs/RELEASE_PIPELINE.md` |
| Price | Alcove $17, NotchNook $25 (S3, S4) | — | undecided | — |

## Remaining gaps, most important first

1. In-app updates (Sparkle not integrated).
2. In-island notification reply (no public API).
3. Lock-screen presence (private API only; declined).
4. Brightness HUD replacement (no robust approach).
5. Scrolling capture (declined).
6. Full media queue (not exposed by MediaRemote).
7. Localization of model-level strings.
