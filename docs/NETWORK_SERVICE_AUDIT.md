# Network service audit (Release Gate B)

This is every place Bartu's code can contact a network service, found by
searching `BartuKit` for:
- `URLSession`
- `HTTPFetching`
- `LPMetadataProvider`
- `WeatherService`
- `MKLocalSearch`
- `http` literals

There is no update check, no Sparkle, no analytics, no telemetry and no
crash reporter. The local activity socket is a Unix-domain socket on this
Mac, not a network service.

**About terms.** This audit does **not** state legal conclusions. The
commercial-use column records what the official pages say and what still
needs confirming. Links go to the official sources. Verify their current
text before release.

## Summary

| # | Service | Endpoint / API | When | Data sent | Opt-in? | Release build |
|---|---|---|---|---|---|---|
| 1 | Apple Weather | WeatherKit native `WeatherService.shared.weather(for:including:)` and `.attribution` | Weather on; Weather tab opened or compact weather shown; at most once per 30 min (backoff after failures) | The chosen city's coordinates, rounded to 2 decimals (≈ 1 km). Never this Mac's location. The system adds the app's WeatherKit identity (JWT) | Yes: weather is off by default | **Active** |
| 2 | Apple Maps search | MapKit `MKLocalSearch`, address results | The user searches a city in Settings › Appearance › Today | The typed text | Yes (user action) | **Active** |
| 3 | App Store Search / Lookup | `https://itunes.apple.com/lookup` and `/search` | An app posts a notification and isn't installed on this Mac; prewarm at launch (paced) | A bundle identifier or app name, and the storefront | **On by default**; can be turned off (Settings › Notifications › official icons) | **Active** |
| 4 | App Store artwork CDN | The artwork URL from the lookup result | After a validated lookup | A normal image request | As #3 | **Active** |
| 5 | Spotify artwork | The artwork URL that the local Spotify app reports | Spotify playing, Automation allowed, system-wide media off | A normal image request | Implicit (Spotify fallback path) | **Active** |
| 6 | Linked websites | Apple LinkPresentation `LPMetadataProvider` | A notification with a link is shown and "Show page titles for links" is on | A page request to that link, like opening it; subresources off, 4 s timeout | Yes: off by default | **Active** |
| 7 | ~~Open-Meteo~~ | ~~`api.open-meteo.com`, `geocoding-api.open-meteo.com`~~ | — | — | — | **Removed** (Gate B) |
| 8 | LRCLIB | `https://lrclib.net/api/get` | DEBUG builds only, with the development lyrics toggle on | Track title, artist, album and duration | Yes | **Not present.** The code is compiled only under `#if DEBUG` |

## Per service

### 1. Apple Weather (WeatherKit)
- **Commercial use:** WeatherKit comes with Apple Developer Program
  membership, which includes a monthly call allowance. Larger volumes are a
  paid Apple subscription.
  See https://developer.apple.com/weatherkit/ and the Apple Developer
  Program License Agreement
  (https://developer.apple.com/support/terms/apple-developer-program-license-agreement/).
  Confirm the current allowance for Bartu's expected usage. Bartu makes at
  most 1 request per 30 min per user while weather is on.
- **Attribution requirement:** apps must display the Apple Weather
  trademark and a link to the legal attribution / data sources. See
  https://developer.apple.com/weatherkit/get-started/ ("Attribution
  requirements") and `WeatherAttribution`
  (https://developer.apple.com/documentation/weatherkit/weatherattribution).
  Bartu's implementation is described in docs/WEATHERKIT_SETUP.md.
- **Setup:** the App ID needs the WeatherKit capability and App Service
  (docs/WEATHERKIT_SETUP.md).
- **Data retention in Bartu:**
  - the last snapshot (temperatures and conditions, no coordinates) and
    the attribution URLs are kept in UserDefaults;
  - the chosen place, name plus coordinates, is kept in settings, because
    the user chose it.
- **Logging:** failures log only the failure kind. Coordinates are never
  logged.

### 2. Apple Maps search (MapKit)
- **Commercial use:** part of MapKit under the Apple Developer Program
  License Agreement.
- **Attribution:** none is required for search results used this way.
  Bartu shows no map.
- **Stored:** only the place the user picks.

### 3–4. App Store Search / Lookup and artwork
- **Commercial use:** Apple's Search API documentation is at
  https://performance-partners.apple.com/search-api. Artwork remains
  Apple's and the app developer's. Bartu uses it only to identify the app
  that a notification came from, and caches it locally for display.
  ⚠️ Confirm that the Search API terms allow this use in a commercial app.
- **Attribution:** none is shown.
- **Rate:** requests are paced and bounded. The prewarm repeats a few
  lookups for identities that can't be resolved at each launch; it is not
  runaway (Gate A).

### 5. Spotify artwork
- **What it is:** the image URL Spotify itself reports for the playing
  track. It is not the Spotify Web API, and there is no account.
- **Retention:** the image is kept in memory only.

### 6. Linked websites (LinkPresentation)
- **What it is:** a normal request to the page the user received a link
  to, and only if they opted in.
- **Isolation fix:** in Gate B the completion was moved off the main actor
  (a Swift 6 isolation trap would otherwise hit when the option was on).

### 7. Open-Meteo: removed
- **Why:** the free endpoint is not for commercial use.
- **What remains:** no product code (a source-level test guards this).
  Mentions remain only in historical documents (below).

### 8. LRCLIB: development only
- **Status:** see docs/LYRICS_PROVIDER_POLICY.md. Release builds contain
  no LRCLIB code or URL.
- **Checked:** by the `lrclibCodeOnlyExistsInsideDebugBlocks` test and a
  `strings` check on the Release binary (Gate B report).

## Remaining "open-meteo" / "lrclib" mentions (classified)

| Location | Kind | Allowed? |
|---|---|---|
| `BartuKit/Modules/NowPlaying/Lyrics.swift` (`LRCLibDevelopmentProvider`) | development provider, inside `#if DEBUG` | ✅ non-shipping, explicit |
| `BartuKit/UI/SettingsView.swift` (development lyrics toggle) | inside `#if DEBUG` | ✅ non-shipping |
| `Bartu/Localizable.xcstrings` (the development toggle's caption) | a string-catalog entry extracted from DEBUG code; not a request path | ✅ inert text |
| `BartuKitTests/ReleaseGateBTests.swift` | the guards that assert there are no production references | ✅ tests |
| any product request path, current privacy copy, or active provider config | — | **none** |
