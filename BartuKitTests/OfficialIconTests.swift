import AppKit
import Foundation
import Testing
@testable import BartuKit

// MARK: - Remote notification store (sanitized fixtures)

@Suite("Remote notification store")
struct RemoteNotificationStoreTests {
    /// Same shape as macOS 27's Library.plist: a keyed archive of
    /// [iOS bundle id: storage UUID]. Identifiers only, no content.
    private func libraryData() throws -> Data {
        let mapping: NSDictionary = [
            "net.whatsapp.WhatsApp": "ACBBB55B-E8AA-49BC-8438-60BE26B567F2",
            "com.burbn.instagram": "8D42BF1E-5D55-459A-AC3A-DD631CC86EFB",
            "com.apple.Preferences": "9CEF8AD8-D852-4EAF-B7F3-0AFFAADEB89F",
        ]
        return try NSKeyedArchiver.archivedData(withRootObject: mapping, requiringSecureCoding: false)
    }

    @Test func decodesBundleIdentifierToStorageMapping() throws {
        let apps = try RemoteNotificationStore.loadLibrary(from: libraryData())
        #expect(apps.count == 3)
        #expect(apps.first { $0.bundleIdentifier == "net.whatsapp.WhatsApp" }?.storageIdentifier == "ACBBB55B-E8AA-49BC-8438-60BE26B567F2")
        #expect(apps.first { $0.bundleIdentifier == "com.burbn.instagram" }?.storageIdentifier == "8D42BF1E-5D55-459A-AC3A-DD631CC86EFB")
    }

    @Test func garbageIsNotALibrary() throws {
        #expect(throws: (any Error).self) { try RemoteNotificationStore.loadLibrary(from: Data("nope".utf8)) }
        let notADictionary = try NSKeyedArchiver.archivedData(withRootObject: ["a", "b"] as NSArray, requiringSecureCoding: false)
        #expect(try RemoteNotificationStore.loadLibrary(from: notADictionary).isEmpty)
    }

    @Test func probeReportsMissingStoreAsUnavailable() {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        if case .unavailable = RemoteNotificationStore.probe(directory: missing) {} else {
            Issue.record("expected .unavailable")
        }
    }

    @Test func probeReadsAnAccessibleStore() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try libraryData().write(to: directory.appendingPathComponent("Library.plist"))
        #expect(RemoteNotificationStore.probe(directory: directory) == .available)
        #expect(try RemoteNotificationStore.loadLibrary(directory: directory).count == 3)
    }

    /// Delivered records are private archive objects; the reader extracts
    /// string fields from any object that has title/body keys.
    @Test func extractsDeliveredRecordsFromArchive() throws {
        let data = try NSKeyedArchiver.archivedData(
            withRootObject: [TestRecord(title: "Berrak", body: "Neredesin?", date: Date(timeIntervalSinceReferenceDate: 100))] as NSArray,
            requiringSecureCoding: false
        )
        let records = RemoteNotificationStore.deliveredRecords(fromArchiveData: data)
        #expect(records == [RemoteDeliveredRecord(title: "Berrak", subtitle: nil, body: "Neredesin?", date: Date(timeIntervalSinceReferenceDate: 100))])
    }

    @Test func emptyDeliveredArchiveHasNoRecords() throws {
        let empty = try NSKeyedArchiver.archivedData(withRootObject: NSArray(), requiringSecureCoding: false)
        #expect(RemoteNotificationStore.deliveredRecords(fromArchiveData: empty).isEmpty)
    }
}

@objc(NNTestRecord)
private final class TestRecord: NSObject, NSCoding {
    let title: String
    let body: String
    let date: Date
    init(title: String, body: String, date: Date) { self.title = title; self.body = body; self.date = date }
    func encode(with coder: NSCoder) {
        coder.encode(title, forKey: "title")
        coder.encode(body, forKey: "body")
        coder.encode(date, forKey: "date")
    }
    required init?(coder: NSCoder) { nil }
}

