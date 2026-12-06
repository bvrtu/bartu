# DEBUG tooling

Everything here exists only in Debug builds. Moved from the README.

DEBUG commands use synthetic data and a simulated player. They never
change the real volume, brightness or player.

`scripts/debug-command.sh <command>`:
- HUDs: `hudVolume`, `hudMute`, `hudBrightness`, `hudKeyboard`
- Tracks: `mediaPlay`, `mediaNext`, `mediaDark`, `mediaNoArt`,
  `mediaMusic`, `mediaPause`, `mediaStop`
- Interaction: `mediaToggle`, `mediaSeek`, `mediaExpand`, `mediaCollapse`,
  `hoverOn`, `hoverOff`
- Notification fixtures: `short`, `grouped`, `instagram`, `instagramLong`,
  `mail`, `messagesLong`
- Activity API: `extState`, `extApproveAll`, `extClick:<id>:<action>`,
  `extForgetAll`
- Productivity: `ocrDemo` (OCR on a rendered sample, no capture),
  `translateDemo`
- Stats / Tools: `statsOpen`, `toolsOpen`, `colorFixtures`
- Timers / Today: `timer5s`, `timer25`, `stopwatch`, `pomodoro`,
  `timersClear`, `timersOpen`, `todayOpen`, `todayFixtures` (sample
  schedule + weather, never your calendar), `calendarNudge`, and
  `renderAll`, which renders the island views offscreen to
  `~/Library/Caches/<bundle>/Renders` — no screen capture needed
- Shelf / clipboard: `shelfFill`, `shelfOpen`, `shelfSelect`,
  `shelfSelectImage`, `shelfClear`, `dropZone`, `dropZoneOff`, `clipFill`,
  `clipOpen`, `clipSearch`, `clipSearchOff`, `dashClose`, `state`
- Status: `statusCharging`, `statusUnplug`, `statusLow`,
  `statusCritical`, `statusFull`, `statusAirPods`, `statusAirPodsBattery`,
  `statusHeadphonesOff`, `statusCamera`, `statusCameraOff`, `statusMic`,
  `statusFocusOn`, `statusFocusOff`

`pointer:<ops>` moves the real pointer over the notch. It is DEBUG only,
posted by the app (which already has Accessibility access), and used for
the interaction screenshots.

The shared design system — tokens, components, motion and the interaction
model — is described in ARCHITECTURE.md › *Design system*.


More: `scripts/visual-audit.sh` (offscreen renders of every state), `renderMedia`, `renderExpanded`, `renderPill`, `annotateDemo`, `quickLookTest`, `volumeKeyTest`, `settings:<pane>`.

## Demo tour (recording videos)

`scripts/debug-command.sh demoTour` plays a ~45 s tour with synthetic
content only: music (wings, strip, panel), a volume sweep, charging,
AirPods, a made-up message, a coding agent asking for approval, a download,
a Shortcuts message, and the Timers and Stats dashboards. Real
notifications are muted while it runs. It starts after 3 s
(`demoTourNow`: right away); `demoStop` ends it early. DEBUG builds only.
