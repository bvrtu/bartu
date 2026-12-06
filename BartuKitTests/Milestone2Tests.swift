import AppKit
import Foundation
import Testing
@testable import BartuKit

@MainActor
private func hud(_ level: Double = 0.5) -> ActivityContent {
    .hud(HUDContent(kind: .volume, level: level, isMuted: false))
}

@MainActor
private func track(_ id: String, playing: Bool = true, player: NowPlayingContent.Player = .spotify) -> NowPlayingContent {
    NowPlayingContent(player: player, title: "T\(id)", artist: "A", album: nil, isPlaying: playing,
                      duration: 200, position: 10, positionUpdatedAt: Date(timeIntervalSinceReferenceDate: 0),
                      trackIdentifier: id)
}

@MainActor
@Suite("ActivityEngine")
struct ActivityEngineTests {
    @Test func higherPriorityPreemptsAndLowerIsRestored() {
        let scheduler = ManualScheduler()
        let engine = ActivityEngine(scheduler: scheduler)
        engine.submit(id: "music", priority: .passiveMedia, presentation: .compact, content: .nowPlaying(track("1")))
        #expect(engine.displayed?.id == "music")
        engine.submit(id: "notification", priority: .notification, presentation: .peek, content: .notificationFixture)
        #expect(engine.displayed?.id == "notification")
        engine.end("notification")
        #expect(engine.displayed?.id == "music")
    }

    @Test func lowerPriorityDoesNotPreempt() {
        let engine = ActivityEngine(scheduler: ManualScheduler())
        engine.submit(id: "notification", priority: .notification, presentation: .peek, content: .notificationFixture)
        engine.submit(id: "hud", priority: .userHUD, presentation: .compact, content: hud(), duration: 1.6)
        #expect(engine.displayed?.id == "notification")
    }

    @Test func ttlExpiresAndRestores() {
        let scheduler = ManualScheduler()
        let engine = ActivityEngine(scheduler: scheduler)
        engine.submit(id: "music", priority: .passiveMedia, presentation: .compact, content: .nowPlaying(track("1")))
        engine.submit(id: "hud", priority: .userHUD, presentation: .compact, content: hud(), duration: 1.6)
        #expect(engine.displayed?.id == "hud")
        scheduler.advance(by: 1.5)
        #expect(engine.displayed?.id == "hud")
        scheduler.advance(by: 0.2)
        #expect(engine.displayed?.id == "music")
        #expect(engine.activity("hud") == nil)
    }

    @Test func coalescingExtendsTTLAndUpdatesContent() {
        let scheduler = ManualScheduler()
        let engine = ActivityEngine(scheduler: scheduler)
        engine.submit(id: "hud", priority: .userHUD, presentation: .compact, content: hud(0.2), duration: 1.6)
        scheduler.advance(by: 1.0)
        engine.submit(id: "hud", priority: .userHUD, presentation: .compact, content: hud(0.3), duration: 1.6)
        scheduler.advance(by: 1.0)
        #expect(engine.displayed?.content == hud(0.3))
        #expect(engine.activities.count == 1)
        scheduler.advance(by: 0.7)
        #expect(engine.displayed == nil)
        #expect(scheduler.pendingCount == 0)
    }

    @Test func equalPriorityMostRecentWins() {
        let scheduler = ManualScheduler()
        let engine = ActivityEngine(scheduler: scheduler)
        engine.submit(id: "a", priority: .userHUD, presentation: .compact, content: hud(0.1))
        scheduler.advance(by: 0.1)
        engine.submit(id: "b", priority: .userHUD, presentation: .compact, content: hud(0.2))
        #expect(engine.displayed?.id == "b")
    }

    @Test func idleEngineSchedulesNothing() {
        let scheduler = ManualScheduler()
        let engine = ActivityEngine(scheduler: scheduler)
        engine.submit(id: "music", priority: .passiveMedia, presentation: .compact, content: .nowPlaying(track("1")))
        #expect(scheduler.pendingCount == 0)
        engine.end("music")
        #expect(engine.displayed == nil)
    }

    @Test func priorityOrderMatchesRoadmap() {
        let order: [ActivityPriority] = [.ambient, .passiveMedia, .trackChange, .deviceConnection, .userHUD, .notification, .urgent, .criticalPrivacy]
        #expect(order == order.sorted())
    }
}

@Suite("Now Playing payloads")
struct NowPlayingPayloadTests {
    let now = Date(timeIntervalSinceReferenceDate: 100)

    @Test func spotifyPlaying() {
        let info: [AnyHashable: Any] = [
            "Name": "Song", "Artist": "Artist", "Album": "Album", "Player State": "Playing",
            "Duration": NSNumber(value: 215_000), "Playback Position": NSNumber(value: 12.5),
            "Track ID": "spotify:track:abc",
        ]
        guard case .playing(let content)? = NowPlayingPayload.parse(player: .spotify, userInfo: info, receivedAt: now) else {
            Issue.record("expected playing"); return
        }
        #expect(content.title == "Song")
        #expect(content.duration == 215)
        #expect(content.position == 12.5)
        #expect(content.trackIdentifier == "spotify:track:abc")
        #expect(content.elapsed(at: now.addingTimeInterval(10)) == 22.5)
    }