// MARK: - Temporal matching

@Suite("Remote identity matching")
struct RemoteIdentityMatcherTests {
    let t0 = Date(timeIntervalSinceReferenceDate: 10_000)
    let whatsApp = RemoteAppIdentity(bundleIdentifier: "net.whatsapp.WhatsApp", storageIdentifier: "A", displayName: nil)
    let instagram = RemoteAppIdentity(bundleIdentifier: "com.burbn.instagram", storageIdentifier: "B", displayName: nil)
    let other = RemoteAppIdentity(bundleIdentifier: "com.example.chat", storageIdentifier: "C", displayName: nil)

    private func candidate(_ identity: RemoteAppIdentity, modified offset: TimeInterval?, records: [RemoteDeliveredRecord] = []) -> RemoteMatchCandidate {
        RemoteMatchCandidate(identity: identity, deliveredModifiedAt: offset.map { t0.addingTimeInterval($0) }, records: records)
    }

    @Test func contentMatchIsExact() {
        let record = RemoteDeliveredRecord(title: "Berrak", subtitle: nil, body: "Neredesin?", date: t0)
        let match = RemoteIdentityMatcher.match(
            candidates: [candidate(whatsApp, modified: -0.5, records: [record]), candidate(instagram, modified: -0.4)],
            appName: "WhatsApp", title: "Berrak", body: "Neredesin?", capturedAt: t0
        )
        #expect(match == RemoteIdentityMatch(bundleIdentifier: "net.whatsapp.WhatsApp", confidence: .exact))
    }

    @Test func sameTextInTwoAppsIsAmbiguous() {
        let record = RemoteDeliveredRecord(title: "Hi", subtitle: nil, body: "Hello", date: nil)
        let match = RemoteIdentityMatcher.match(
            candidates: [candidate(whatsApp, modified: -1, records: [record]), candidate(other, modified: -1, records: [record])],
            appName: "WhatsApp", title: "Hi", body: "Hello", capturedAt: t0
        )
        #expect(match == nil)
    }

    @Test func timingPlusKnownIdentityIsHigh() {
        let match = RemoteIdentityMatcher.match(
            candidates: [candidate(whatsApp, modified: -1), candidate(instagram, modified: -2), candidate(other, modified: -500)],
            appName: "WhatsApp", title: "Berrak", body: "x", capturedAt: t0
        )
        #expect(match == RemoteIdentityMatch(bundleIdentifier: "net.whatsapp.WhatsApp", confidence: .high))
    }

    @Test func singleRecentUnknownAppIsTimingOnly() {
        let match = RemoteIdentityMatcher.match(
            candidates: [candidate(other, modified: -1), candidate(whatsApp, modified: -300)],
            appName: "Example Chat", title: "a", body: "b", capturedAt: t0
        )
        #expect(match == RemoteIdentityMatch(bundleIdentifier: "com.example.chat", confidence: .timing))
    }

    @Test func nothingRecentMeansNoMatch() {
        let match = RemoteIdentityMatcher.match(
            candidates: [candidate(whatsApp, modified: -60), candidate(instagram, modified: nil)],
            appName: "WhatsApp", title: "a", body: "b", capturedAt: t0
        )
        #expect(match == nil)
    }

    @Test func twoRecentUnknownAppsAreAmbiguous() {
        let match = RemoteIdentityMatcher.match(
            candidates: [candidate(other, modified: -1), candidate(instagram, modified: -1)],
            appName: "Example Chat", title: "a", body: "b", capturedAt: t0
        )
        #expect(match == nil)
    }
}

// MARK: - App Store validation

@Suite("App Store lookup validation")
struct AppStoreClientTests {
    private func app(_ bundle: String, _ name: String) -> AppStoreApp {
        AppStoreApp(bundleId: bundle, trackName: name, sellerName: nil, artworkUrl60: nil, artworkUrl100: nil,
                    artworkUrl512: "https://example.invalid/\(bundle).jpg")
    }

