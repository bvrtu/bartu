<div align="center">

<img src="docs/images/icon.png" alt="Bartu icon" width="128" height="128">

# Bartu

**A free, open-source Dynamic Island for your Mac's notch.**

Notifications, music, live activities, a file shelf, clipboard history and
your coding agents, all in one animated island. Native SwiftUI, nothing to
pay, no accounts, no telemetry.

[Download](https://github.com/bvrtu/bartu/releases/latest) ·
[Build from source](#build-from-source) ·
[Contribute](CONTRIBUTING.md)

![macOS 15+](https://img.shields.io/badge/macOS-15%2B-black)
![Swift 6](https://img.shields.io/badge/Swift-6-orange)
![License: MIT](https://img.shields.io/badge/License-MIT-blue)

<img src="docs/images/demo.gif" alt="Bartu in the notch: music, AirPods, a message, Claude Code, a download, timers" width="760">

<sub>[Watch in full quality (MP4)](docs/images/demo.mp4)</sub>

<img src="docs/images/hero.png" alt="Bartu: music panel, Home dashboard, volume and charging" width="720">

</div>

## Why Bartu

- **Your real notifications, in the notch.** macOS notifications and those
  mirrored from your iPhone, with the right app icon, grouped by sender,
  expanding on hover.
- **Live activities for the terminal.** Claude Code and Codex show
  "working / needs you / done" in the notch, one click from their terminal.
  Any script can do the same, and add Approve / Deny buttons:
  `scripts/notch-activity --id build --title "Building" --state working`.
- **Feels native.** Springy, lit, animated: volume and brightness with
  rubber-band limits, a charging energy sweep, an AirPods card with battery
  rings, a real audio visualizer, covers that crossfade.
- **Private by design.** No analytics, no accounts. Notification,
  clipboard and screenshot content never leaves your Mac.
- **Light.** Idle, it draws nothing and uses 0% CPU.

## Features

<img src="docs/images/media.png" alt="Now Playing panels" width="560" align="right">

**Now Playing**
- Any player through macOS Now Playing (Spotify, Music, browsers…).
- Scrubbing, ±10 s, shuffle / repeat, output device.
- Real audio visualizer (bars or wave), artwork glow and accent colours.
- Long titles glide instead of being cut.

**Live activities**
- Volume, brightness, charging, low battery.
- AirPods and Bluetooth headsets with per-bud battery.
- Camera / microphone in use, Focus.
- Downloads and file copies with live progress, then **Open**.
- Timers, stopwatch, Pomodoro; calendar heads-ups with a Join button.

<br clear="right">

**Themes** (Settings › Appearance › Theme)
- **Standard**, **ASCII** (an animated field of characters; text decodes
  in), **Terminal** (green phosphor, falling characters), **Neon** (a
  glowing edge travelling around the island).
- **Pixel** (pixel type over a low-res plasma), **Blocks** (textured
  voxel-style blocks with a strip of grassy ground), **Cartoon** (bold
  outline, rounded type, halftone dots), **Retro CRT** (amber monitor with
  a rolling refresh band).
- **Synthwave** (striped sun over a rolling neon grid), **Cyberpunk**
  (hazard yellow, scrolling hex, glitches), **Aurora** (northern lights),
  **Starfield** (warp-speed stars).

<p align="center">
  <img src="docs/images/themes.png" alt="The twelve themes" width="860">
</p>

**Dashboard** (click the notch)
- Home: glanceable cards for music, next event, reminders, timer, weather.
- Calendar & Reminders, Weather, Timers, system Stats.
- File **Shelf**: drop files on the notch, Quick Look, AirDrop.
- **Clipboard** history: search, boards, pins, private mode, optional
  encryption.
- **Tools**: screenshots with annotation, text from screen (OCR),
  on-device translation and dictation, colour picker, camera mirror.

<p align="center">
  <img src="docs/images/dashboards.png" alt="Stats, Calendar, Timers and Weather dashboards" width="760">
</p>

<p align="center">
  <img src="docs/images/downloads.png" alt="A download in progress, then the Open card" width="620">
</p>

<p align="center">
  <img src="docs/images/live-activities.png" alt="Live activities: volume, brightness, charging, battery, microphone, Focus, AirPods" width="620">
</p>

On Macs without a notch, Bartu appears as a floating pill at the top of the
screen.

## Install

1. Download `Bartu-<version>.dmg` from [Releases](https://github.com/bvrtu/bartu/releases/latest)
   and drag Bartu to Applications, or use Homebrew:
   ```sh
   brew trust --cask bvrtu/tap/bartu    # newer Homebrew asks once for third-party taps
   brew install --cask bvrtu/tap/bartu
   ```
2. Open Bartu and grant **Accessibility** when asked (needed to read
   notification banners).

Releases are signed with Developer ID and notarized by Apple. Bartu updates
itself (menu bar icon › Check for Updates…).

Requirements: macOS 15 or newer, Apple silicon or Intel.

## Permissions

Only **Accessibility** is needed for the core experience. Everything else
is asked the first time you use the feature that needs it, never at launch.

| Permission | Used for |
|---|---|
| Accessibility | Reading Notification Center banners; paste, gestures, optional volume keys |
| Automation (Music, Spotify) | Media controls when system-wide Now Playing is off |
| Calendars, Reminders | Calendar tab, Home cards, event heads-ups |
| Camera | Tools › Mirror |
| Microphone, Speech Recognition | On-device dictation |
| Screen Recording | Screenshots, text from screen, and reading an app's icon from its banner (only the 32 pt icon square, never the text) |
| System Audio Recording | The optional audio visualizer (analysed in memory, never recorded) |

## Privacy

- No analytics, no telemetry, no accounts.
- Notification text stays in memory only while shown; there is no history.
- Clipboard history is in memory by default; keeping it is opt-in and can
  be encrypted (AES-GCM, key in your login Keychain). Password managers
  and apps you exclude are never recorded.
- Network use is limited to: App Store icon lookup (a bundle id or app
  name), Spotify artwork, Apple Weather and Maps city search when you turn
  Weather on, and page titles for links if you enable it. Details:
  [docs/NETWORK_SERVICE_AUDIT.md](docs/NETWORK_SERVICE_AUDIT.md).

## Build from source

You need Xcode 16 or newer and [XcodeGen](https://github.com/yonaskolb/XcodeGen)
(`brew install xcodegen`).

```sh
git clone https://github.com/bvrtu/bartu.git
cd bartu
xcodegen generate
open Bartu.xcodeproj    # ⌘R to run, ⌘U for tests
```

Tests from the command line: `scripts/test.sh`.

**Signing.** Out of the box the app is signed to run locally, no Apple
account needed. macOS ties the Accessibility grant to the signature, so
with local signing you'll re-grant it after each rebuild. To avoid that,
copy `Config/Local.xcconfig.example` to `Config/Local.xcconfig` and put
your team id there; a free Apple ID personal team works. The Weather tab
needs a paid team with WeatherKit ([docs/WEATHERKIT_SETUP.md](docs/WEATHERKIT_SETUP.md)).

## Shortcuts and Siri

Bartu adds actions to the Shortcuts app: **Show in Notch** (a message with
an SF Symbol), **Start Notch Timer**, **Start Stopwatch or Pomodoro**,
**Stop Notch Timers**, **Open Notch Dashboard** and **Add to Notch Shelf**.
Use them in automations, from Siri ("Start a timer in Bartu") or as a Finder
Quick Action that sends files to the shelf.

## For tools and agents

Any program can post to the island through a local, signed socket API:

```sh
scripts/notch-activity --register --name "My build"     # once; approve in the notch
scripts/notch-activity --id build --title "Building app" --state working --progress 0.4
scripts/notch-activity --id build --title "Build passed" --state completed
```

<p align="center">
  <img src="docs/images/agents.png" alt="Claude Code working, needing permission and done; a script asking Approve or Deny" width="760">
</p>

Ready-made hooks: `scripts/claude-code-notch-hook` (Claude Code) and
`scripts/codex-notch-notify` (Codex). Protocol and trust model:
[docs/AGENT_ACTIVITY.md](docs/AGENT_ACTIVITY.md),
[docs/INTEGRATION_SECURITY.md](docs/INTEGRATION_SECURITY.md).

## Documentation

| Document | Contents |
|---|---|
| [ARCHITECTURE.md](ARCHITECTURE.md) | Modules, presentation model, threading |
| [docs/NOTIFICATION_CAPTURE.md](docs/NOTIFICATION_CAPTURE.md) | How Notification Center capture and parsing work |
| [docs/AGENT_ACTIVITY.md](docs/AGENT_ACTIVITY.md) | The activity API for tools and agents |
| [docs/DEBUGGING.md](docs/DEBUGGING.md) | DEBUG commands and fixture renders |
| [docs/LOCALIZATION.md](docs/LOCALIZATION.md) | Adding a language |
| [docs/RELEASE_PIPELINE.md](docs/RELEASE_PIPELINE.md) | Signing, DMG, notarization, updates |

## Contributing

Bug reports, translations and pull requests are welcome. Start with
[CONTRIBUTING.md](CONTRIBUTING.md). Good first areas: translations, new
live activities, icons for more apps, and testing on macOS versions and
languages other than the ones Bartu is developed on.

## Acknowledgements

Bartu was inspired by Apple's Dynamic Island and by the notch-app community
(boring.notch, NotchDrop, Alcove and others). No code from other notch apps
is included; bundled components and their licenses are listed in
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

## License

[MIT](LICENSE) © Bartu Erdem