    @Test func musicPausedWithoutPosition() {
        let info: [AnyHashable: Any] = [
            "Name": "Song", "Artist": "", "Player State": "Paused",
            "Total Time": NSNumber(value: 180_000), "PersistentID": NSNumber(value: 123_456),
        ]
        guard case .paused(let content)? = NowPlayingPayload.parse(player: .music, userInfo: info, receivedAt: now) else {
            Issue.record("expected paused"); return
        }
        #expect(content.artist == nil)
        #expect(content.duration == 180)
        #expect(content.position == nil)
        #expect(content.trackIdentifier == "123456")
        #expect(!content.isPlaying)
    }

    @Test func stoppedAndMalformed() {
        #expect(NowPlayingPayload.parse(player: .music, userInfo: ["Player State": "Stopped"], receivedAt: now) == .stopped(.music))
        #expect(NowPlayingPayload.parse(player: .spotify, userInfo: ["Name": "x"], receivedAt: now) == nil)
        #expect(NowPlayingPayload.parse(player: .spotify, userInfo: ["Player State": "Playing", "Name": "  "], receivedAt: now) == nil)
    }

    @Test func elapsedIsClampedAndFrozenWhenPaused() {
        let playing = NowPlayingContent(player: .spotify, title: "t", artist: nil, album: nil, isPlaying: true,
                                        duration: 30, position: 25, positionUpdatedAt: now, trackIdentifier: "x")
        #expect(playing.elapsed(at: now.addingTimeInterval(60)) == 30)
        let paused = NowPlayingContent(player: .spotify, title: "t", artist: nil, album: nil, isPlaying: false,
                                       duration: 30, position: 25, positionUpdatedAt: now, trackIdentifier: "x")
        #expect(paused.elapsed(at: now.addingTimeInterval(60)) == 25)
    }
}

@MainActor
@Suite("NowPlayingModule")
struct NowPlayingModuleTests {
    @Test func newTrackPeeksThenCompact() {
        let scheduler = ManualScheduler()
        let engine = ActivityEngine(scheduler: scheduler)
        let module = testModule(engine)
        module.handle(.playing(track("1")))
        #expect(engine.displayed?.id == NowPlayingModule.peekID)
        scheduler.advance(by: NowPlayingModule.peekDuration)
        #expect(engine.displayed?.id == NowPlayingModule.compactID)
        // Same track again (e.g. seek): no new peek.
        module.handle(.playing(track("1")))
        #expect(engine.displayed?.id == NowPlayingModule.compactID)
        module.handle(.playing(track("2")))
        #expect(engine.displayed?.id == NowPlayingModule.peekID)
    }

    @Test func pauseEndsAfterGraceAndStopEndsNow() {
        let scheduler = ManualScheduler()
        let engine = ActivityEngine(scheduler: scheduler)
        let module = testModule(engine)
        module.handle(.playing(track("1")))
        module.handle(.paused(track("1", playing: false)))
        #expect(engine.displayed?.id == NowPlayingModule.compactID)
        scheduler.advance(by: NowPlayingModule.pausedGrace + 0.01)
        #expect(engine.displayed == nil)

        module.handle(.playing(track("2")))
        module.handle(.stopped(.spotify))
        #expect(engine.displayed == nil)
    }

    @Test func otherPlayerCannotPauseCurrent() {
        let engine = ActivityEngine(scheduler: ManualScheduler())
        let module = testModule(engine)
        module.handle(.playing(track("1")))
        module.handle(.paused(track("m", playing: false, player: .music)))
        module.handle(.stopped(.music))
        #expect(module.current?.player == .spotify)
        #expect(engine.activity(NowPlayingModule.compactID)?.expiresAt == nil)
    }

    @Test func disabledClears() {
        let engine = ActivityEngine(scheduler: ManualScheduler())
        let module = testModule(engine)
        module.handle(.playing(track("1")))
        module.isEnabled = { false }
        module.handle(.playing(track("2")))
        #expect(engine.displayed == nil)
    }

    @Test func trackPeekCanBeDisabled() {
        let engine = ActivityEngine(scheduler: ManualScheduler())
        let module = testModule(engine)
        module.showsTrackPeek = { false }
        module.handle(.playing(track("1")))
        #expect(engine.displayed?.id == NowPlayingModule.compactID)
    }
}

@MainActor
@Suite("System levels & activity layout")
struct SystemLevelTests {
    @Test func mediaKeyDecoding() {
        // data1 = key << 16 | state << 8; 0xA = down, 0xB = up.
        let down = SystemLevelMonitor.decodeMediaKey(data1: (2 << 16) | (0xA << 8))
        #expect(down?.key == .brightnessUp)
        #expect(down?.isDown == true)
        #expect(SystemLevelMonitor.decodeMediaKey(data1: (3 << 16) | (0xB << 8))?.isDown == false)
        #expect(SystemLevelMonitor.decodeMediaKey(data1: (21 << 16) | (0xA << 8))?.key == .illuminationUp)
        #expect(SystemLevelMonitor.decodeMediaKey(data1: 99 << 16) == nil)
    }

    @Test func hudSymbols() {
        #expect(HUDContent(kind: .volume, level: 0.8, isMuted: true).symbolName == "speaker.slash.fill")
        #expect(HUDContent(kind: .volume, level: 0, isMuted: false).symbolName == "speaker.slash.fill")
        #expect(HUDContent(kind: .volume, level: 0.2, isMuted: false).symbolName == "speaker.wave.1.fill")
        #expect(HUDContent(kind: .volume, level: 0.9, isMuted: false).symbolName == "speaker.wave.3.fill")
        #expect(HUDContent(kind: .displayBrightness, level: 0.3, isMuted: false).symbolName == "sun.min.fill")
    }
}
