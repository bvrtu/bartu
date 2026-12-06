# Release pipeline

One command builds a release; each stage is its own script so it can be
rerun or audited alone. No credentials are stored in the repo or scripts.

```
scripts/release.sh                     # full release (needs NOTARY_PROFILE)
scripts/release.sh --skip-notarize     # signed, NOT distributable (trial)
```

Output: `dist/<version>/`, which is gitignored. It contains:
- `Bartu.app`
- `Bartu-<version>.dmg`
- `SHA256SUMS`

## Stages

| # | Stage | Script | Checks |
|---|---|---|---|
| 1 | Preflight | `release.sh` | Clean git tree, a Developer ID Application certificate, `lint-strings.sh`, the full test suite |
| 2 | Archive | `release.sh` | `xcodebuild archive`, Release, into `build/release/` (the Debug build is never touched) |
| 3 | Export | `release.sh` | `-exportArchive` with `method = developer-id` (automatic signing, team from `project.yml`) |
| 4 | Verify | `release.sh` | See the list below |
| 5 | DMG | `build-dmg.sh` | UDZO image with an Applications link, signed with the Developer ID, `hdiutil verify` |
| 6 | Notarize | `notarize.sh` | `notarytool submit --wait` with a Keychain profile, then staple, `stapler validate` and `spctl` |
| 7 | Appcast | `generate-appcast.sh` | Refuses until Sparkle is integrated (exit 2). No fake feed |
| 8 | Checksums | `release.sh` | `SHA256SUMS` for the DMG |

Stage 4 (Verify) checks that:
- `codesign --verify --deep --strict` passes on the app.
- The app and every embedded framework (`MediaRemoteAdapter`,
  `BartuKit`) are signed with the Developer ID, use the
  hardened runtime and carry a secure timestamp.
- The build has no `get-task-allow` entitlement.

## One-time setup

1. **Developer ID Application certificate** in the login Keychain. It is
   present on the development Mac (team <TEAMID>).
2. **Notary credentials**, stored once in the Keychain and never in the repo:
   ```
   xcrun notarytool store-credentials notch-notary \
     --apple-id <apple id> --team-id <TEAMID> --password <app-specific password>
   ```
   Then release with `NOTARY_PROFILE=notch-notary scripts/release.sh`.
3. **Version**: bump `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` in
   `project.yml` and commit, before running.

## Verified on this Mac (2026-09-29, `--skip-notarize` trial)

- Archive and export: **succeeded**.
- Signatures: **passed** — the app and both frameworks use Developer ID, the
  hardened runtime and a timestamp; no `get-task-allow`.
- DMG: built and signed, 3.8 MB, `hdiutil verify` VALID.
- Gatekeeper on the un-notarized app: `rejected (source=Unnotarized
  Developer ID)`. This is expected, and it is why notarization is mandatory
  before distribution.
- Notarization: **not run**. No `notch-notary` profile exists on this Mac,
  and `notarize.sh` exits 2 with instructions.
- Appcast: **not generated**, because Sparkle isn't integrated. The script
  says so.

## Updates (Sparkle)

See `docs/RELEASE.md` for the evaluation. Sparkle 2 (MIT) is the chosen
updater, but it is **not integrated**, so the app has no update UI and
claims none. Integrating it requires:
- the Swift package
- `SUPublicEDKey` and an HTTPS `SUFeedURL` in `Info.plist`
- an EdDSA private key in the Keychain / CI secret only
- a hosted feed
- `generate-appcast.sh` with `SPARKLE_BIN` and `DOWNLOAD_PREFIX`

## Release blockers (current)

1. Notarization credentials (a notarytool profile) — owner action.
2. An HTTPS host for the DMG, and later the appcast.
3. Sparkle integration, if in-app updates are wanted for 1.0. Otherwise
   ship 1.0 without an updater and say so on the download page.

## Homebrew

The cask lives in [bvrtu/homebrew-tap](https://github.com/bvrtu/homebrew-tap)
(`Casks/bartu.rb`). After publishing a release, bump `version` and `sha256`
(from `dist/<version>/SHA256SUMS`) there.
