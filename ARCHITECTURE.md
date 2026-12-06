# Architecture

## Data flow

```
   com.apple.notificationcenterui, com.apple.UserNotificationCenter (+ confirmed owner)
                          │  AXObserver callbacks (triggers only)
                          │  + 2 s window-list probe (fallback)
                          ▼
 ┌────────────────── NotificationCapture ───────────────────┐
 │ AccessibilityNotificationSource                          │
 │   AXObserverSession ── trigger ──▶ AXSnapshotter         │
 │                                   (background queue)     │
 │                                        │ AXApplicationSnapshot
 │                                        ▼                 │
 │                               NotificationParser (pure)  │
 │                                        │ ParsedNotification
 │                                        ▼                 │
 │                          NotificationDeduplicator (TTL)  │
 │                                        │                 │
 │                   ApplicationIconResolver (name → id/icon)│
 │                                        │ CapturedNotification
 └────────────────────────────────────────┼─────────────────┘
  MockNotificationSource ─────────────────┤   (AsyncStream per source)
                                          ▼
                        NotificationRouter (settings: on/off, per-app mute)
                                          │
                                          ▼
 ┌──────────────────────── Notch ────────────────────────────────┐
 │ NotchPresentationController  notification semantics:          │
 │   queue, same-sender merge, phase, timer, hover pause, dwell   │
 │        │ onStateChange(NotificationPresentationModel)          │
 │        ▼                         ▲ NotificationInputHandling   │
 │ IslandCoordinator ── single owner of shell, input, panel ──────│
 │        │ submit(.notification(model)), locks                   │
 │        ▼                                                       │
 │ ActivityEngine  (every activity; priority + ActivityPolicy)    │
 │        ▲ HUD, media, status, timers, agents, dashboards…       │
 │                                                                │
 │ NotchWindowController ── NotchPanel ── NotchContainerView      │
 │   NotchGeometryResolver              └ NotificationIslandView  │
 └────────────────────────────────────────────────────────────────┘
```

The capture layer knows nothing about presentation and vice versa; they meet
only at `CapturedNotification` and the `NotificationSource` protocol.

## One presentation model

Everything on the island — notifications included — is an `IslandActivity`
in the `ActivityEngine`:

- **Arbitration** (`ActivityEngine.winner`, pure): priority, then recency;
  the shown activity's `ActivityPolicy` may refuse a takeover. Refused
  arrivals *wait* and take over when the interaction ends.
- **ActivityPolicy**: interruptibility (e.g. dashboards yield only to
  privacy), restoration (a track-change peek is discarded when covered),
  interaction lock (scrubbing or an open dashboard defers lower arrivals),
  coalescing (`refresh` / `keepPosition`), dismissal (TTL or user/source).
- **Notifications**: `NotchPresentationController` keeps the notification
  semantics and publishes a `NotificationPresentationModel` on every change;
  the coordinator submits it as `.notification(model)`. The view renders
  notifications from that model, never from the presenter.
- **IslandCoordinator** owns the shell, routes pointer / tap / swipe /
  Escape to whatever owns the island (a notification's input goes to its
  presenter through `NotificationInputHandling`), and shows / hides the
  panel only from the engine's state.
- Presentation is gated in one place: `canPresentNotification` = engine
  policy (`wouldDisplay`) + `notificationsAllowed` (screen lock).

## Composition

`AppEnvironment` constructs, connects, starts and stops. Behavior lives in:

| Owner | Responsibility |
|---|---|
| `IslandCoordinator` + `ActivityEngine` | What the island shows and who gets input |
| `ActivityModuleCoordinator` | System events and module state → activities; modules run only while a setting needs them |
| `ProductivityCoordinator` | Screenshots, OCR, translation, dictation, their shortcuts |
| `AppLifecycleCoordinator` | Sleep, screen lock, activity server, clipboard shortcut, dashboard-driven modules |
| `PermissionCoordinator` | Accessibility trust → notification capture; icon cache warm-up |
| `DebugEnvironment` (DEBUG) | Debug commands, diagnostics, renders |
| `Brand/ProductIdentity`, `ProductPaths`, `StorageMigrator` | Names, namespaces, paths, rename migration |
| `Brand/AppSymbol`, `BrandAssets`, `AccentPolicy` | Menu bar symbols, drawn marks / privacy line, where color may appear |
| `Settings/PermissionCenter` | Four-state permission model (Granted / Not Granted / Unavailable / Not Needed) from a `PermissionContext`; never prompts |

