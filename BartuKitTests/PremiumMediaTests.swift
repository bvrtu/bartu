import AppKit
import Foundation
import Testing
@testable import BartuKit

private func line(_ object: [String: Any]) -> Data {
    try! JSONSerialization.data(withJSONObject: object)
}

private func systemTrack(_ id: String, playing: Bool = true, shuffle: NowPlayingContent.ShuffleMode? = nil,
                         repeatMode: NowPlayingContent.RepeatMode? = nil, bundle: String = "com.google.Chrome") -> NowPlayingContent {
    NowPlayingContent(player: .init(bundleIdentifier: bundle), title: "T\(id)", artist: "A", album: nil, isPlaying: playing,
                      duration: 200, position: 50, positionUpdatedAt: Date(timeIntervalSinceReferenceDate: 0),
                      trackIdentifier: id, source: .systemNowPlaying, shuffle: shuffle, repeatMode: repeatMode)
}

@Suite("MediaRemote adapter payloads")
struct MediaRemotePayloadTests {
    private let full: [String: Any] = [
        "type": "data", "diff": false,
        "payload": [
            "bundleIdentifier": "com.apple.WebKit.GPU", "parentApplicationBundleIdentifier": "com.apple.Safari",
            "title": " Song ", "artist": "Artist", "album": "", "playing": true,
            "durationMicros": 180_000_000, "elapsedTimeMicros": 30_000_000, "timestampEpochMicros": 1_700_000_000_000_000,
            "shuffleMode": 3, "repeatMode": 1, "queueIndex": 2, "totalQueueCount": 12, "contentItemIdentifier": "abc",
        ] as [String: Any],
    ]

    @Test func parsesAFullPayload() throws {
        let state = try #require(MediaRemotePayload.merge([:], line: line(full)))
        let content = try #require(MediaRemotePayload.content(from: state))
        #expect(content.player.bundleIdentifier == "com.apple.Safari") // the browser, not its helper
        #expect(content.title == "Song")
        #expect(content.album == nil)
        #expect(content.duration == 180)
        #expect(content.position == 30)
        #expect(content.positionUpdatedAt == Date(timeIntervalSince1970: 1_700_000_000))
        #expect(content.shuffle == .tracks)
        #expect(content.repeatMode == .off)
        #expect(content.queueIndex == 3 && content.queueCount == 12)
        #expect(content.source == .systemNowPlaying)
        #expect(content.trackIdentifier == "abc")
    }

    @Test func diffsUpdateAndRemoveKeys() throws {
        var state = try #require(MediaRemotePayload.merge([:], line: line(full)))
        state = try #require(MediaRemotePayload.merge(state, line: line([
            "type": "data", "diff": true, "payload": ["playing": false, "shuffleMode": NSNull()],
        ])))
        let content = try #require(MediaRemotePayload.content(from: state))
        #expect(!content.isPlaying)
        #expect(content.shuffle == nil)
        #expect(content.title == "Song")
    }

    @Test func emptyPayloadStopsTheLastPlayer() throws {
        let state = try #require(MediaRemotePayload.merge(["title": "x"], line: line(["type": "data", "diff": false, "payload": [:] as [String: Any]])))
        #expect(state.isEmpty)
        #expect(MediaRemotePayload.event(from: state, previous: .spotify) == .stopped(.spotify))
        #expect(MediaRemotePayload.event(from: state, previous: nil) == nil)
    }

    @Test func rejectsMalformedAndUntitled() {
        #expect(MediaRemotePayload.merge([:], line: Data("not json".utf8)) == nil)
        #expect(MediaRemotePayload.merge([:], line: line(["type": "other", "payload": [:] as [String: Any]])) == nil)
        #expect(MediaRemotePayload.content(from: ["bundleIdentifier": "x", "title": "  "]) == nil)
    }

    @Test func commandArguments() {
        #expect(MediaRemotePayload.arguments(for: .playPause) == ["send", "2"])
        #expect(MediaRemotePayload.arguments(for: .next) == ["send", "4"])
        #expect(MediaRemotePayload.arguments(for: .previous) == ["send", "5"])
        #expect(MediaRemotePayload.arguments(for: .seek(12.5)) == ["seek", "12500000"])
        #expect(MediaRemotePayload.arguments(for: .seek(-3)) == ["seek", "0"])
        #expect(MediaRemotePayload.arguments(for: .shuffle(.off)) == ["shuffle", "1"])
        #expect(MediaRemotePayload.arguments(for: .repeatMode(.one)) == ["repeat", "2"])
    }
}

