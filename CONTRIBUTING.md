# Contributing to Bartu

Thanks for helping! Bug reports, translations, docs and code are all welcome.

## Getting started

```sh
brew install xcodegen
xcodegen generate          # after adding or removing files, too
open Bartu.xcodeproj
scripts/test.sh            # unit tests (also ⌘U in Xcode)
```

See the README's *Build from source* for signing (no Apple account needed).

## Project layout

- `BartuKit/`: all app code, as a framework so it can be unit tested.
  - `Modules/`: features (Now Playing, Power, Devices, Shelf, Clipboard…).
  - `Notch/`: window, geometry, activity engine and layout.
  - `UI/`: SwiftUI views; `UI/DesignSystem/` holds tokens and components.
  - `NotificationCapture/`: reading Notification Center through Accessibility.
- `Bartu/`: the app bundle (Info.plist, assets, entitlements, Sparkle glue).
- `BartuKitTests/`: Swift Testing suites.
- `scripts/`: build, test, release and integration helpers.

More in [ARCHITECTURE.md](ARCHITECTURE.md).

## Seeing your change without personal data

Debug builds accept commands that render views from **fixture data only**
(never your own notifications, clipboard or calendar):

```sh
scripts/debug-command.sh renderHUD            # volume, battery, devices…
scripts/debug-command.sh renderDashFixtures   # every dashboard tab
scripts/debug-command.sh renderMedia          # music states
open ~/Library/Caches/com.bartuerdem.Bartu/Renders
```

Please don't attach screenshots or logs that contain real notifications,
clipboard items or calendar entries to issues or PRs.

## Pull requests

- One topic per PR; describe what changed and how you checked it.
- `scripts/test.sh` passes, and new logic has tests (pure logic lives in
  small types so it can be tested without UI).
- Swift 6 strict concurrency, zero warnings.
- Follow the design system (`IslandDesign`, `IslandMotion`, `IslandGauges`)
  instead of hard-coding sizes, colours and animations.
- Respect Reduce Motion (`SystemAccessibility.current.reduceMotion`) and
  offscreen renders (`islandStaticLayout`).
- User-facing text: run `scripts/sync-strings.sh`, then
  `scripts/lint-strings.sh`.

## Translations

Strings live in `Bartu/Localizable.xcstrings`. Open it in Xcode, add your
language and translate; see [docs/LOCALIZATION.md](docs/LOCALIZATION.md).

## Reporting notification bugs

Notification capture depends on the macOS version and language. When a
notification shows the wrong app, icon or text, please include your macOS
version (`sw_vers`), system language and which app sent it. Describe the
text instead of pasting private content.
