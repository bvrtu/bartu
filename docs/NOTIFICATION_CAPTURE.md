# Notification capture and presentation internals

Moved from the README during the release-candidate pass (content kept,
headings demoted). Current architecture: `ARCHITECTURE.md`.

### Presentation modes and sizing

The island's size follows *intent* (`IslandPresentationMode`, `IslandMetrics`):

| Mode | When | Size |
| --- | --- | --- |
| `notificationPeek` | a notification arrives | intrinsic: ≈300–365 pt for one body line, ≤390 pt for two, hard cap 410 pt; ≈62–76 / 76–90 pt below the notch |
| `expanded` | pointer rests on the peek (~0.45 s, setting) | up to 460 pt, full message (≤6 lines), subtitle |
| `dashboard`, `compactActivity`, `hud`, `dragTarget` | reserved for later milestones | — |

`IslandLayoutCalculator` measures the sender, source label and message with
the same fonts the views use and picks the smallest width that fits; a long
sender with a short message truncates instead of widening the island. The
close control is an overlay on the icon corner, visible only while the
pointer is on the island, so nothing moves when it appears.

### Source identity and icon coverage

Every notification carries a `NotificationSourceIdentity` (display name, Mac
bundle id, iOS bundle id, origin, confidence `exact / high / inferred /
unknown`). Icon provenance (`AppIconSource`): `installedBundle`,
`systemBundle`, `mirroredLocalMetadata`, `officialCache`, `appStoreLookup`,
`appStoreSearch`, `knownFallback`, `monogram`.

- Apple system sources (Software Update, Login Items, Focus, Low Battery, …)
  resolve through `/System/Library/UserNotifications/Bundles`: each bundle
  declares its banner artwork in `UNNotificationIcons` (an app's icon or an
  asset-catalog image), and its localized name is indexed in the user's
  languages.
- Interruption-level labels ("TIME SENSITIVE" / "ZAMANA DUYARLI", "… CRITICAL",
  "… PRIORITY") are read from Notification Center's own localization table
  and are never taken as app names.
- App Store search accepts only: a known identity; a unique exact name; the
  top result whose name before a separator matches ("YouTube: Watch…"); or
  the top result starting with the name when its developer carries the same
  brand ("Starbucks Türkiye" by "Starbucks Coffee Company"). "Drive" (top
  result "Google Drive") is rejected.
- DEBUG › `scripts/debug-command.sh coverage` writes
  `~/Library/Logs/Bartu/IconCoverageReport.md`: every app this
  Mac has seen, its identity, icon source and — if not official — why.
  On the development Mac: **23 / 24** sources official; every inferred iOS
  bundle id matched the system's own mirrored-app records.

### How notification capture works

Apple offers no public API to observe other apps' notifications
(`UNUserNotificationCenter` only sees your own). Bartu reads what
Notification Center *displays*, through the Accessibility API:

1. `AccessibilityNotificationSource` attaches an `AXObserver` to every
   candidate banner process — a banner owner confirmed on this Mac by the
   DEBUG discovery first, then `com.apple.notificationcenterui` and
   `com.apple.UserNotificationCenter` — for window / element creation, layout
   and value changes. Callbacks are only triggers.

   What a real dump on this Mac (macOS 27.0, 26A428) shows: the banner lives
   in `com.apple.notificationcenterui`, inside a **full-screen**
   `AXWindow [AXSystemDialog]` titled "Notification Center" that only exists
   while a banner is visible:
   `AXHostingView › AXGroup › AXScrollArea › AXGroup [AXNotificationCenterBanner]`
   with `AXStaticText` children `id="title"`, `id="subtitle"`, `id="body"`,
   and actions `AXPress`, `Name:Ayrıntıları Göster`, `Name:Göster`,
   `Name:Kapat`. The same process also owns the desktop widget windows.
2. On a trigger (debounced to ~60 ms, plus one trailing re-scan 0.8 s later
   for late-filled text) `AXSnapshotter` copies Notification Center's
   windows into plain `AXNodeSnapshot` values **on a background queue** with
   a 1 s AX timeout, so a busy Notification Center can never freeze the UI.
3. `NotificationParser` (pure, unit-tested) finds notifications and their
   fields — see below.
4. `NotificationDeduplicator` drops repeats (same app + title + subtitle +
   body seen within the last 10 s; each sighting refreshes the timer).
5. `ApplicationIconResolver` maps the app *name* to a bundle identifier and
   icon (running apps, then an index of installed apps incl. localized names
   like "Mesajlar").
6. The resulting `CapturedNotification` goes through `NotificationRouter`
   (global switch, per-app mute list) to `NotchPresentationController`.

A **fallback poll** every 2 s performs a cheap window-list probe (a few AX
calls) and only triggers a full scan when Notification Center's windows
change. It exists in case AX notifications don't fire for banners on some
macOS version. Measured idle cost of the whole app: 0.0 % CPU, ~26 MB.

#### Parser strategy (no hard-coded child indices)