@Suite("Media capabilities")
struct MediaCapabilityTests {
    @Test func systemSourceReportsOnlyWhatItHas() {
        var track = systemTrack("1")
        var caps = track.capabilities
        #expect(caps.canPlayPause && caps.canSkipNext && caps.canSeek && caps.canSkipForward)
        #expect(!caps.canShuffle && !caps.canRepeat && !caps.hasQueue)
        track.shuffle = .off
        track.repeatMode = .all
        track.queueIndex = 1
        track.queueCount = 5
        track.prohibitsSkip = true
        caps = track.capabilities
        #expect(caps.canShuffle && caps.canRepeat && caps.hasQueue)
        #expect(!caps.canSkipNext && !caps.canSkipPrevious)
    }

    @Test func unknownDurationMeansNoSeeking() {
        let live = NowPlayingContent(player: .init(bundleIdentifier: "tv.live"), title: "Live", artist: nil, album: nil,
                                     isPlaying: true, duration: nil, position: nil, positionUpdatedAt: Date(),
                                     trackIdentifier: "l", source: .systemNowPlaying)
        #expect(!live.capabilities.canSeek && !live.capabilities.canSkipBackward)
        #expect(live.capabilities.canPlayPause)
    }

    @Test func notificationSourceControlsOnlyScriptablePlayers() {
        let spotify = NowPlayingContent(player: .spotify, title: "t", artist: nil, album: nil, isPlaying: true,
                                        duration: 100, position: 1, positionUpdatedAt: Date(), trackIdentifier: "s")
        #expect(spotify.capabilities.canSkipNext && spotify.capabilities.canSeek)
        #expect(!spotify.capabilities.hasQueue)
        let other = NowPlayingContent(player: .init(bundleIdentifier: "x.y"), title: "t", artist: nil, album: nil, isPlaying: true,
                                      duration: 100, position: 1, positionUpdatedAt: Date(), trackIdentifier: "o")
        #expect(other.capabilities == .none)
    }

    @Test func sameTrackAcrossSources() {
        let fromSpotify = NowPlayingContent(player: .spotify, title: "Song", artist: "A", album: nil, isPlaying: true,
                                            duration: 1, position: 0, positionUpdatedAt: Date(), trackIdentifier: "spotify:track:1")
        let fromSystem = NowPlayingContent(player: .spotify, title: "Song", artist: "A", album: "X", isPlaying: true,
                                           duration: 1, position: 0, positionUpdatedAt: Date(), trackIdentifier: "42",
                                           source: .systemNowPlaying)
        #expect(fromSpotify.isSameTrack(as: fromSystem))
        let music = NowPlayingContent(player: .music, title: "Song", artist: "A", album: nil, isPlaying: true,
                                      duration: 1, position: 0, positionUpdatedAt: Date(), trackIdentifier: "spotify:track:1")
        #expect(!fromSpotify.isSameTrack(as: music))
    }
}

@MainActor
@Suite("Media module")
struct PremiumMediaModuleTests {
    @Test func skipIntervalsSeekTenSeconds() {
        let transport = FakeTransport()
        let module = testModule(ActivityEngine(scheduler: ManualScheduler()), transport: transport)
        module.handle(.playing(NowPlayingContent(player: .spotify, title: "t", artist: nil, album: nil, isPlaying: false,
                                                 duration: 200, position: 50, positionUpdatedAt: Date(timeIntervalSinceReferenceDate: 0),
                                                 trackIdentifier: "x")))
        module.skipForward()
        #expect(transport.commands.last == "seek 60")
        module.skipBackward()
        #expect(transport.commands.last == "seek 50")
    }