    @Test func parsesRealLookupShape() {
        let json = #"{"resultCount":1,"results":[{"bundleId":"net.whatsapp.WhatsApp","trackName":"WhatsApp Messenger","sellerName":"WhatsApp Inc.","artworkUrl60":"https://a/60.jpg","artworkUrl100":"https://a/100.jpg","artworkUrl512":"https://a/512.jpg","kind":"software"}]}"#
        let results = AppStoreClient.parse(Data(json.utf8))
        #expect(results.count == 1)
        #expect(results[0].bundleId == "net.whatsapp.WhatsApp")
        #expect(results[0].bestArtworkURL?.absoluteString == "https://a/512.jpg")
    }

    @Test func lookupRequiresExactBundleIdentifier() {
        let results = [app("net.whatsapp.WhatsAppSMB", "WhatsApp Business")]
        #expect(AppStoreClient.validatedLookup(results, bundleIdentifier: "net.whatsapp.WhatsApp") == nil)
        #expect(AppStoreClient.validatedLookup([app("net.whatsapp.WhatsApp", "WhatsApp Messenger")], bundleIdentifier: "net.whatsapp.WhatsApp") != nil)
    }

    @Test func searchUsesKnownIdentityForLongStoreNames() {
        let results = [app("net.whatsapp.WhatsAppSMB", "WhatsApp Business"), app("net.whatsapp.WhatsApp", "WhatsApp Messenger")]
        #expect(AppStoreClient.verifiedSearchResult(results, appName: "WhatsApp")?.bundleId == "net.whatsapp.WhatsApp")
    }

    @Test func searchAcceptsUniqueExactName() {
        let results = [app("com.burbn.instagram", "Instagram"), app("com.example.insta", "Insta Saver for Instagram")]
        #expect(AppStoreClient.verifiedSearchResult(results, appName: "Instagram")?.bundleId == "com.burbn.instagram")
    }

    @Test func ambiguousGenericNamesAreRejected() {
        // "Drive": nothing is named exactly that → reject.
        let noExact = [app("com.google.Drive", "Google Drive"), app("com.example.drive", "Drive - Car Tracker")]
        #expect(AppStoreClient.verifiedSearchResult(noExact, appName: "Drive") == nil)
        // Two different apps named exactly "Notes" → reject.
        let twoExact = [app("com.a.notes", "Notes"), app("com.b.notes", "Notes")]
        #expect(AppStoreClient.verifiedSearchResult(twoExact, appName: "Notes") == nil)
    }

    @Test func timingMatchesNeedAConsistentStoreName() {
        #expect(OfficialAppIconService.name("WhatsApp", matches: app("x", "WhatsApp Messenger")))
        #expect(OfficialAppIconService.name("Instagram", matches: app("x", "Instagram")))
        #expect(!OfficialAppIconService.name("Drive", matches: app("x", "Google Drive")))
        #expect(!OfficialAppIconService.name("Chat", matches: app("x", "Chatbot AI")))
    }
}

// MARK: - Cache, offline, priority

/// Fake network: canned responses per URL substring, or offline.
final class FakeFetcher: HTTPFetching, @unchecked Sendable {
    var responses: [String: Data] = [:]
    var isOffline = false
    private(set) var requests: [URL] = []
    private let lock = NSLock()

    func data(from url: URL) async throws -> Data {
        lock.withLock { requests.append(url) }
        if isOffline { throw URLError(.notConnectedToInternet) }
        for (key, data) in responses where url.absoluteString.contains(key) { return data }
        throw URLError(.fileDoesNotExist)
    }
}