1. **Candidates**: the deepest elements whose `AXSubrole` contains
   "notification" and that contain text. The macOS 27 Notification Center
   binary still defines `AXNotificationCenterBanner`,
   `AXNotificationCenterBannerStack`, `AXNotificationCenterAlert`,
   `AXNotificationCenterAlertStack` and `AXNotificationListItems` (checked
   with `strings` on this Mac). If no subrole matches (Apple renamed them), a
   **structural fallback** picks banner-sized groups that contain text.
2. **Fields**: static texts whose `AXIdentifier` says what they are
   (`title`, `subtitle`, `body`, …) are mapped directly; otherwise by order —
   *title, [subtitle], body*. Buttons (Close, Options, Reply) are ignored.
3. **App name**: identifier, the banner's `AXTitle`, the part of its
   `AXDescription` that isn't one of the texts ("WhatsApp, Ayşe,
   Neredesin?" → "WhatsApp"), the icon's description, nearby ancestors.
   Unknown stays unknown; nothing is invented.
4. **Widgets are pruned first.** Desktop / Notification Center widgets live in
   the same process (`widget-local:com.apple.clock:…` identifiers, role
   description "widget" / "araç takımı"); their subtrees are removed before
   any matching, and the structural fallback needs at least two texts. The
   presence of widgets says nothing about the panel being open — the real
   macOS 27 banner window contains an empty `widgets-overlay-view`.
5. **History vs. banners**: only windows containing a history-list subrole
   (`AXNotificationListItems`, `AXShowHistoryButton`) count as the open
   Notification Center panel. Notifications already on screen when capture
   starts are not presented, and ≥ 5 unseen notifications in a single scan
   are treated as a history reveal. *(How the open panel looks on macOS 27
   has not been dumped yet.)*
5. **Origin**: `iPhoneMirroring` only if a non-text element explicitly
   mentions an iPhone; `macApplication` if the named app is running on this
   Mac; otherwise `unknown`.

Language-independent by design: subroles and identifiers are not localized.
The system here is Turkish ("Bildirim Merkezi"), which is why no English UI
labels are matched.

### Current limitations

- **The end-to-end path on macOS 27 is not confirmed yet.** A real dump of
  a visible banner parses correctly (regression-tested), but the live
  observer → scan → notch path hasn't been watched working on this Mac, and
  the open Notification Center panel hasn't been dumped. Use the DEBUG
  banner-owner discovery below to confirm.
- Clicking opens the source *app*, not the specific chat. Pressing the
  original banner via Accessibility is possible (see `NotificationActivating`)
  but left out of v1 on purpose.
- **Source app icons.** Priority:
  1. installed Mac app's own icon (bundle id, localized name, known bundle ids)
  2. local mirrored-notification artwork — none exists on macOS 27: the
     store's `Attachments/` are 172 px sender avatars, not app icons
  3. official **App Store artwork** by verified iOS bundle id (cached 30 days
     in `~/Library/Application Support/Bartu/AppIcons/`)
  4. App Store *search* by name, only when unambiguous (exact name or known
     app; "Drive" is rejected)
  5. `KnownAppFallbackArtwork` — drawn placeholder for known apps
  6. monogram

  The island never waits for the network: cached artwork shows instantly;
  otherwise the fallback shows and the official icon cross-fades in when it
  arrives (typically ~0.2 s, i.e. during the opening animation). A startup
  prewarm fetches icons for apps that have posted before, one request at a
  time. Lookups send only a bundle id or app name to Apple's public iTunes
  API (`itunes.apple.com/lookup|search`) — never notification content — and
  can be turned off in Settings › Appearance.
- **iPhone bundle ids from the mirrored-notification store.**
  `~/Library/Group Containers/group.com.apple.UserNotifications/Library/UserNotifications/Remote/default/Library.plist`
  maps iOS bundle ids to per-app folders (`net.whatsapp.WhatsApp`,
  `com.burbn.instagram`, …), and each folder's `DeliveredNotifications.plist`
  is rewritten on every delivery. On macOS 27 this store is **not readable**
  with Accessibility alone (`NSCocoaErrorDomain 257 / NSPOSIXErrorDomain 1`,
  silently — no prompt). `RemoteNotificationIdentityProvider` reports
  `permissionRequired` and is used automatically only if the user grants
  Full Disk Access on their own; the app never asks. Without it, bundle ids
  come from known identities, learned matches and verified App Store search.
- An identical message from the same sender within 10 s of the previous one
  disappearing is treated as a duplicate.
- The native banner is still shown (v1 behaviour). *Hide native notification
  banner* (Settings › General › Experimental, off by default) presses the
  banner's Close control after capture — macOS treats that like clicking ×,
  so the notification also disappears from Notification Center history. No
  non-destructive way to hide banners exists without private API.
