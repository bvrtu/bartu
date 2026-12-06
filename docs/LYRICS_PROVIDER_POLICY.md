# Lyrics provider policy (Bartu 1.0)

## Decision

**Commercial (shipping) builds of Bartu 1.0 show no lyrics and contact no
lyrics service.** Development builds may use LRCLIB, and only to develop
and test the lyrics UI.

## Why LRCLIB is not used in shipping builds

**What LRCLIB offers.** LRCLIB (https://lrclib.net) is a free, community
lyrics database with a public API. Its server software is open source.

**Why that isn't enough.** An open-source license on the server *code*
does not grant any rights to the lyric *content* the server returns. Song
lyrics are, in general, works of their authors and publishers.

**What Bartu has.** Bartu has no licence from the rights holders, or from
a licensed intermediary, to display lyrics in a commercial product.

**What this is not.** It is not a legal conclusion about LRCLIB or its
users. It is a product decision: without explicit content licensing, Bartu
1.0 does not display remotely fetched lyrics.

## How it is enforced

In `BartuKit/Modules/NowPlaying/Lyrics.swift`:

- **`BuildChannel.current`** is `.shipping` for every non-DEBUG build and
  `.development` for DEBUG builds.
- **`LyricsProviderAvailability.remoteProvider(for:)`** returns `nil` for
  `.shipping`. For `.development`, it returns `LRCLibDevelopmentProvider`.
- **`LRCLibDevelopmentProvider`** is compiled **only under `#if DEBUG`**.
  Its type, URL and request code are absent from Release binaries, so no
  build setting or configuration mistake can enable it there. Its name,
  "LRCLIB (development)", is shown next to lyrics.
- **`LyricsModule.provider`** is `nil` in shipping builds. The module then
  never fetches, even if an old "synced lyrics" preference is still on.
- **UI gating.** The Lyrics button in the media panel, the lyrics row and
  full Lyrics mode exist only when lyrics exist for the current track, so
  none of them appear in shipping builds. The Settings toggle is compiled
  only in DEBUG builds, and there it is labelled "development build".
- **Checks:**
  - tests in `ReleaseGateBTests`: `shippingBuildsHaveNoRemoteLyricsProvider`,
    `aModuleWithoutSourceNeverFetchesOrShowsLyrics`, and
    `lrclibCodeOnlyExistsInsideDebugBlocks`;
  - a `strings` check on the Release binary (Gate B report).

## Currently supported lyric sources

| Source | Shipping | Development |
|---|---|---|
| LRCLIB (remote) | ✗ | ✓ (development only) |
| Local / embedded / user-supplied lyrics | ✗: none exists in Bartu today | ✗ |
| Apple Music / MusicKit | ✗: as far as Apple documents publicly, MusicKit and the Apple Music API offer no lyric text for third-party display; not used | ✗ |

No local source was added to compensate. When no source exists, lyrics
are simply not offered.

## Kept for a future licensed integration

The following are unchanged:

- the `LyricsProvider` protocol and `LyricsModule`, with its in-memory
  cache of recent tracks;
- `SyncedLyrics` and the LRC parser, `LRCParser`, which handles
  multi-timestamp lines and instrumental gaps;
- the lyrics UI: the compact line, full Lyrics mode, auto-follow, and
  manual scroll with Resume.

A future provider plugs in by returning it from
`LyricsProviderAvailability.remoteProvider(for: .shipping)`. Candidates
could include commercially licensed lyrics services, chosen once terms are
agreed.

## Caching

Today lyrics live **in memory only**, for up to 12 recent tracks, and are
never written to disk. **No on-disk lyric caching should be added** until
a provider's terms explicitly permit it.
