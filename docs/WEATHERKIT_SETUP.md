# WeatherKit setup for Bartu

Bartu uses the native WeatherKit Swift API (`import WeatherKit`,
`WeatherService.shared`), not the REST API. No keys or secrets live in the
repository: requests are authenticated by the system, using the app's
signed identity and the WeatherKit entitlement.

## What is already in the project

- **Entitlement.** `Bartu/Bartu.entitlements` contains
  `com.apple.developer.weatherkit = true`.
- **Signing.** Automatic signing, team `<TEAMID>`.
  - With `-allowProvisioningUpdates`, Xcode registered the App ID
    `<TEAMID>.com.bartuerdem.Bartu` (portal name "XC com bartuerdem
    Bartu").
  - It created the "Mac Team Provisioning Profile: com.bartuerdem.Bartu",
    and that profile includes `com.apple.developer.weatherkit`.
  - The profile is embedded as `Contents/embedded.provisionprofile`.

## Status (2026-09-30, later that day): done and verified

- **Portal:** the owner enabled WeatherKit for `com.bartuerdem.Bartu`
  under both Capabilities and App Services.
- **Profile:** the owner generated a Developer ID provisioning profile,
  "Bartu Developer ID WeatherKit" (UUID `97ebd62f-…`, created 2026-09-30
  16:18, `ProvisionsAllDevices`, WeatherKit authorized).
- **Release pipeline:** `scripts/release.sh`
  - reads the profile from `signing/Bartu_Developer_ID.provisionprofile`
    (git-ignored), or from `DEVELOPER_ID_PROFILE`;
  - validates it;
  - embeds it as `Contents/embedded.provisionprofile` after the export;
  - re-signs the app with Developer ID (hardened runtime, timestamp);
  - verifies that the signed app carries `com.apple.developer.weatherkit`.
- **Live check:** the final `dist/1.0.0/Bartu.app` fetched current,
  hourly and daily Apple Weather and the attribution, with no auth errors.
- **Renewing:** when the profile is renewed, replace
  `signing/Bartu_Developer_ID.provisionprofile`.

## Manual step (developer portal): now done

On 2026-09-30, the first request from the Debug build failed at Apple's
WeatherKit auth service ("Failed to generate jwt token",
`WDSJWTAuthenticatorServiceListener`). WeatherKit needs its **App Service**
turned on for the App ID as well. Bartu handled the failure cleanly: it
reported "not authorized" and backed off for 5 min, with no loop.

1. Sign in at https://developer.apple.com/account with the team account
   (<TEAMID>).
2. Go to **Certificates, Identifiers & Profiles → Identifiers** and open
   the App ID **com.bartuerdem.Bartu**.
3. On the **Capabilities** tab: confirm that **WeatherKit** is checked.
   Xcode has already enabled it.
4. On the **App Services** tab: check **WeatherKit**.
5. Click **Save**.
6. Allow time for activation: WeatherKit can take a while (commonly
   reported: up to about 30 minutes) to become active after it is enabled.
7. **Developer ID (release) signing:** make sure the release provisioning
   used for the Developer ID export carries the same entitlement.
   - With automatic signing, Xcode regenerates the profile.
   - With manual signing, create a *Developer ID* provisioning profile for
     `com.bartuerdem.Bartu`, and embed it through the export options.
   - A Developer ID app that has the entitlement but no profile containing
     it will be refused at launch.
8. Verify:
   - Launch Bartu.
   - Turn on Weather (Settings › Appearance › Today) and choose a city.
   - Open the Weather tab. The temperature and the Apple Weather mark with
     its "Legal" link should appear.
   - Debug log: `log stream --predicate 'subsystem == "com.bartuerdem.Bartu"' | grep Weather`
     should show no `[Weather] request failed`.

## Attribution (required)

Source: https://developer.apple.com/weatherkit/get-started/ ("Attribution
requirements"), and `WeatherAttribution`
(https://developer.apple.com/documentation/weatherkit/weatherattribution).

**How Bartu shows it**
- **Values come from Apple's API.** `WeatherService.shared.attribution`
  provides:
  - `serviceName`
  - `combinedMarkDarkURL` and `combinedMarkLightURL` (the Apple Weather
    mark as an image URL, one per background)
  - `legalPageURL`
  - `legalAttributionText`

  Bartu caches these values in UserDefaults, because they rarely change,
  so the attribution still shows next to cached weather while offline.
- **The mark is never drawn locally.** `WeatherAttributionView` loads the
  mark from Apple's URL: the dark-background variant on the island, which
  is always dark, and the variant that matches the system appearance in
  Settings.
  - Until the image has loaded, the service name is shown as plain text.
  - Before the first attribution response, the text "Apple Weather" is
    shown.
- **Legal link.** A "Legal" link opens `legalPageURL`, the data-sources
  page. Its accessibility label names the service.

**Where it appears**

| Surface | Attribution |
|---|---|
| Weather tab (the weather detail surface) | Apple Weather mark and the "Legal" link, under the forecast |
| Settings › Appearance › Today (weather section) | mark and "Legal" link |
| Compact temperature beside the notch; Home weather card | none (space-constrained glances); each opens the Weather tab, which shows the full attribution |

The compact treatment follows the task's instruction: a minimal glance,
with the full attribution on the detail surface. Confirm this against the
current attribution guidelines before release; adding the mark to the Home
card would be a small change if it is required.

## Privacy

- **What is sent:** only the user-chosen city, rounded to 2 decimals
  (≈ 1 km).
- **What isn't:** Bartu never requests Location Services and never sends
  the Mac's own location.
- **Logging:** no coordinates are logged. Failures log only their kind
  (offline, service unavailable, not authorized, unexpected response).
- **What is stored:** the chosen place (in settings), the last snapshot
  (no coordinates), and the attribution URLs.

## Failure behavior

| Situation | What the user sees | Retry |
|---|---|---|
| No network | Last weather stays visible, with "Updated hh:mm"; without cached weather, "Weather unavailable (offline?)" | Automatic after 5 min, then 10, 20, 40, and at most every 60 min. Choosing a city always retries at once |
| Service error / quota | "Weather service unavailable right now" (or the stale weather) | same backoff |
| Capability not active (auth / JWT) | "Weather isn't available in this build" | same backoff |
| Unexpected response | "Weather data unavailable" | same backoff |
| Attribution request fails | Weather still shows; the attribution falls back to the service name as text; retried when the Weather tab opens | — |

Weather never blocks launch: all requests happen later, from the Weather
tab or from the hourly compact refresh.
