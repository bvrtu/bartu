# Third-Party Notices

Bartu contains no third-party source code in its own targets. Its only
third-party asset is the Pixelify Sans font (SIL OFL 1.1, below). It bundles
one prebuilt BSD-3-Clause component,
listed under "Bundled components" below, and links Sparkle (MIT) for updates.

## Referenced for behaviour and concepts only (no code copied)

These projects were studied for publicly visible behaviour, UX and general
architecture ideas. Nothing from them is included in this repository.

| Project | License | Use |
| --- | --- | --- |
| TheBoredTeam/boring.notch | GPL-3.0 | concepts only — no code |
| Ebullioscopic/Atoll | GPL-3.0 | concepts only — no code |
| erwinzhang7/NotchApp | GPL-3.0 | concepts only — no code |
| Lakr233/NotchDrop | MIT | concepts only: the shelf's drop-near-the-notch UX (Milestone 4) was written from scratch; no code reused. If code is ever reused, its MIT notice will be reproduced below |
| Alcove, NotchNook, DynamicLake, Seam, OneNotch | proprietary | public feature descriptions only; not decompiled, no assets |

## Apple services used at runtime

These are Apple platform services, not open-source dependencies; their use
is governed by the Apple Developer Program License Agreement and the
services' own terms (docs/NETWORK_SERVICE_AUDIT.md).

- **Apple Weather (WeatherKit)** — weather for the optional Weather tab,
  through the native `WeatherService` API. Apple's required attribution
  (the Apple Weather mark and the legal / data-sources link, both taken
  from `WeatherService.attribution`) is shown with the weather.
- **MapKit local search** — finding the city for weather.
- iTunes Search / Lookup API (`itunes.apple.com`) — official App Store
  artwork for apps that aren't installed on this Mac. Only a bundle
  identifier or app name is sent. Artwork remains Apple's / the app
  developer's property and is cached locally only for display.
- System application and notification-bundle icons are read from the
  installed bundles at runtime; none are redistributed.

## Bundled components

### mediaremote-adapter

- Source: https://github.com/ungive/mediaremote-adapter (commit
  `73f14ab1568371e6e3c44063f21c34c5e2712c4d`, rebuilt by
  `scripts/build-mediaremote-adapter.sh`)
- Files: `Vendor/MediaRemoteAdapter/MediaRemoteAdapter.framework` (embedded
  in the app's `Contents/Frameworks`, not linked) and
  `mediaremote-adapter.pl` (app resources), unmodified.
- Use: system-wide Now Playing. The app runs `/usr/bin/perl` with the
  script and framework as a separate process; it reads and controls the
  system Now Playing session only. Nothing is injected into other apps.

```
BSD 3-Clause License

Copyright (c) 2025, Jonas van den Berg and contributors

Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions are met:

1. Redistributions of source code must retain the above copyright notice, this
   list of conditions and the following disclaimer.

2. Redistributions in binary form must reproduce the above copyright notice,
   this list of conditions and the following disclaimer in the documentation
   and/or other materials provided with the distribution.

3. Neither the name of the copyright holder nor the names of its
   contributors may be used to endorse or promote products derived from
   this software without specific prior written permission.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS"
AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE
FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL
DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR
SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER
CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY,
OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
```

## Reused code

_None._ When MIT/BSD-licensed code is incorporated, its copyright notice and
license text are reproduced here in full.

## Services

Every network destination the app can contact (see README › Privacy):

- **Apple App Store Search / Lookup API** — official icons (below).
- **Spotify artwork CDN** — only the artwork URL Spotify itself reports,
  when Spotify plays, Automation is allowed and system-wide media is off.
- **Apple Weather / WeatherKit** and **Apple Maps search** — see "Apple
  services used at runtime" above.
- **Linked websites** — page titles for links in notifications, opt-in,
  through Apple's LinkPresentation (a normal page request).

Not used by release builds (Release Gate B):

- **Open-Meteo** — removed; replaced by WeatherKit. No Open-Meteo code was
  ever included.
- **LRCLIB** — shipping builds contain no lyrics provider and never
  contact LRCLIB. Development (DEBUG) builds may use its public API to
  develop the lyrics UI (docs/LYRICS_PROVIDER_POLICY.md). No LRCLIB source
  code is included in the repository; only its public HTTP API is called
  from Bartu's own code.

## Content rights

Weather data (Apple Weather and its sources, per the attribution link) and
app artwork (Apple, Spotify) remain their owners' works and are displayed,
not redistributed. Lyrics are not shown by release builds; see
docs/LYRICS_PROVIDER_POLICY.md.

---

## Sparkle

In-app updates. https://sparkle-project.org — MIT License.

Copyright (c) 2006-2013 Andy Matuschak.
Copyright (c) 2009-2013 Elgato Systems GmbH.
Copyright (c) 2011-2014 Kornel Lesiński.
Copyright (c) 2015-2017 Mayur Pawashe.
Copyright (c) 2014 C.W. Betts.
Copyright (c) 2014 Petroules Corporation.
Copyright (c) 2014 Big Nerd Ranch.
All rights reserved.

Permission is hereby granted, free of charge, to any person obtaining a copy of
this software and associated documentation files (the "Software"), to deal in
the Software without restriction, including without limitation the rights to
use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of
the Software, and to permit persons to whom the Software is furnished to do so,
subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS
FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR
COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER
IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN
CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
(External components bundled with Sparkle carry their own notices in
Sparkle's LICENSE file.)

## Pixelify Sans (font)

Used by the Pixel and Blocks themes. Bundled unmodified as
`BartuKit/Resources/Fonts/PixelifySans.ttf`.

Copyright 2021 The Pixelify Sans Project Authors
(https://github.com/eifetx/Pixelify-Sans). Licensed under the SIL Open Font
License, Version 1.1; the full license is in
`BartuKit/Resources/Fonts/PixelifySans-OFL.txt`.
