import AppKit
import Foundation
import Testing
@testable import BartuKit

private func lookup(_ bundle: String, _ name: String, seller: String = "Dev", art: String) -> Data {
    Data(#"{"resultCount":1,"results":[{"bundleId":"\#(bundle)","trackName":"\#(name)","sellerName":"\#(seller)","artworkUrl512":"https://is1.mzstatic.com/\#(art)"}]}"#.utf8)
}

private let empty = Data(#"{"resultCount":0,"results":[]}"#.utf8)

private func search(_ apps: [(String, String, String)]) -> Data {
    let items = apps.map { #"{"bundleId":"\#($0.0)","trackName":"\#($0.1)","sellerName":"\#($0.2)","artworkUrl512":"https://is1.mzstatic.com/\#($0.0).jpg"}"# }
    return Data(#"{"resultCount":\#(apps.count),"results":[\#(items.joined(separator: ","))]}"#.utf8)
}

@MainActor
@Suite("Icon resolution v2")
struct IconResolutionV2Tests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("icons2-\(UUID().uuidString)")
    let iconDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("custom-\(UUID().uuidString)")
    let defaults = UserDefaults(suiteName: "icons2-\(UUID().uuidString)")!
    let png = OfficialAppIconServiceTests.artworkPNG

    private func make(_ fetcher: FakeFetcher, catalog: Set<String> = [], country: String = "tr") -> OfficialAppIconService {
        let service = OfficialAppIconService(
            cache: OfficialArtworkCache(directory: directory), fetcher: fetcher, remote: nil,
            mappings: AppIdentityMappingStore(defaults: defaults, iconDirectory: iconDirectory)
        )
        service.country = country
        service.prewarmSpacing = 0
        service.catalogBundleIdentifiers = { catalog }
        return service
    }

    // MARK: Catalog

    @Test func catalogDecodesSectionSettingsNames() {
        let names = ["tr.kirmizikutu.alarm.sectionsettings", "net.whatsapp.WhatsApp.sectionsettings", ".DS_Store", "notes.txt"]
        #expect(MirroredAppCatalog.bundleIdentifiers(sectionSettingsFileNames: names) == ["tr.kirmizikutu.alarm", "net.whatsapp.WhatsApp"])
    }

    @Test func catalogMatchesNamesUniquely() {
        let catalog = MirroredAppCatalog(
            bundleIdentifiers: ["com.trendyol.go", "com.a.notes", "com.b.notes", "com.starbucks.tr"],
            names: ["com.trendyol.go": "Trendyol Go: Yemek & Market", "com.a.notes": "Notes", "com.b.notes": "Notes",
                    "com.starbucks.tr": "Starbucks Türkiye"]
        )
        #expect(catalog.match(appName: "Trendyol Go") == "com.trendyol.go")   // name before the separator
        #expect(catalog.match(appName: "trendyol go") == "com.trendyol.go")   // normalized
        #expect(catalog.match(appName: "Notes") == nil)                       // two apps: never a guess
        #expect(catalog.match(appName: "Starbucks") == nil)                   // no prefix guessing
        #expect(catalog.match(appName: "Starbucks Turkiye") == "com.starbucks.tr") // diacritics fold
        #expect(catalog.unnamed.isEmpty)
    }

    @Test func catalogResolvesWithoutCorrelatingNotifications() async {
        let fetcher = FakeFetcher()
        fetcher.responses = ["bundleId=com.trendyol.go&": lookup("com.trendyol.go", "Trendyol Go: Yemek", art: "ty.jpg"),
                             "ty.jpg": png]
        let service = make(fetcher, catalog: ["com.trendyol.go"])
        await service.prewarm(bundleIdentifiers: service.catalog.unnamed)   // names the catalog
        let outcome = await service.resolveOfficial(appName: "Trendyol Go", title: nil, body: nil, capturedAt: Date())
        #expect(outcome.artwork?.source == .mirroredLocalCatalog)
        #expect(outcome.artwork?.confidence == .exact)
        #expect(service.mappings.mapping(for: "Trendyol Go")?.source == .mirroredCatalog)
        #expect(!fetcher.requests.contains { $0.absoluteString.contains("search") })
        // Next time synchronously from cache, still labelled iPhone Exact.
        #expect(service.cachedIcon(appName: "Trendyol Go")?.source == .mirroredLocalCatalog)
    }

    // MARK: Storefronts

    @Test func exactLookupFallsBackToTheUSStorefront() async {
        let fetcher = FakeFetcher()
        fetcher.responses = ["bundleId=com.example.usonly&entity=software&country=tr": empty,
                             "bundleId=com.example.usonly&entity=software&country=us": lookup("com.example.usonly", "US Only", art: "us.jpg"),
                             "us.jpg": png]
        let service = make(fetcher)
        service.mappings.record(name: "US Only", bundleIdentifier: "com.example.usonly", confidence: .high, source: .verifiedSearch)
        let artwork = await service.officialIcon(appName: "US Only", title: nil, body: nil, capturedAt: Date())
        #expect(artwork?.bundleIdentifier == "com.example.usonly")
        #expect(fetcher.requests.map(\.absoluteString).contains { $0.contains("country=tr") })
    }

    @Test func alternateStorefrontStillNeedsTheExactBundle() async {
        let fetcher = FakeFetcher()
        // The US store answers with a different app: never accepted.
        fetcher.responses = ["bundleId=com.example.x&entity=software&country=tr": empty,
                             "bundleId=com.example.x&entity=software&country=us": lookup("com.other.app", "Other", art: "o.jpg")]
        let service = make(fetcher)
        service.mappings.record(name: "X App", bundleIdentifier: "com.example.x", confidence: .high, source: .verifiedSearch)
        let outcome = await service.resolveOfficial(appName: "X App", title: nil, body: nil, capturedAt: Date())
        #expect(outcome.artwork == nil)
    }

    @Test func privateAppIsReportedNotOnAppStore() async {
        let fetcher = FakeFetcher()
        fetcher.responses = ["bundleId=tr.kirmizikutu.alarm": empty, "search": search([])]
        let service = make(fetcher, catalog: ["tr.kirmizikutu.alarm"])
        service.mappings.record(name: "KK Alarm", bundleIdentifier: "tr.kirmizikutu.alarm", confidence: .high, source: .remoteStoreMatch)
        let outcome = await service.resolveOfficial(appName: "KK Alarm", title: nil, body: nil, capturedAt: Date())
        #expect(outcome.failure == .notOnAppStore)
        #expect(service.failure(for: "KK Alarm") == .notOnAppStore)
    }

    // MARK: Names

    @Test func turkishAndTrademarkNamesNormalize() {
        #expect(AppStoreClient.normalizedName("Yemeksepeti™") == AppStoreClient.normalizedName("yemeksepeti"))
        #expect(AppStoreClient.normalizedName("İzmirim Kart") == AppStoreClient.normalizedName("izmirim kart"))
        #expect(AppStoreClient.normalizedName("Akbank Direkt®") == "akbank direkt")
        #expect(AppStoreClient.normalizedName("Kırmızı Kutu") == AppStoreClient.normalizedName("kirmizi kutu"))
    }

    @Test func ambiguousSearchStoresNoMapping() async {
        let fetcher = FakeFetcher()
        fetcher.responses = ["search": search([("com.a.drive", "Drive", "A"), ("com.b.drive", "Drive", "B")])]
        let service = make(fetcher)
        let outcome = await service.resolveOfficial(appName: "Drive", title: nil, body: nil, capturedAt: Date())
        #expect(outcome.failure == .ambiguousAppName)
        #expect(service.mappings.mapping(for: "Drive") == nil)
        // Ambiguous in the user's store: not retried in another store.
        #expect(!fetcher.requests.contains { $0.absoluteString.contains("search") && $0.absoluteString.contains("country=us") })
    }

    // MARK: Mappings

    @Test func mappingsPersistWithProvenance() {
        let store = AppIdentityMappingStore(defaults: defaults, iconDirectory: iconDirectory)
        store.record(name: "Pegasus", bundleIdentifier: "com.pozitron.pegasus", confidence: .high, source: .verifiedSearch)
        let reloaded = AppIdentityMappingStore(defaults: defaults, iconDirectory: iconDirectory)
        let mapping = reloaded.mapping(for: "pegasus")
        #expect(mapping?.bundleIdentifier == "com.pozitron.pegasus")
        #expect(mapping?.source == .verifiedSearch)
        #expect(mapping?.confidence == .high)
    }

    @Test func legacyMappingsMigrate() {
        defaults.set(["whatsapp": "net.whatsapp.WhatsApp"], forKey: AppIdentityMappingStore.legacyKey)
        let store = AppIdentityMappingStore(defaults: defaults, iconDirectory: iconDirectory)
        #expect(store.mapping(for: "WhatsApp")?.source == .legacy)
        #expect(defaults.object(forKey: AppIdentityMappingStore.legacyKey) == nil)
    }

    @Test func conflictsNeedEqualConfidenceAndNeverOverrideTheUser() {
        let store = AppIdentityMappingStore(defaults: defaults, iconDirectory: iconDirectory)
        store.record(name: "Drive", bundleIdentifier: "com.a", confidence: .high, source: .verifiedSearch)
        #expect(!store.record(name: "Drive", bundleIdentifier: "com.b", confidence: .inferred, source: .verifiedSearch))
        #expect(store.record(name: "Drive", bundleIdentifier: "com.c", confidence: .exact, source: .remoteStoreMatch)) // conflict → replaced
        store.setUserMapping(name: "Drive", bundleIdentifier: "com.user")
        #expect(!store.record(name: "Drive", bundleIdentifier: "com.d", confidence: .exact, source: .remoteStoreMatch))
        #expect(store.mapping(for: "Drive")?.bundleIdentifier == "com.user")
    }

    @Test func userVerifiedMappingWins() async {
        let fetcher = FakeFetcher()
        fetcher.responses = ["bundleId=com.google.Drivefs": lookup("com.google.Drivefs", "Google Drive", art: "gd.jpg"), "gd.jpg": png]
        let service = make(fetcher)
        let chosen = AppStoreApp(bundleId: "com.google.Drivefs", trackName: "Google Drive", sellerName: "Google",
                                 artworkUrl60: nil, artworkUrl100: nil, artworkUrl512: "https://is1.mzstatic.com/gd.jpg")
        let artwork = await service.adoptUserChoice(chosen, for: "Drive")
        #expect(artwork?.source == .userVerifiedMapping)
        #expect(service.cachedIcon(appName: "Drive")?.source == .userVerifiedMapping)
        let outcome = await service.resolveOfficial(appName: "Drive", title: nil, body: nil, capturedAt: Date())
        #expect(outcome.artwork?.source == .userVerifiedMapping)
        service.resetUserChoice(for: "Drive")
        #expect(service.mappings.mapping(for: "Drive") == nil)
    }

    @Test func customIconForAppsWithoutPublicArtwork() async throws {
        let service = make(FakeFetcher())
        let image = NSImage(data: png)!
        try service.setCustomIcon(image, for: "KK Alarm")
        #expect(service.customIcon(appName: "KK Alarm") != nil)
        let outcome = await service.resolveOfficial(appName: "KK Alarm", title: nil, body: nil, capturedAt: Date())
        #expect(outcome.artwork?.source == .userCustomIcon)
        // Stored under a hashed name: the app name isn't on disk.
        let files = try FileManager.default.contentsOfDirectory(atPath: iconDirectory.path)
        #expect(files.count == 1 && !files[0].lowercased().contains("alarm"))
        service.resetUserChoice(for: "KK Alarm")
        #expect(service.customIcon(appName: "KK Alarm") == nil)
    }

    // MARK: Prewarm

    @Test func prewarmResolvesObservedAppsGradually() async {
        let fetcher = FakeFetcher()
        fetcher.responses = ["bundleId=net.whatsapp.WhatsApp&": OfficialAppIconServiceTests.whatsAppLookup,
                             "wa512.jpg": png, "term=Unknown": search([])]
        let service = make(fetcher)
        let resolved = await service.prewarmObserved([(name: "WhatsApp", needsArtwork: true),
                                                     (name: "Unknown Thing", needsArtwork: true),
                                                     (name: "Installed", needsArtwork: false)])
        #expect(resolved == 1)
        #expect(service.cachedIcon(appName: "WhatsApp") != nil)
        #expect(!fetcher.requests.contains { $0.absoluteString.contains("Installed") })
        // Nothing sent but names and bundle ids.
        #expect(fetcher.requests.allSatisfy { !$0.absoluteString.contains("body") && !$0.absoluteString.contains("title") })
    }

    // MARK: Ranks

    @Test func realArtworkOutranksEveryFallback() {
        let real: [AppIconSource] = [.installedBundle, .systemBundle, .mirroredLocalMetadata, .mirroredLocalCatalog,
                                     .officialCache, .appStoreLookup, .appStoreSearch]
        for source in real {
            #expect(source.rank > AppIconSource.userVerifiedMapping.rank)
            #expect(source.isOfficialArtwork && !source.isTemporary)
        }
        #expect(AppIconSource.userVerifiedMapping.rank > AppIconSource.userCustomIcon.rank)
        #expect(AppIconSource.userCustomIcon.rank > AppIconSource.knownFallback.rank)
        #expect(AppIconSource.knownFallback.isTemporary && AppIconSource.monogram.isTemporary)
        #expect(!AppIconSource.userCustomIcon.isTemporary)
        #expect(AppIconSource.knownFallback.status == .fallback && AppIconSource.mirroredLocalCatalog.status == .iPhoneExact)
    }

    @Test func fallbackStaysUnresolved() async {
        let fetcher = FakeFetcher()
        fetcher.isOffline = true
        let service = make(fetcher)
        let outcome = await service.resolveOfficial(appName: "WhatsApp", title: nil, body: nil, capturedAt: Date())
        #expect(outcome.artwork == nil)
        #expect(outcome.failure == .networkLookupFailed)
        #expect(service.mappings.mapping(for: "WhatsApp") == nil)
    }
}