@MainActor
@Suite("Official icon service")
struct OfficialAppIconServiceTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("icons-\(UUID().uuidString)")
    let defaults = UserDefaults(suiteName: "icons-\(UUID().uuidString)")!

    static let artworkPNG: Data = {
        let image = NSImage(size: NSSize(width: 64, height: 64), flipped: false) { rect in
            NSColor.systemGreen.setFill(); rect.fill(); return true
        }
        let rep = NSBitmapImageRep(data: image.tiffRepresentation!)!
        return rep.representation(using: .png, properties: [:])!
    }()

    static let whatsAppLookup = Data(#"{"resultCount":1,"results":[{"bundleId":"net.whatsapp.WhatsApp","trackName":"WhatsApp Messenger","sellerName":"WhatsApp Inc.","artworkUrl512":"https://is1-ssl.mzstatic.com/wa512.jpg"}]}"#.utf8)

    private func service(fetcher: FakeFetcher, now: @escaping () -> Date = Date.init) -> OfficialAppIconService {
        OfficialAppIconService(
            cache: OfficialArtworkCache(directory: directory, now: now),
            fetcher: fetcher, remote: nil, defaults: defaults, now: now
        )
    }

    private func onlineFetcher() -> FakeFetcher {
        let fetcher = FakeFetcher()
        fetcher.responses = ["bundleId=net.whatsapp.WhatsApp&": Self.whatsAppLookup, "wa512.jpg": Self.artworkPNG]
        return fetcher
    }

    @Test func fetchesValidatesAndCaches() async {
        let fetcher = onlineFetcher()
        let service = service(fetcher: fetcher)
        #expect(service.cachedIcon(appName: "WhatsApp") == nil)

        let artwork = await service.officialIcon(appName: "WhatsApp", title: "Berrak", body: "x", capturedAt: Date())
        #expect(artwork?.bundleIdentifier == "net.whatsapp.WhatsApp")
        #expect(artwork?.source == .appStoreLookup)

        // Next time: straight from cache, no network.
        let before = fetcher.requests.count
        #expect(service.cachedIcon(appName: "WhatsApp")?.source == .officialCache)
        #expect(fetcher.requests.count == before)
        #expect(!fetcher.requests.contains { $0.absoluteString.contains("Berrak") }) // never sends content
    }

    @Test func offlineWithoutCacheFallsBack() async {
        let fetcher = FakeFetcher()
        fetcher.isOffline = true
        let artwork = await service(fetcher: fetcher).officialIcon(appName: "WhatsApp", title: nil, body: nil, capturedAt: Date())
        #expect(artwork == nil)
    }

    @Test func offlineWithStaleCacheStillShowsOfficialIcon() async {
        var clock = Date()
        let fetcher = onlineFetcher()
        let service = service(fetcher: fetcher, now: { clock })
        _ = await service.officialIcon(appName: "WhatsApp", title: nil, body: nil, capturedAt: clock)

        clock = clock.addingTimeInterval(OfficialArtworkCache.defaultTTL + 3600) // expired
        fetcher.isOffline = true
        let entry = service.cache.entry(for: "net.whatsapp.WhatsApp")
        #expect(entry?.isStale == true)
        #expect(service.cachedIcon(appName: "WhatsApp")?.source == .officialCache)
    }

    @Test func cacheExpiryIsThirtyDays() throws {
        var clock = Date()
        let cache = OfficialArtworkCache(directory: directory, now: { clock })
        try cache.store(pngData: Self.artworkPNG, metadata: .init(
            bundleIdentifier: "com.burbn.instagram", trackName: "Instagram", sellerName: nil, artworkURL: nil, fetchedAt: clock
        ))
        #expect(cache.entry(for: "com.burbn.instagram")?.isStale == false)
        clock = clock.addingTimeInterval(29 * 24 * 3600)
        #expect(cache.entry(for: "com.burbn.instagram")?.isStale == false)
        clock = clock.addingTimeInterval(2 * 24 * 3600)
        #expect(cache.entry(for: "com.burbn.instagram")?.isStale == true)
        #expect(cache.entry(for: "com.example.missing") == nil)
    }

    @Test func mismatchedLookupIsRejected() async {
        let fetcher = FakeFetcher()
        fetcher.responses = ["bundleId=": Data(#"{"resultCount":1,"results":[{"bundleId":"com.evil.clone","trackName":"WhatsApp","artworkUrl512":"https://x/1.jpg"}]}"#.utf8),
                             "search?": Data(#"{"resultCount":0,"results":[]}"#.utf8)]
        let artwork = await service(fetcher: fetcher).officialIcon(appName: "WhatsApp", title: nil, body: nil, capturedAt: Date())
        #expect(artwork == nil)
    }

    @Test func disabledMeansNoNetwork() async {
        let fetcher = onlineFetcher()
        let service = service(fetcher: fetcher)
        service.isEnabled = { false }
        #expect(await service.officialIcon(appName: "WhatsApp", title: nil, body: nil, capturedAt: Date()) == nil)
        #expect(fetcher.requests.isEmpty)
    }

    @Test func iconSourcePriority() {
        #expect(AppIconSource.installedBundle.rank > AppIconSource.officialCache.rank)
        #expect(AppIconSource.appStoreLookup.rank > AppIconSource.knownFallback.rank)
        #expect(AppIconSource.knownFallback.rank > AppIconSource.monogram.rank)
        #expect(AppIconSource.officialCache.isOfficialArtwork && !AppIconSource.knownFallback.isOfficialArtwork)
    }

    @Test func mergingNeverDowngradesArtwork() {
        let official = NSImage(size: NSSize(width: 1, height: 1))
        var shown = makeNotification(body: "one")
        shown = shown.withIcon(official, source: .officialCache, remoteBundleIdentifier: "net.whatsapp.WhatsApp")
        var newer = makeNotification(body: "two")
        newer = newer.withIcon(NSImage(size: NSSize(width: 2, height: 2)), source: .knownFallback, remoteBundleIdentifier: nil)
        let merged = shown.merging(newer)
        #expect(merged.iconSource == .officialCache)
        #expect(merged.appIcon === official)
        #expect(merged.body == "two")
    }
}

@MainActor
@Suite("Presentation icon upgrade")
struct PresentationIconUpgradeTests {
    @Test func upgradesVisibleAndQueuedWithoutTouchingTiming() {
        let scheduler = ManualScheduler()
        let controller = NotchPresentationController(
            scheduler: scheduler, animator: ImmediateIslandAnimator(),
            timing: PresentationTiming(openDelay: 0, settleDuration: 0.5, contentOutDuration: 0.1, collapseDuration: 0.4)
        )
        let visible = makeNotification(app: "WhatsApp", bundle: nil, title: "Berrak").withIcon(NSImage(), source: .knownFallback, remoteBundleIdentifier: nil)
        let queued = makeNotification(app: "Instagram", bundle: nil, title: "zeynep").withIcon(NSImage(), source: .knownFallback, remoteBundleIdentifier: nil)
        controller.enqueue(visible)
        controller.enqueue(queued)
        scheduler.advance(by: 1)

        let official = NSImage(size: NSSize(width: 3, height: 3))
        controller.upgradeIcon(applicationKey: visible.applicationKey, icon: official, source: .appStoreLookup, remoteBundleIdentifier: "net.whatsapp.WhatsApp")
        #expect(controller.current?.iconSource == .appStoreLookup)
        #expect(controller.current?.remoteBundleIdentifier == "net.whatsapp.WhatsApp")

        // A worse icon never replaces a better one.
        controller.upgradeIcon(applicationKey: visible.applicationKey, icon: NSImage(), source: .knownFallback, remoteBundleIdentifier: nil)
        #expect(controller.current?.iconSource == .appStoreLookup)

        // Timing unchanged: still dismisses at t = 5.
        scheduler.advance(by: 3.9)
        #expect(controller.phase == .expanded)
        scheduler.advance(by: 0.1)
        #expect(controller.phase == .dismissing)
    }
}
