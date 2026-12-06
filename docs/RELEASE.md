# Release & Updates

## Status

Sparkle 2 is integrated (app target only; BartuKit sees it through the
`AppUpdater` protocol).
- The EdDSA public key is in `project.yml` (`BARTU_UPDATE_PUBLIC_KEY`); the
  private key is in the release Mac's login Keychain only
  (`scripts/sparkle-keys.sh`). **Back it up offline**
  (`generate_keys -x <file>`); losing it strands every install.
- The feed URL is a build setting, empty by default. A build without a feed
  has no updater and Settings › About says so; with one, About and the menu
  get "Check for Updates…" and the automatic-check toggle.
- Release: `BARTU_UPDATE_FEED_URL=https://<host>/appcast.xml
  NOTARY_PROFILE=<profile> DOWNLOAD_PREFIX=https://<host>/downloads/
  scripts/release.sh`, then upload the DMG and `appcast.xml`.

## Updater evaluation: Sparkle 2

[Sparkle](https://sparkle-project.org) (MIT) is the standard updater for
apps distributed outside the Mac App Store and the recommended choice here.

| Question | Answer |
| --- | --- |
| License | MIT — compatible; reproduce its notice in `THIRD_PARTY_NOTICES.md` when added. |
| Sandboxing | The app isn't sandboxed, so the plain (non-XPC) setup works. |
| Hardened runtime | Supported; Sparkle's helpers are signed with the app's identity at build time. |
| Security | EdDSA-signed appcasts and archives (`generate_keys`, `sign_update`); HTTPS feed required. |
| Privacy | Disable system-profile reporting (`SUEnableSystemProfiling = NO`). The only request is the appcast fetch. |
| Why not now | A Developer ID Application certificate is present on the development Mac (verified 2026-09-28), but a hosted HTTPS appcast, an EdDSA key pair kept outside the repo and notarization credentials are not set up yet. |

## Release setup (when publishing)

1. **Signing:** Developer ID Application certificate (present on the
   development Mac; day-to-day builds use Apple Development). Keep hardened
   runtime on. Full steps: `docs/RELEASE_PIPELINE.md`.
2. **Bundled component:** `MediaRemoteAdapter.framework` is embedded and
   code-signed on copy (see `project.yml`); rebuild it with
   `scripts/build-mediaremote-adapter.sh` when bumping its pinned commit.
3. **Build, sign, package, notarize:** `NOTARY_PROFILE=<profile>
   scripts/release.sh` runs archive → Developer ID export → signature
   checks → DMG → `notarytool` + staple (`scripts/notarize.sh`). A trial
   without notarization: `scripts/release.sh --skip-notarize`.
4. **Sparkle (when added):**
   - Add the Sparkle 2 Swift package to the app target.
   - `generate_keys` once; put the public key in `Info.plist` as
     `SUPublicEDKey`; keep the private key in the Keychain / CI secret only.
   - `SUFeedURL` = HTTPS appcast; `SUEnableSystemProfiling` = NO;
     `SUEnableAutomaticChecks` = YES (ask on second launch, Sparkle default).
   - Per release: `sign_update Bartu.zip` → add the item to the
     appcast with the signature and `sparkle:minimumSystemVersion` 15.0.
   - Settings › About gets "Check for Updates…" and "Automatically check"
     only then.
5. **Notices:** update `THIRD_PARTY_NOTICES.md` (Sparkle MIT text) and the
   About pane's acknowledgements.

## Versioning

`MARKETING_VERSION` / `CURRENT_PROJECT_VERSION` in `project.yml`. Bump both
per release; the About pane shows them.