- Notifications that appear while the Notification Center panel is open are
  not shown in the notch (macOS doesn't show a banner then either).
- Focus modes: if macOS suppresses a banner, there is nothing to capture.

### Debugging Notification Center AX hierarchy

DEBUG builds (Xcode ⌘R, or `scripts/build-app.sh debug`) add a **Debug**
submenu to the menu bar icon and a **Debug** tab in Settings:

| Tool | What it does |
| --- | --- |
| *Dump Notification Center AX Tree Now* | Writes the current tree |
| *Dump AX Tree in 5 Seconds* | Time to make a notification appear first |
| *Auto-Dump on Next Notification* | **Banner-owner discovery** (below) |
| *Post Real System Notification (osascript)* | Posts a real banner ("Ayşe / Neredesin?") to test the whole capture path |
| *Reveal AX Dumps Folder* | `~/Library/Logs/Bartu/AXDumps/` |
| Settings › Debug | Permission, observed processes, confirmed banner owner, AX observer registrations, event/scan counters, last scan summary, last captured notification, discovery status |

#### Banner-owner discovery (Auto-Dump on Next Notification)

Answers "which process owns the banner on this Mac?" from facts:

1. Arming records the on-screen window list (`CGWindowListCopyWindowInfo` —
   owner PID, bounds, layer, alpha, sharing state; no Screen Recording
   permission needed) and logs every running process whose bundle id or
   name contains "notification".
2. For up to 10 s it polls every 100 ms and diffs against that baseline
   (new windows *and* baseline windows that moved / resized / changed alpha).
3. The first new window that scores as a likely banner (notification-related
   owner, or banner-shaped in the upper-right) triggers AX dumps at
   **+0 / +100 / +300 / +700 ms** of: its owner process, Notification Center,
   UserNotificationCenter, and any other notification-related owner of a new
   window. Each process dump contains `AXWindows`, `AXChildren` (menu bar
   collapsed), `AXFocusedWindow`, `AXFocusedUIElement`, application and
   system-wide **hit tests** at the new window's position (with the ancestor
   chain), and every element whose frame matches the window's bounds.
4. The owner's bundle identifier is saved as the *confirmed banner owner*
   and watched first from then on (Settings › Debug can forget it).

The window scoring is used only to decide what to investigate; it is not part
of the parser. Nothing polls unless discovery is armed.

Output folder `~/Library/Logs/Bartu/AXDumps/autodump-<time>/`:

- `summary.txt` — new CG windows, likely banner (window number, PID, owner,
  bundle id, bounds), list of AX trees dumped with parser results;
- `cgwindows.json` — baseline + all new windows with scores;
- `banner-owner-<pid>-<bundle>-t<ms>.json/.txt` — the owner's `ProcessAXDump`;
- `notificationcenterui-<pid>-t<ms>.*`, `usernotificationcenter-<pid>-t<ms>.*`,
  `other-<pid>-<bundle>-t<ms>.*` (skipped when the same PID is already the owner).

Manual dumps (*Dump … Now / in 5 Seconds*) write:

- `nc-<time>.txt` — indented tree (role, subrole, identifier, title,
  description, value, frame, actions) **and what the parser recognized**;
- `nc-<time>.json` — an `AXApplicationSnapshot` that can be loaded in a unit
  test as a fixture (`JSONDecoder` with `.iso8601` dates).

Dumps contain notification text. They are only written in DEBUG builds, only
on request, and never leave the Mac.

Recommended first run on macOS 27:

1. ⌘R in Xcode, grant Accessibility.
2. Menu › Debug › *Auto-Dump on Next Notification*.
3. Immediately Menu › Debug › *Post Real System Notification* (or send
   yourself a WhatsApp message) and leave the banner alone until it goes.
4. Finder shows `summary.txt`. It names the banner's owner process, and each
   dump's `.txt` starts with a "Parser result" block: `BANNER … title="Ayşe"
   body="Neredesin?"` means the parser recognizes it.

Logs: `log stream --predicate 'subsystem == "com.bartuerdem.Bartu"' --level debug`
(categories: `permissions`, `accessibility`, `parsing`, `presentation`,
`geometry`, `app`). Release builds never log notification text.

### How to test with simulated notifications

No permission needed:

- Menu bar icon › **Show Test Notification** cycles through WhatsApp "Ayşe —
  Neredesin?", Telegram "Berk — Akşam geliyor musun?", Mail "Apple — Your
  receipt is ready.", a long Messages text, an iPhone-only Instagram
  notification, Mail with subject, and a title-less Calendar alert.
- DEBUG: **⌃⌥⌘N** anywhere fires the next one; Debug submenu has each
  fixture, a 3-app burst (queue) and a same-sender burst (coalescing).
- DEBUG, scripted: `scripts/debug-command.sh whatsApp|telegram|mail|burst|sameSender|overlayOn|overlayOff|postReal|dump`.
- DEBUG: *Geometry Overlay* outlines the detected notch (red), the screen
  center (blue) and the panel frame (green).
- DEBUG: `open Bartu.app --args -NNSkipOnboarding YES` launches
  without the onboarding window (for scripted UI checks).
- Simulated notifications never add apps to Settings › Applications.