## Release-candidate additions

- **Peek-first actions.** A hovered timer lays out as `timerStrip`
  (pause / +1 min / cancel); a calendar heads-up carries a
  `StatusContent.Action` (Join).
  - `MeetingLinks` only accepts https URLs on known meeting hosts.
  - Timers take hover in `IslandCoordinator` but never expand.
- **Clipboard.**
  - `ClipboardPolicy` (pure) decides what is recorded: ignored apps,
    image / file exclusion, count limit, expiry.
  - `ClipboardStore` adds boards and private mode (the pasteboard isn't
    read).
  - Persisted history is a `ClipboardArchive` v2, optionally sealed by
    `ClipboardVault`: AES-GCM with a Keychain key. Only the real history
    file uses the Keychain.
- **Screenshots.**
  - `AnnotationMark` gains the blur, text and step tools.
  - `ExportFrame` adds a background and padding on export.
  - `ElementPicker` (experimental) combines an Accessibility hit test, a
    click-through outline window and a session event tap for the one
    choosing click, then captures with `screencapture -R`. It reads frames
    only.
- **Localization.** `Bartu/Localizable.xcstrings` is in the
  app bundle, where lookups happen. `scripts/sync-strings.sh` fills it from
  compiler-extracted strings; `lint-strings.sh` and `LocalizationTests`
  keep it valid. See `docs/LOCALIZATION.md`.
- **Release.** `scripts/release.sh` → `build-dmg.sh` → `notarize.sh` →
  `generate-appcast.sh`. See `docs/RELEASE_PIPELINE.md`.

## Targets

| Target | Contents |
| --- | --- |
| `BartuKit` (framework / SwiftPM library) | All app code. Internal by default; `BartuApp.run()` is the only public symbol. |
| `Bartu` (app) | `main.swift`, Info.plist, entitlements, asset catalog. |
| `BartuKitTests` | swift-testing unit tests (`@testable import BartuKit`). |

`project.yml` (XcodeGen) and `Package.swift` describe the same three targets,
so the code builds with Xcode or with only the Command Line Tools.

## Components

### App/
- **AppMain** — public entry point; installs `AppDelegate`.
- **AppDelegate** — accessory activation policy, onboarding on first launch,
  settings window.
- **AppEnvironment** — composition root; creates every long-lived object once
  and wires callbacks. Reacts to permission changes (start/stop capture) and
  settings changes (reset / re-layout).
- **StatusItemController** — menu bar icon and menu (DEBUG submenu included
  only in debug builds).
