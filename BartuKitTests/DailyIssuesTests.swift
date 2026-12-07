import AppKit
import Foundation
import Testing
@testable import BartuKit

private func track(_ id: String, title: String = "Song", artist: String = "Artist", playing: Bool = true) -> NowPlayingContent {
    NowPlayingContent(player: .init(bundleIdentifier: "com.spotify.client"), title: title, artist: artist, album: nil,
                      isPlaying: playing, duration: 200, position: 10, positionUpdatedAt: Date(timeIntervalSinceReferenceDate: 0),
                      trackIdentifier: id, source: .systemNowPlaying)
}

@MainActor
@Suite("Artwork survives re-keyed tracks")
struct ArtworkRekeyTests {
    private let png = OfficialAppIconServiceTests.artworkPNG

    private func make() -> (NowPlayingModule, NowPlayingArtworkProvider) {
        let module = testModule(ActivityEngine(scheduler: ManualScheduler()))
        let artwork = NowPlayingArtworkProvider()
        module.artwork = artwork
        return (module, artwork)
    }

    @Test func sameSongWithANewIdentifierKeepsItsArtwork() {
        let (module, artwork) = make()
        module.handleSystem(.playing(track("Song|Artist")))       // first report: no content id yet
        artwork.provide(png, for: "Song|Artist")
        #expect(artwork.image(for: module.current!) != nil)
        module.handleSystem(.playing(track("item-42")))           // the real content-item id arrives
        #expect(module.current?.trackIdentifier == "item-42")
        #expect(artwork.image(for: module.current!) != nil)       // used to vanish here
        module.handleSystem(.paused(track("item-43", playing: false)))
        #expect(artwork.image(for: module.current!) != nil)       // same while paused
    }

    @Test func artworkThatArrivesUnderTheNewIdentifierStillShows() {
        let (module, artwork) = make()
        module.handleSystem(.playing(track("Song|Artist")))       // the song starts, no artwork yet
        artwork.provide(png, for: track("item-42"))               // artwork lands with the real id first
        #expect(artwork.image(for: module.current!) != nil)       // the island shows it right away
        module.handleSystem(.playing(track("item-42")))
        #expect(artwork.image(for: module.current!) != nil)
    }

    @Test func artworkForAnotherSongIsIgnored() {
        let (module, artwork) = make()
        module.handleSystem(.playing(track("a")))
        artwork.provide(png, for: track("b", title: "Next Song"))
        #expect(artwork.image(for: module.current!) == nil)
    }

    @Test func aDifferentSongStillClearsIt() {
        let (module, artwork) = make()
        module.handleSystem(.playing(track("a")))
        artwork.provide(png, for: "a")
        module.handleSystem(.playing(track("b", title: "Next Song")))
        #expect(artwork.image(for: module.current!) == nil)       // waits for the new song's artwork
        artwork.provide(png, for: "b")
        #expect(artwork.image(for: module.current!) != nil)
    }
}

@Suite("App name when the title repeats it")
struct RepeatedAppNameTests {
    private let parser = NotificationParser()

    @Test func leadingNameSurvivesATitleEqualToIt() {
        #expect(parser.leadingName(in: "Mackolik, Mackolik, Gol! 1-0", texts: ["Mackolik", "Gol! 1-0"]) == "Mackolik")
        #expect(parser.leadingName(in: "Fitness, Halkalarını kapat, Bugün 20 dakika kaldı",
                                   texts: ["Halkalarını kapat", "Bugün 20 dakika kaldı"]) == "Fitness")
        #expect(parser.leadingName(in: "WhatsApp, Ayşe, Merhaba, nasılsın", texts: ["Ayşe", "Merhaba, nasılsın"]) == "WhatsApp")
    }

    @Test func noNameWhenTheDescriptionStartsWithTheTexts() {
        #expect(parser.leadingName(in: "Ayşe, Merhaba", texts: ["Ayşe", "Merhaba"]) == nil)
        #expect(parser.leadingName(in: nil, texts: ["x"]) == nil)
    }

    @Test func interruptionLabelsAreSkipped() {
        let label = ["ZAMANA DUYARLI", "TIME SENSITIVE"].first { BannerLabelCatalog.system.isLabel($0) } ?? "TIME SENSITIVE"
        #expect(BannerLabelCatalog.system.isLabel(label))
        #expect(parser.leadingName(in: "\(label), Mackolik, Mackolik, Gol!", texts: ["Mackolik", "Gol!"]) == "Mackolik")
    }

    @Test func fullBannerKeepsItsAppWhenTitleEqualsAppName() throws {
        let banner = AXNodeSnapshot(
            role: "AXGroup", subrole: "AXNotificationCenterBanner",
            description: "Mackolik, Mackolik, Gol! 1-0",
            frame: CGRect(x: 1100, y: 40, width: 344, height: 58),
            children: [
                AXNodeSnapshot(role: "AXStaticText", value: "Mackolik", identifier: "title"),
                AXNodeSnapshot(role: "AXStaticText", value: "Gol! 1-0", identifier: "body"),
            ]
        )
        let parsed = try #require(parser.extract(from: banner, ancestors: [], strategy: .subrole))
        #expect(parsed.appName == "Mackolik")
        #expect(parsed.title == "Mackolik")
    }
}

@Suite("Apple's own iPhone apps")
struct AppleFirstPartySearchTests {
    private func app(_ bundle: String, _ name: String, _ seller: String) -> AppStoreApp {
        AppStoreApp(bundleId: bundle, trackName: name, sellerName: seller, artworkUrl60: nil, artworkUrl100: nil, artworkUrl512: nil)
    }

    @Test func fitnessResolvesToApplesApp() {
        let results = [app("com.apple.Fitness", "Apple Fitness", "Apple Distribution International"),
                       app("com.aiti.FitnessOnline", "Gym Workout App & Fitness Plan", "FITNESS ONLINE MChJ"),
                       app("com.vgfit.fitnessvip", "Fitness & Bodybuilding Pro", "VGFIT LLC")]
        #expect(AppStoreClient.verifiedSearchResult(results, appName: "Fitness")?.bundleId == "com.apple.Fitness")
    }

    @Test func catalogMatchesApplesShortNames() {
        let catalog = MirroredAppCatalog(bundleIdentifiers: ["com.apple.Fitness", "com.domainname.mackolik"],
                                         names: ["com.apple.Fitness": "Apple Fitness",
                                                 "com.domainname.mackolik": "Mackolik Live Score | M Scores"])
        #expect(catalog.match(appName: "Fitness") == "com.apple.Fitness")
        #expect(catalog.match(appName: "Apple Fitness") == "com.apple.Fitness")
        #expect(catalog.match(appName: "Mackolik Live Score") == "com.domainname.mackolik")
    }

    @Test func onlyAppleAsSellerCounts() {
        let results = [app("com.fake.fitness", "Apple Fitness", "Fake Apps LLC")]
        #expect(AppStoreClient.verifiedSearchResult(results, appName: "Fitness") == nil)
    }
}
