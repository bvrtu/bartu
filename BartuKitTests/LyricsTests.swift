import Foundation
import Testing
@testable import BartuKit

@Suite("Synced lyrics")
struct LyricsTests {
    @Test func parsesLRC() {
        let lines = LRCParser.parse("""
        [ar:Someone]
        [00:01.50] First line
        [00:05.00][01:10.25]Chorus
        [00:08.00]
        not a lyric
        """)
        #expect(lines.map(\.time) == [1.5, 5, 8, 70.25])
        #expect(lines.map(\.text) == ["First line", "Chorus", "", "Chorus"])
    }

    @Test func currentLineHonoursGaps() {
        let lyrics = SyncedLyrics(lines: LRCParser.parse("[00:01.00]a\n[00:03.00]\n[00:05.00]b"), provider: "Test")
        #expect(lyrics.line(at: 0.5) == nil)
        #expect(lyrics.line(at: 2)?.text == "a")
        #expect(lyrics.line(at: 4) == nil) // instrumental gap
        #expect(lyrics.line(at: 99)?.text == "b")
    }
}

private struct FakeLyricsProvider: LyricsProvider {
    let name = "Fake"
    let calls: Counter
    final class Counter: @unchecked Sendable { var value = 0 }

    func lyrics(title: String, artist: String, album: String?, duration: Double?) async -> SyncedLyrics? {
        calls.value += 1
        return SyncedLyrics(lines: [.init(time: 0, text: title)], provider: name)
    }
}

@MainActor
@Suite("Lyrics module")
struct LyricsModuleTests {
    private func track(_ id: String, artist: String? = "A") -> NowPlayingContent {
        NowPlayingContent(player: .spotify, title: "T\(id)", artist: artist, album: nil, isPlaying: true,
                          duration: 100, position: 0, positionUpdatedAt: Date(), trackIdentifier: id)
    }

    @Test func offByDefaultAndNeverFetchesWhenOff() async {
        let counter = FakeLyricsProvider.Counter()
        let module = LyricsModule()
        module.provider = FakeLyricsProvider(calls: counter)
        module.trackChanged(track("1"))
        await module.task?.value
        #expect(counter.value == 0)
        #expect(module.lyrics == nil)
    }

    @Test func fetchesOncePerTrackAndCaches() async {
        let counter = FakeLyricsProvider.Counter()
        let module = LyricsModule()
        module.provider = FakeLyricsProvider(calls: counter)
        module.isEnabled = { true }
        module.trackChanged(track("1"))
        await module.task?.value
        #expect(module.lyrics(for: track("1"))?.lines.first?.text == "T1")
        module.trackChanged(track("2"))
        await module.task?.value
        module.trackChanged(track("1"))
        #expect(module.lyrics(for: track("1")) != nil) // from memory
        #expect(counter.value == 2)
        #expect(module.lyrics(for: track("2")) == nil) // not the current track
    }

    @Test func needsAnArtist() async {
        let counter = FakeLyricsProvider.Counter()
        let module = LyricsModule()
        module.provider = FakeLyricsProvider(calls: counter)
        module.isEnabled = { true }
        module.trackChanged(track("1", artist: nil))
        await module.task?.value
        #expect(counter.value == 0)
    }
}