    @Test func noControlsWithoutCapability() {
        let transport = FakeTransport()
        let module = testModule(ActivityEngine(scheduler: ManualScheduler()), transport: transport)
        module.handle(.playing(NowPlayingContent(player: .spotify, title: "t", artist: nil, album: nil, isPlaying: true,
                                                 duration: 200, position: 50, positionUpdatedAt: Date(), trackIdentifier: "x")))
        // Spotify reported no shuffle / repeat (FakeTransport has no modes): nothing is sent.
        module.toggleShuffle()
        module.cycleRepeat()
        #expect(module.capabilities.canShuffle == false)
        #expect(!transport.commands.contains { $0.contains("shuffle") || $0.contains("repeat") })
    }

    @Test func systemTracksWithoutARunningAdapterAreNotControllable() {
        let module = testModule(ActivityEngine(scheduler: ManualScheduler()))
        module.handleSystem(.playing(systemTrack("1", shuffle: .off)))
        #expect(module.current?.title == "T1")
        // No adapter process: never offer controls that can't reach the player.
        #expect(module.capabilities == .none)
    }

    @Test func systemStopOnlyClearsItsOwnTrack() {
        let module = testModule(ActivityEngine(scheduler: ManualScheduler()))
        module.handle(.playing(NowPlayingContent(player: .spotify, title: "t", artist: nil, album: nil, isPlaying: true,
                                                 duration: 200, position: 50, positionUpdatedAt: Date(), trackIdentifier: "x")))
        module.handleSystem(.stopped(.spotify))
        #expect(module.current != nil)
        module.handleSystem(.playing(systemTrack("2")))
        #expect(module.current?.source == .systemNowPlaying)
        module.handleSystem(.stopped(.init(bundleIdentifier: "com.google.Chrome")))
        #expect(module.current == nil)
    }

    @Test func modesSurviveNotificationsForTheSameTrack() {
        let base = NowPlayingContent(player: .spotify, title: "t", artist: "a", album: nil, isPlaying: true,
                                     duration: 200, position: 50, positionUpdatedAt: Date(), trackIdentifier: "x")
        var withModes = base
        withModes.shuffle = .tracks
        withModes.repeatMode = .all
        #expect(base.keepingModes(of: withModes).shuffle == .tracks)
        #expect(base.keepingModes(of: nil).shuffle == nil)
    }
}

@Suite("Media settings and appearance")
struct PremiumMediaSettingsTests {
    @MainActor @Test func mediaSettingsPersistWithSafeDefaults() {
        let defaults = UserDefaults(suiteName: "media-\(UUID().uuidString)")!
        let settings = AppSettings(defaults: defaults)
        #expect(settings.systemWideNowPlaying)
        #expect(!settings.mediaSkipButtons)
        #expect(settings.mediaSwipeAction == .tracks)
        #expect(settings.artworkAppearance == .pureBlack)
        settings.mediaSkipButtons = true
        settings.mediaSwipeAction = .seek
        settings.artworkAppearance = .glow
        settings.systemWideNowPlaying = false
        let reloaded = AppSettings(defaults: defaults)
        #expect(reloaded.mediaSkipButtons && reloaded.mediaSwipeAction == .seek)
        #expect(reloaded.artworkAppearance == .glow && !reloaded.systemWideNowPlaying)
    }

    @Test func accentIsLegibleOnBlack() {
        let dark = ArtworkPalette.accessible(PaletteColor(red: 0.1, green: 0.05, blue: 0.3))
        #expect(dark.contrast(with: .black) >= ArtworkPalette.minimumContrast)
    }
}