- **Brand/** — see Composition (`ProductIdentity` replaced `AppIdentity`).

### Models/
- **CapturedNotification** — normalized notification (+ `coalescedCount`,
  `applicationKey`, `coalescingKey`, `merging`, `redactedDescription` for logs).
- **NotificationOrigin** — `macApplication`, `iPhoneMirroring`, `unknown`.
- **NotificationDisplayModel** — what the island shows (primary / secondary /
  body / caption / badge); one generic rule covers chat, mail and other apps.

### NotificationCapture/
- **NotificationSource** — protocol (`start() async throws`, `stop()`,
  `events: AsyncStream<CapturedNotification>`).
- **AccessibilityNotificationSource** — watches several processes
  (`[AXObservedProcess]`: pid, bundle id, application element, observer);
  lifecycle (attach, re-attach on launch / terminate / wake, pause on
  permission loss), trigger coalescing, fallback poll, seeding, bulk-reveal
  guard, enrichment, emission. Exposes observable diagnostics for the Debug tab.
- **NotificationProcesses** — candidate banner owners (confirmed owner first,
  then `com.apple.notificationcenterui`, `com.apple.UserNotificationCenter`)
  and discovery of running notification-related processes (logged only).
- **AX/AXObserverSession** — `AXObserver` wrapper (C callback → Swift closure).
- **AX/AXSnapshotter** — copies AX trees into `AXNodeSnapshot` on a private
  queue with budgets (depth / node count) and a 1 s messaging timeout.
- **AX/AXSnapshot** — Codable snapshot types (also the JSON dump format).
- **AX/AXSupport** — attribute names, multi-attribute reads, value decoding.
- **NotificationParser** — pure heuristics (see README). Configurable keywords.
- **NotificationTextNormalizer** — strips bidi/zero-width characters, NFC,
  whitespace collapsing.
- **NotificationDeduplicator** — fingerprint + TTL cache.
- **AccessibilityPermissionManager** — trust state, one-time system prompt,
  System Settings deep link, change detection (distributed notification +
  1 Hz polling only while waiting + 15 s watchdog).
- **NativeBannerSuppressor** — experimental: presses the banner's Close
  action (localized names) after capture.
- **NotificationRouter** — sources → settings filter → presentation.

### Notch/
- **IslandMetrics / IslandPresentationMode** — per-mode design tokens and
  size bounds (`notificationPeek`, `expanded`; `dashboard`, `hud`,
  `compactActivity`, `dragTarget` reserved).
- **NotchGeometry / NotchGeometryResolver** — notch rect from
  `safeAreaInsets.top` and `auxiliaryTopLeftArea` / `auxiliaryTopRightArea`
  of the built-in display; simulated geometry for displays without a notch.
- **IslandLayout / IslandLayoutCalculator** — island size from measured text
  (same `NSFont`s the views render with); panel size depends only on geometry.
- **NotchStyle** — every tunable constant (sizes, radii, fonts, opacity,
  timings, queue size, TTL).
- **IslandAnimation** — animation kinds, `PresentationTiming`,
  `IslandAnimationProfile` (per intensity), SwiftUI / immediate animators.
- **NotchPresentationController** — the state machine
  (`hidden → appearing → expanded → dismissing`), queue, coalescing, dismissal
  timer, hover pause/resume, reopen-on-arrival while dismissing. All timing
  goes through an injected `PresentationScheduling` (tests use a manual clock).
- **PresentationQueue** — bounded FIFO with in-place same-sender coalescing.
- **PresentationScheduler** — one sleeping task per timer; nothing when idle.
- **NotchPanel** — borderless, non-activating, all-Spaces, full-screen
  auxiliary `NSPanel` at level 500 (above the menu bar and pop-ups; `.screenSaver` would refuse file drops); key only for the clipboard search, never main.
- **NotchContainerView** — AppKit hover tracking (`.activeAlways`, island
  rect only) and trackpad swipe-up.
- **NotchWindowController** — creates the panel lazily, positions it over the
  notch, orders it out when idle, follows screen/wake/Space changes.

### UI/
- **NotificationIslandView** — black `NotchShape` shell sized to notch or
  island; content laid out at final size and clipped by the shell.
- **NotchShape** — flat top, concave top flares, large bottom corners;
  animatable radii.
- **NotificationContentView / AppIconView** — icon + text row, monogram
  fallback.
- **SettingsView / OnboardingView / WindowControllers**.

### Services/
- **ApplicationIndex / ApplicationIconResolver** — installed-app index (incl.
  localized names), running-app lookup, icon cache.
- **NotificationActivator** — click handling behind `NotificationActivating`.
- **SystemNotificationBundleIndex** — Apple notification bundles, their
  localized names and `UNNotificationIcons` artwork.
- **OfficialAppIconService / AppStoreClient / OfficialArtworkCache** —
  official App Store artwork (exact lookup, verified search, 30-day cache).
- **RemoteNotificationIdentityProvider** — optional mirrored-store identity
  (needs Full Disk Access; never requested).
- **IconCoverageRecorder** — per-app identity/icon coverage and failure reasons.
- **LaunchAtLoginManager** — `SMAppService.mainApp`.

### Debug/ (DEBUG-only unless noted)
- **MockNotificationSource / NotificationFixtures** — simulated notifications
  (also used by the release "Show Test Notification" item).
- **AXTreeDumper** — manual text + JSON dumps with parser results.
- **BannerOwnerDiscovery** — armed by "Auto-Dump on Next Notification":
  CGWindowList baseline + 100 ms diff for ≤ 10 s, picks the likely banner
  window, dumps its owner and the notification processes at +0/100/300/700 ms,
  writes `summary.txt` / `cgwindows.json`, persists the confirmed owner.
- **ProcessAXDiagnostics** — one process's full AX picture (`AXWindows`,
  `AXChildren`, focus, hit tests with ancestor chains, geometry matches).
- **DebugController** — dumps (now / delayed / next notification), real test
  notification via `osascript`, scripted commands over a distributed
  notification, geometry overlay, ⌃⌥⌘N hotkey.
- **GeometryDebugOverlay**, **DebugHotKey**.

## Activity API and agent status (Milestone 9)

```
tool / hook ─▶ scripts/notch-activity ─▶ nc -U activity.sock ─▶ ActivitySocketServer ─▶ ExtensionHub ─▶ ActivityEngine
                    ▲                                              (peer PID → app)       (trust, limits)   .external(…)
                    └──────────── {"action":"approve"} ◀──────────────────────────── button click ◀───────── ExternalActivityView
```

- **`ActivitySocketServer`:**
  - Unix-domain socket, `0600`, non-blocking, on its own dispatch queue.
  - Newline-delimited JSON with a 16 KB line cap, 20 lines/s per
    connection and 16 connections.
  - `LOCAL_PEERPID` → `ActivitySender.identify` walks `kinfo_proc`
    parents to the enclosing `.app` (the trust key).
- **`ExternalActivityRequest.parse`:** validates and sanitizes (clipped
  text, clamped progress, ≤ 3 actions, SF Symbol / bundle-id character
  whitelist).
- **`ExtensionHub`:**
  - Unknown sender: the request is queued and an Allow / Deny prompt is
    shown (`trust:` activity).
  - Decisions persist in UserDefaults.
  - Allowed senders' activities become `.external` at a priority capped
    below `.notification` (`ExternalActivity.priority`).
  - Finished states last 8 s; at most 20 activities (oldest evicted).
  - Clicks: `perform` replies `{"id","action"}` on the originating
    connection; "open" activates the declared app.
- **`ExternalActivityView`:** wings (icon · state symbol with
  variable-color animation while working · elapsed) or a card (hover,
  click, or attention states).
- **Hook adapters:** `scripts/claude-code-notch-hook` (UserPromptSubmit /
  Notification / Stop) and `scripts/codex-notch-notify` (`notify`).

## Screenshot / OCR, translation, dictation (Milestone 8)

These are separate services in `Modules/Productivity`, outside the
notification pipeline; all three share the `.textResult` card
(`TextResultView`, height from measured lines, capped at 6).
- **`CaptureService`:** `screencapture -i [-W] -x` (system selection UI;
  Screen Recording is requested by macOS on first use).
  - Screenshots go to the shelf cache folder.
  - OCR: a temporary PNG → `VNRecognizeTextRequest` (accurate, language
    correction, automatic language) → the file is deleted.
- **`TranslationService`:**
  - Reads the AX `kAXSelectedTextAttribute` of the focused element; no
    clipboard fallback.
  - `NLLanguageRecognizer` picks the source; the target is the preferred
    language, or English when the text is already in it.
  - `LanguageAvailability` must be `.installed`, then
    `TranslationSession(installedSource:target:)` runs on-device. There
    is no network provider.
- **`DictationService` over `SpeechEngine`:**
  - `OnDeviceSpeechEngine` uses `SFSpeechRecognizer` with
    `requiresOnDeviceRecognition` and an `AVAudioEngine` tap.
  - Explicit toggle; the microphone stops on toggle, a final result, or
    lock.
  - `ownsMicrophoneUse` suppresses the Milestone 3 microphone notice for
    dictation's own use.
- **Shortcuts:** ⌃⌥⌘T / ⌃⌥⌘D / ⌃⌥⌘O via `GlobalHotKey` ids 2–4
  (Settings toggle).

## Displays, gestures, lock screen (Milestone 7)

- **Display choice:**
  - `NotchGeometryResolver.resolve(noNotchBehavior:choice:disabledDisplays:pointer:)`
    picks a screen: automatic (notched built-in first), main, or the
    pointer's display, skipping disabled displays (CGDisplay UUIDs from
    `NSScreen.displayUUID`).
  - Notched screens get physical geometry; others get pill geometry.
- **Pill geometry:**
  - A zero-width, 32 pt "notch" header row
    (`NotchStyle.pillHeaderHeight`), so every layout built around the
    notch keeps working and compact wings join into one pill.
  - `NotchGeometry.isPill` switches the shell to a fully rounded
    `RoundedRectangle`, removes flares, starts notification content at
    the top, and insets the island 6 pt (`islandTopInset`); hover rects
    follow the inset.
- **Gestures:** `settings.swipeGesturesEnabled` gates
  `NotchWindowController.handleSwipe`, with
  `NSHapticFeedbackManager` `.levelChange` when enabled;
  `IslandCoordinator.hoverExpandsMedia` gates the media hover strip.
- **Lock screen:** the `com.apple.screenIsLocked` / `…Unlocked`
  distributed notifications call `NotchWindowController.setSuspended`.
  - The panel is ordered out and dashboards closed; `canPresent` stays
    false, so notifications queue.
  - On unlock, the queue resumes and the live activity comes back. The
    camera stops on lock.
  - No private lock-screen APIs.

## Stats and Tools (Milestone 6)

- **`SystemCounterReader`:**
  - Counters come from `host_processor_info` (CPU ticks),
    `host_statistics64` (memory "used" as in Activity Monitor: app +
    wired + compressed), `getifaddrs` (interface byte counters), root
    volume resource values (disk), and IORegistry `IOAccelerator` →
    `PerformanceStatistics` → "Device Utilization %" (GPU, nil where not
    reported).
  - `SystemStatsSample.derive` computes percentages and rates from two
    snapshots; counter resets give 0, not a negative spike.
- **`StatsModule`:** sampling is driven by consumers. The dashboard
  samples every 1 s and the opt-in compact display every 3 s; with no
  consumer there is no timer and no reads. The dashboard consumer follows
  `IslandCoordinator.dashboard`.
- **`ColorPickerModule`:** `NSColorSampler` (the system loupe, no Screen
  Recording permission); `PickedColor` formats HEX, RGB and HSL.
- **`MirrorController`:** `CameraControlling` (`AVCameraController` in the
  app, a fake in tests).
  - It starts only from the "Start Mirror" click (permission requested
    then).
  - It stops on tab change / dashboard close (`dashboardTabChanged`),
    view disappearance, screen sleep, session resign, and app
    termination.
  - `ownsCameraUse(at:)` suppresses the Milestone 3 camera notice for the
    mirror's own use, for 3 s after stopping.

## Today and Timers (Milestone 5)

- **`TimerStore`:**
  - Countdown, stopwatch and Pomodoro are date-based
    (`elapsedBeforeRun` + `runningSince`), persisted, and restored at
    launch.
  - One scheduled wake-up for the earliest end; nothing while none runs.
  - `primary` is the soonest-ending timer. It is shown as `.timer` at
    `activeTimer` priority (12, above passive media); its 1 s clock is a
    `TimelineView` that runs only while visible.
  - Completion is a `timerDone` status at `timerCompletion` priority (25,
    between device connection and track change), plus the "Glass" sound.
- **`CalendarModule`:**
  - EventKit is wrapped in `CalendarProviding`: `EventKitCalendarProvider`
    in the app, a fake in tests, `DebugCalendarProvider` for visuals.
  - Access is requested only from a user action (Settings or the
    dashboard button).
  - `refresh()` runs on `EKEventStoreChanged` and `NSCalendarDayChanged`.
  - Nudges at start − 10 min and at start, one scheduled wake-up, never
    repeated, and no stale burst after launch or wake.
- **`WeatherModule`** (updated in Release Gate B):
  - Provider-agnostic: `WeatherProviding` (production `WeatherKitProvider`,
    Apple WeatherKit) and `WeatherPlaceSearching` (production
    `MapKitPlaceSearch`). The model uses Bartu's own `WeatherKind`; the UI
    never sees WeatherKit types. `WeatherKitMapping` is pure.
  - Coordinates rounded to 2 decimals; °F where the locale uses it.
  - Failures are typed (`WeatherFailure`); the last snapshot stays visible
    as stale, automatic retries back off 5 → 60 min.
  - Attribution (`WeatherProviderAttribution`, from
    `WeatherService.attribution`) is cached and shown by
    `WeatherAttributionView` in the Weather tab and in Settings.
  - 30-minute staleness threshold; refreshed when the Today tab opens,
    and hourly only while the compact weather is on.
  - The snapshot is cached in UserDefaults; offline keeps the last
    snapshot.
- **Dashboard tabs** are now Today, Timers, Shelf and Clipboard. Only the
  selected tab shows its title. A tap on a compact activity opens the
  matching tab (`IslandCoordinator.dashboardTab(for:)`), and the menu bar
  has "Open …" items.
- **DEBUG `DebugRenderer`** renders island views offscreen with
  `ImageRenderer`. `IslandScroll` becomes static under
  `islandStaticLayout`, because `ImageRenderer` can't draw scroll views.
  Visual reviews therefore never capture the user's screen.

## Dashboard: shelf and clipboard (Milestone 4)

- **Dashboard state:** `IslandCoordinator.openDashboard(tab, keyFocus:)`
  submits a `.dashboard(tab)` activity at `urgent` priority. It is closed
  by Esc, a click outside, the shortcut, or pointer exit for dashboards
  opened by pointer.
  `NotchPresentationController.canPresent` holds new notifications in the
  queue while it is open (`resumeIfPending` shows them afterwards).
- **Drag in:**
  - `FileDragWatcher`: global `leftMouseDragged` / `leftMouseUp` monitors,
    idle cost zero. It reads the drag pasteboard's *types* once per
    session, and when a file drag enters the zone around the notch it
    opens the shelf as a drop zone.
  - The drop itself is SwiftUI `onDrop(of: [.fileURL])` on the island
    shell, because the hosting view is the AppKit drag destination.
  - **Window level:** measured with a real cross-app drag on macOS 27,
    windows at level ≥ 999 are never offered as drag destinations. The
    panel therefore uses level 500 (`NotchStyle.windowLevel`).
- **`ShelfStore`:** keeps bookmarks, never file bytes.
  - Duplicates move to the front; missing files are pruned; the maximum
    is 50 items.
  - Retention is memory-only by default, or timed (then the references
    are saved in UserDefaults).
  - Only `isGenerated` conversions (in Caches/…/Shelf) are ever deleted.
- **`ShelfConverter`:** the conversions offered are the ones ImageIO can
  write at runtime (`CGImageDestinationCopyTypeIdentifiers`); PDFKit
  handles images → PDF and PDF → PNG.
- **`ClipboardStore`:**
  - Checks `changeCount` every 0.75 s with 0.25 s tolerance (measured:
    6 µs per read, 0.0 % idle CPU).
  - `ClipboardReader` skips nspasteboard.org concealed / transient /
    auto-generated types and known password-manager markers.
  - Up to 60 unpinned items; pins kept.
  - Its own paste-backs are never re-captured.
  - Persistence is opt-in (JSON in Application Support with complete file
    protection).
- **Keyboard:**
  - ⌃⌘V is a Carbon hot key (`GlobalHotKey`, id-scoped so several can
    coexist) and needs no permission.
  - The panel becomes key without activating the app (`allowsKey`).
  - A local key monitor handles Esc, ↑ / ↓, Return and typing into the
    search (synthetic and real keys alike; the text system isn't used
    because the app stays inactive).
  - Paste = pasteboard write, close, then ⌘V posted to the still-frontmost
    app (requires Accessibility, already granted).

## Status activities (Milestone 3)

All four modules produce `StatusContent` (`Modules/Status`). A pure
`…Rules` / `…Detector` maps each event to an activity: id, priority,
duration and content. `AppEnvironment.showStatus` submits it to the
`ActivityEngine`. `StatusContentView` renders it:
- wings (glyph | value, optional battery glyph) when there is no title;
- wings plus a strip (title · subtitle, level chips) when there is one.

| Module | Signal | Cost | Priority |
|---|---|---|---|
| `PowerMonitor` | `IOPSNotificationCreateRunLoopSource` + `PowerEventDetector` (baseline, charger, 20 % / 10 % crossings, fully charged) | event-driven | deviceConnection; urgent at 10 % |
| `AudioDeviceMonitor` | CoreAudio `kAudioHardwarePropertyDevices` (Bluetooth transport); batteries from one `system_profiler -json` run per connection | event-driven, 0.4 s settle | deviceConnection |
| `PrivacyMonitor` | CoreAudio input `DeviceIsRunningSomewhere`, CoreMediaIO `kCMIODevicePropertyDeviceIsRunningSomewhere`; `SensorStateFilter` (0.5 s debounce, silent baseline) | event-driven | criticalPrivacy on start (2.5 s) |
| `FocusMonitor` (experimental) | kqueue on `~/Library/DoNotDisturb/DB`, `FocusParser` (Assertions.json + ModeConfigurations.json) | event-driven | deviceConnection |

- A notice with a higher priority than a notification (camera or
  microphone start) takes the shell over a visible notification
  (`IslandCoordinator.notificationActive` becomes false). The notification
  morphs back when the notice ends. Its dismiss timer keeps running
  meanwhile.
- The Focus folder is TCC-protected. The app gets EPERM without a prompt
  and reports the module as unavailable.

## Design system and interaction model (Milestone 2.5)

- **Tokens:** `UI/DesignSystem/IslandDesign.swift`. Every module takes its
  values from here, with no constants in views:
  - `IslandTypography`: title 16 semibold, body 14, secondary 13,
    metadata 10.5 medium, time 10 monospaced digits
  - `IslandOpacity`, `IslandSpacing`, `IslandRadius`
  - `IslandControlSize`: 28 pt hit target
  - `IslandProgressStyle`: 2 / 4 / 8 pt
  - `MediaMetrics`, `HUDMetrics`
  - `IslandMotion` (presets below) and `IslandTiming`
  - `NotchStyle` keeps only window, geometry and behavior constants;
    `IslandMetrics` keeps the per-mode notification sizes.
- **Components:** `UI/DesignSystem/IslandComponents.swift`:
  - `IslandProgressBar`: custom scrubber. Click or drag, visible thumb
    only while interacting, accessibility value and adjustable action.
  - `IslandIconButton`: small glyph, large target, subtle hover disc.
  - `IslandSourceLabel`, `IslandMetadataLabel`, `IslandCountBadge`
  - `IslandArtwork`: continuous corner, hairline, neutral fallback.
  - `IslandCompactRow`, `IslandLevelBar`
  - `IslandPlaybackIndicator`: Core Animation, so it costs 0 % CPU.
- **Pointer:** SwiftUI hover is unreliable in a non-activating panel of an
  inactive app. `NotchContainerView` therefore tracks the pointer with an
  `.activeAlways` tracking area (`.mouseMoved`) and publishes it through
  `IslandPointer`; components use `.islandHover { }`.
- **Interaction states** (`IslandInteractionState`): idle → compact →
  hovered → expanded → interacting.
  - Hover only discloses a little.
  - A click or swipe down opens the full panel.
  - Scrubbing holds the panel open.
  - The panel collapses on a click outside (a global mouse-down monitor,
    installed only while expanded), 1.2 s after the pointer leaves, or on
    a swipe up.
  - A notification expands on hover only if that reveals something
    (`IslandLayoutCalculator.expansionRevealsMore`).
- **One shell:** `NotificationIslandView` draws a single `NotchShape` whose
  size belongs to whichever owner is visible: the notification, else the
  activity, else the notch.
  - The coordinator keeps the best non-notification activity open *under*
    a notification (`ActivityEngine.best(where:)`, `onChange`).
  - So music → notification → music morphs one island, and contents
    crossfade in about 100 ms.
- **Motion presets:**

  | Preset | Spring response / damping |
  |---|---|
  | notificationPeek | 0.36 / 0.86 |
  | compactHover | 0.30 / 0.90 |
  | expandPanel | 0.42 / 0.84 |
  | collapsePanel | 0.32 / 1.0 (no overshoot) |
  | activitySwitch | 0.40 / 0.90 |
  | hudPeek | 0.28 / 0.88 |

  Content moves with `contentIn` (0.18 s, 0.05 s delay) and `contentOut`
  (0.12 s).
- **Media commands** go through `NowPlayingTransport`: `AppleScriptTransport`
  in the app, a fake in tests, `SimulatedTransport` for DEBUG demo tracks.
  - Commands are optimistic: the UI updates at once and the player's
    notification confirms.
  - `canSeek` requires a known duration and position, and access that is
    not denied.

## Activities (Milestone 2)

```
SystemLevelMonitor ──┐ (CoreAudio listeners, media-key monitor)
NowPlayingModule ────┼─▶ ActivityEngine ─▶ IslandCoordinator ─▶ ActivityIslandView
(DEBUG commands) ────┘   priority / TTL     open, close, hover     (wings / card)
NotchPresentationController ── willPresent/didHide ──▶ "notification" activity (priority 50)
```

- `Core/ActivityEngine.swift`: every live activity by id. Submitting an
  existing id replaces it (coalescing). The winner is the highest priority,
  then the most recently updated. When the winner ends or expires, the next
  one comes back. There is one scheduled timer for the earliest expiry and
  none when idle. `onDisplayedChange` is synchronous, so the window
  controller can decide immediately whether to order the panel out.
- `Notch/IslandCoordinator.swift`: renders the engine's winner unless it is
  the notification. It keeps the activity during the close animation, asks
  for the panel (`needsPanel`), releases it (`panelMayHide`), and expands
  the media wings to the card after a 0.25 s hover.
- `Notch/ActivityLayout.swift`: compact wings at exactly notch height with
  a centered notch gap, and a media card that hangs below the notch.
- `Modules/SystemHUD/SystemLevelMonitor.swift`: CoreAudio volume and mute
  listeners on the default output device, re-attached on device changes.
  Brightness keys come from `NSEvent` system-defined events. The level is
  read through private DisplayServices, which is optional.
- `Modules/NowPlaying/`:
  - Spotify and Music distributed notifications are parsed by the pure
    `NowPlayingPayload`.
  - `NowPlayingModule` maps them to activities: a track-change peek at
    priority 20 for 4 s, compact at priority 10 while playing, a 6 s grace
    period after pause, and immediate end on stop.
  - Controls and artwork go through `osascript` off the main thread.
  - Artwork is fetched only when Automation access is already granted
    (`AEDeterminePermissionToAutomateTarget`, no prompt).
- The playing indicator uses repeating Core Animation animations, so the
  render server animates it and the app stays at 0 % CPU while music plays.

## Animation sequence

```
t = 0       willPresent: panel ordered front, shell rendered at notch size
t = 34 ms   shell spring → island size (response 0.48, damping 0.76)
t = 134 ms  content fades in (opacity, blur 7 → 0, scale 0.93 → 1, y −8 → 0)
t = 0.55 s  phase = expanded
t = 5 s     content fades out (0.14 s)
t = 5.14 s  shell critically-damped spring → notch size
t = 5.62 s  panel ordered out (or next queued notification presented)
```

"Subtle" intensity uses a nearly critically damped open spring and smaller
content offsets. Arrivals while dismissing retarget the running springs; the
pointer entering a dismissing island brings it back.

## Threading

Everything UI-facing is `@MainActor`. AX IPC runs on `AXSnapshotter`'s serial
queue; results come back to the main actor via `async`. The project builds in
Swift 6 language mode with complete strict-concurrency checking and no
warnings.

## Extension points

- New capture technique → implement `NotificationSource`, attach it in
  `AppEnvironment.start()`.
- Clicking the original banner → implement `NotificationActivating`.
- Banner suppression → `NativeBannerSuppressing`.
- Awareness of other notch apps → gate presentation before it starts.
- Notification history / stack UI → subscribe to `NotificationRouter`.
