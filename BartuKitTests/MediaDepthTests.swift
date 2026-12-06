import AppKit
import Foundation
import Testing
@testable import BartuKit

private func pixels(_ colors: [(r: UInt8, g: UInt8, b: UInt8, count: Int)]) -> [UInt8] {
    colors.flatMap { entry in Array(repeating: [entry.r, entry.g, entry.b, 255], count: entry.count).flatMap { $0 } }
}

@Suite("Artwork palette")
struct ArtworkPaletteTests {
    @Test func picksTheVividColorNotTheBackground() throws {
        // Mostly near-black with a clear blue subject.
        let art = pixels([(8, 8, 10, 700), (30, 90, 220, 250), (250, 250, 250, 50)])
        let accent = try #require(ArtworkPalette.accent(from: ArtworkPalette.palette(rgba: art)))
        let (hue, _, _) = accent.hsb
        #expect(hue > 0.55 && hue < 0.7) // blue
        #expect(accent.contrast(with: .black) >= ArtworkPalette.minimumContrast)
    }

    @Test func grayscaleArtworkHasNoAccent() {
        let art = pixels([(10, 10, 10, 500), (128, 128, 128, 300), (245, 245, 245, 200)])
        #expect(ArtworkPalette.accent(from: ArtworkPalette.palette(rgba: art)) == nil)
    }

    @Test func darkColorsAreBrightenedToAAContrast() {
        let dark = PaletteColor(red: 0.2, green: 0.02, blue: 0.05)
        #expect(dark.contrast(with: .black) < 4.5)
        let fixed = ArtworkPalette.accessible(dark)
        #expect(fixed.contrast(with: .black) >= 4.5)
        #expect(abs(fixed.hsb.hue - dark.hsb.hue) < 0.02) // same hue family
    }

    @Test func contrastMath() {
        #expect(abs(PaletteColor(red: 1, green: 1, blue: 1).contrast(with: .black) - 21) < 0.01)
        #expect(PaletteColor.black.contrast(with: .black) == 1)
    }

    @Test func transparentPixelsAreIgnored() {
        let art: [UInt8] = [255, 0, 0, 0, 255, 0, 0, 0]
        #expect(ArtworkPalette.palette(rgba: art).isEmpty)
    }
}

@Suite("Lyrics follow")
struct LyricsFollowTests {
    private let follow = LyricsFollow(lines: LRCParser.parse("[00:01.00]one\n[00:04.00]two\n[00:06.00]\n[00:08.00]three\n[00:10.00]four"))

    @Test func currentLineIncludingGaps() {
        #expect(follow.currentIndex(at: 0.5) == nil)
        #expect(follow.currentIndex(at: 4.2) == 1)
        #expect(follow.currentIndex(at: 7) == 2) // instrumental gap keeps its place
        #expect(follow.currentIndex(at: 99) == 4)
    }

    @Test func windowIsPreviousCurrentAndTwoNext() {
        #expect(follow.window(at: 4.5) == 0..<4)
        #expect(follow.window(at: 0) == 0..<3)
        #expect(follow.window(at: 99) == 3..<5)
        #expect(LyricsFollow(lines: []).window(at: 1).isEmpty)
    }

    @Test func currentLineIsMostProminent() {
        #expect(LyricsFollowView.opacity(index: 3, current: 3) > LyricsFollowView.opacity(index: 2, current: 3))
        #expect(LyricsFollowView.opacity(index: 2, current: 3) > LyricsFollowView.opacity(index: 0, current: 3))
    }
}

@MainActor
@Suite("Media panel modes")
struct MediaPanelModeTests {
    @Test func lyricsModeResetsWhenThePlayerCloses() {
        let scheduler = ManualScheduler()
        let engine = ActivityEngine(scheduler: scheduler)
        let coordinator = IslandCoordinator(engine: engine, scheduler: scheduler, animator: ImmediateIslandAnimator())
        coordinator.needsPanel = { true }
        engine.submit(id: "music", priority: .passiveMedia, presentation: .compact, content: .nowPlaying(NowPlayingContent(
            player: .spotify, title: "t", artist: "a", album: nil, isPlaying: true, duration: 100, position: 1,
            positionUpdatedAt: Date(), trackIdentifier: "x")))
        scheduler.advance(by: IslandTiming.openDelay)
        coordinator.expand()
        coordinator.setMediaPanelMode(.lyrics)
        #expect(coordinator.mediaPanelMode == .lyrics)
        coordinator.collapse()
        #expect(coordinator.mediaPanelMode == .nowPlaying)
    }

    @Test func fullLyricsPanelIsTallerAndFitsThePanel() {
        let notch = CGSize(width: 185, height: 32)
        let line = ActivityLayout.panel(notch: notch, lyrics: true)
        let full = ActivityLayout.panel(notch: notch, lyrics: true, fullLyrics: true)
        #expect(full.size.height > line.size.height)
        #expect(full.size.width == line.size.width) // grows down, not wider
    }
}

@Suite("Queue capability")
struct QueueCapabilityTests {
    private func track(source: NowPlayingContent.Source, index: Int?, count: Int?) -> NowPlayingContent {
        NowPlayingContent(player: .music, title: "t", artist: nil, album: nil, isPlaying: true, duration: 1, position: 0,
                          positionUpdatedAt: Date(), trackIdentifier: "q", source: source, queueIndex: index, queueCount: count)
    }

    @Test func onlyReliableSourcesGetQueueUI() {
        #expect(track(source: .systemNowPlaying, index: 3, count: 12).queueCapability == .positionOnly)
        #expect(track(source: .systemNowPlaying, index: nil, count: 12).queueCapability == .none)
        #expect(track(source: .systemNowPlaying, index: 1, count: 1).queueCapability == .none)
        #expect(track(source: .playerNotifications, index: 3, count: 12).queueCapability == .none)
    }
}
