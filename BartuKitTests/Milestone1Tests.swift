import AppKit
import Foundation
import Testing
@testable import BartuKit

// MARK: - Banner labels (interruption levels)

@Suite("Banner label catalog")
struct BannerLabelCatalogTests {
    @Test func systemCatalogKnowsTurkishAndEnglishLabels() {
        let catalog = BannerLabelCatalog.system
        #expect(catalog.isLabel("ZAMANA DUYARLI"))
        #expect(catalog.isLabel("Time Sensitive"))
        #expect(catalog.isLabel("TIME SENSITIVE"))
        #expect(!catalog.isLabel("WhatsApp"))
        #expect(!catalog.isLabel("Zaman"))
    }

    @Test func placeholderLabels() {
        let catalog = BannerLabelCatalog(values: ["%@ CRITICAL", "%@ KRİTİK"])
        #expect(catalog.isLabel("Health CRITICAL"))
        #expect(catalog.isLabel("Sağlık KRİTİK"))
        #expect(!catalog.isLabel("CRITICAL"))   // placeholder must be filled
        #expect(!catalog.isLabel("Critical Role"))
    }

    @Test func labelIsNeverTheAppName() {
        // Shape seen on this Mac: a time-sensitive mirrored banner whose
        // description starts with the localized label.
        let banner = AX.group(
            subrole: "AXNotificationCenterBanner",
            description: "ZAMANA DUYARLI, Trendyol Go, Siparişin yolda, Kurye 5 dk içinde kapında",
            [AX.text("Siparişin yolda", id: "title"), AX.text("Kurye 5 dk içinde kapında", id: "body")]
        )
        let parsed = NotificationParser().parse(AX.app([AX.window([banner])])).banners.first
        #expect(parsed?.appName == "Trendyol Go")
        #expect(parsed?.title == "Siparişin yolda")
    }

    @Test func labelTextNodeIsNotContent() {
        let banner = AX.group(subrole: "AXNotificationCenterBanner", description: "WhatsApp, Berrak, Selam", [
            AX.text("TIME SENSITIVE"), AX.text("Berrak"), AX.text("Selam"),
        ])
        let parsed = NotificationParser().parse(AX.app([AX.window([banner])])).banners.first
        #expect(parsed?.title == "Berrak")
        #expect(parsed?.body == "Selam")
    }
}

// MARK: - Identity & icon priority

@Suite("Identity confidence")
struct IdentityConfidenceTests {
    private func plan(_ name: String?, bundle: String? = nil, installed: Set<String> = [],
                      names: [String: String] = [:], system: [String: String] = [:]) -> AppIdentityResolution {
        AppIdentityResolution.resolve(
            appName: name, bundleIdentifier: bundle,
            isInstalled: { installed.contains($0) },
            bundleIdentifierForName: { names[ApplicationIndex.normalize($0)] },
            systemBundleForName: { system[ApplicationIndex.normalize($0)] }
        )
    }

    @Test func exactBundleIsExact() {
        let result = plan("FaceTime", bundle: "com.apple.FaceTime", installed: ["com.apple.FaceTime"])
        #expect(result == .installed(bundleIdentifier: "com.apple.FaceTime"))
        #expect(result.confidence(requestedBundleIdentifier: "com.apple.FaceTime") == .exact)
    }

    @Test func nameMatchIsHigh() {
        let result = plan("Mesajlar", names: ["mesajlar": "com.apple.MobileSMS"])
        #expect(result.confidence(requestedBundleIdentifier: nil) == .high)
    }

    @Test func systemBundleBeatsKnownAndMonogram() {
        let result = plan("Yazılım Güncelleme", system: ["yazılım guncelleme": "com.apple.SoftwareUpdateNotification"])
        #expect(result == .systemBundle(bundleIdentifier: "com.apple.SoftwareUpdateNotification"))
        #expect(result.confidence(requestedBundleIdentifier: nil) == .high)
    }

    @Test func installedAppBeatsSystemBundleWithSameName() {
        let result = plan("Calendar", names: ["calendar": "com.apple.iCal"], system: ["calendar": "com.apple.iCal.notifications"])
        #expect(result == .installed(bundleIdentifier: "com.apple.iCal"))
    }

    @Test func knownButNotInstalledIsInferred() {
        #expect(plan("WhatsApp").confidence(requestedBundleIdentifier: nil) == .inferred)
        #expect(plan("Some Unknown App").confidence(requestedBundleIdentifier: nil) == .unknown)
    }

    @Test func iconSourcePriority() {
        let order: [AppIconSource] = [.installedBundle, .officialCache, .knownFallback, .monogram]
        #expect(order.map(\.rank) == order.map(\.rank).sorted(by: >))
        #expect(AppIconSource.systemBundle.isOfficialArtwork)
        #expect(AppIconSource.appStoreSearch.isOfficialArtwork)
        #expect(!AppIconSource.knownFallback.isOfficialArtwork)
    }

    @Test func notificationCarriesIdentity() {
        var notification = makeNotification(app: "Instagram", bundle: nil, origin: .iPhoneMirroring)
        notification = notification.withIcon(NSImage(), source: .appStoreLookup, remoteBundleIdentifier: "com.burbn.instagram", confidence: .high)
        let identity = notification.sourceIdentity
        #expect(identity.iosBundleIdentifier == "com.burbn.instagram")
        #expect(identity.macBundleIdentifier == nil)
        #expect(identity.origin == .iPhoneMirroring)
        #expect(identity.confidence == .high)
    }
}

// MARK: - System notification bundles (real bundles on this Mac)

@MainActor
@Suite("System notification bundles")
struct SystemNotificationBundleTests {
    @Test func iconReferenceParsing() {
        let application: [String: Any] = ["UNUserNotificationCenter": ["UNNotificationIcons": ["UNNotificationIconApplicationIdentifier": "com.apple.AppStore"]]]
        let asset: [String: Any] = ["UNUserNotificationCenter": ["UNNotificationIcons": ["UNNotificationIconDefault": "LowBattery"]]]
        #expect(SystemNotificationBundleIndex.iconReference(application) == .application("com.apple.AppStore"))
        #expect(SystemNotificationBundleIndex.iconReference(asset) == .asset("LowBattery"))
        #expect(SystemNotificationBundleIndex.iconReference([:]) == .none)
    }

    @Test func identifierNamesAreNotHumanNames() {
        #expect(!SystemNotificationBundleIndex.isHumanName("com.apple.battery-monitor", identifier: "com.apple.battery-monitor"))
        #expect(SystemNotificationBundleIndex.isHumanName("Low Battery", identifier: "com.apple.controlcenter.notifications.low-battery"))
    }

    @Test func realSystemBundlesResolveToRealArtwork() throws {
        let index = SystemNotificationBundleIndex.build(preferredLanguages: ["en"])
        try #require(!index.isEmpty, "no system notification bundles on this Mac")
        let lowBattery = try #require(index[ApplicationIndex.normalize("Low Battery")])
        #expect(lowBattery.icon == .asset("LowBattery"))
        #expect(SystemNotificationBundleIndex.icon(for: lowBattery) != nil)
    }

    @Test func turkishSystemNamesAreIndexed() {
        let index = SystemNotificationBundleIndex.build(preferredLanguages: ["tr-TR"])
        // Seen on this Mac: "Oturum Açma Öğeleri" (Login Items).
        #expect(index[ApplicationIndex.normalize("Oturum Açma Öğeleri")]?.bundleIdentifier == "com.apple.BTMNotificationAgent")
    }
}

// MARK: - App Store search verdicts

@Suite("App Store search verification")
struct AppStoreSearchVerdictTests {
    private func app(_ bundle: String, _ name: String) -> AppStoreApp {
        AppStoreApp(bundleId: bundle, trackName: name, sellerName: nil, artworkUrl60: nil, artworkUrl100: nil, artworkUrl512: nil)
    }

    @Test func topResultWithSeparatorIsAccepted() {
        let results = [app("com.google.ios.youtube", "YouTube: Watch, Listen, Stream"), app("com.google.ios.youtubekids", "YouTube Kids")]
        #expect(AppStoreClient.verifySearch(results, appName: "YouTube") == .accepted(results[0]))
        let trendyol = [app("com.trendyol.go", "Trendyol Go: Yemek & Market"), app("com.trendyol.app", "Trendyol - Online Alışveriş")]
        #expect(AppStoreClient.verifySearch(trendyol, appName: "Trendyol Go") == .accepted(trendyol[0]))
    }

    @Test func prefixMatchBelowTheTopIsNotEnough() {
        let results = [app("com.google.Drive", "Google Drive"), app("com.example.drive", "Drive - Car Tracker")]
        #expect(AppStoreClient.verifySearch(results, appName: "Drive") == .ambiguous)
    }

    @Test func nothingSimilarIsNoMatch() {
        #expect(AppStoreClient.verifySearch([app("a", "Maps Pro")], appName: "Drive") == .noMatch)
        #expect(AppStoreClient.verifySearch([], appName: "Drive") == .noMatch)
    }

    /// Real results from the TR storefront for apps mirrored to this Mac.
    @Test func brandCorroboratedByDeveloperIsAccepted() {
        func seller(_ bundle: String, _ name: String, _ seller: String) -> AppStoreApp {
            AppStoreApp(bundleId: bundle, trackName: name, sellerName: seller, artworkUrl60: nil, artworkUrl100: nil, artworkUrl512: nil)
        }
        let starbucks = [seller("com.starbucks.tr", "Starbucks Türkiye", "Starbucks Coffee Company"),
                         seller("com.trendyol.go", "Trendyol Go: Food & Groceries", "TYG TURKEY")]
        #expect(AppStoreClient.verifySearch(starbucks, appName: "Starbucks") == .accepted(starbucks[0]))
        let mackolik = [seller("com.domainname.mackolik", "Mackolik Live Score | M Scores", "Mackolik Internet Hizmetleri Ticaret Anonim Sirketi"),
                        seller("com.doganonline.Nesine", "Nesine – İddaa & At Yarışı", "Dogan")]
        #expect(AppStoreClient.verifySearch(mackolik, appName: "Mackolik") == .accepted(mackolik[0]))
        // Same shape, but the developer is someone else: rejected.
        let impostor = [seller("com.example.coffee", "Starbucks Menu Guide", "Coffee Tools Ltd")]
        #expect(AppStoreClient.verifySearch(impostor, appName: "Starbucks") != .accepted(impostor[0]))
    }

    @Test func twoExactNamesAreAmbiguous() {
        #expect(AppStoreClient.verifySearch([app("a.notes", "Notes"), app("b.notes", "Notes")], appName: "Notes") == .ambiguous)
    }

    @Test func exactNameWinsOverTopPrefix() {
        let results = [app("com.x.pro", "Pegasus: Pro Tools"), app("com.pegasus.app", "Pegasus")]
        #expect(AppStoreClient.verifySearch(results, appName: "Pegasus") == .accepted(results[1]))
    }

    @Test func normalizationIgnoresSymbolsAndCase() {
        #expect(AppStoreClient.normalizedName("Binance TR®") == AppStoreClient.normalizedName("binance tr"))
        #expect(AppStoreClient.normalizedName("İpuçları") == AppStoreClient.normalizedName("ipuclari"))
        #expect(AppStoreClient.namePrefix("Mackolik - Canlı Sonuçlar") == "Mackolik")
    }
}

// MARK: - Coverage report

@MainActor
@Suite("Icon coverage report")
struct IconCoverageRecorderTests {
    @Test func recordsUpgradesAndFailures() {
        let recorder = IconCoverageRecorder()
        let whatsApp = makeNotification(app: "WhatsApp", bundle: nil, origin: .iPhoneMirroring)
            .withIcon(NSImage(), source: .knownFallback, remoteBundleIdentifier: nil)
        let unknown = makeNotification(app: "Drive", bundle: nil, origin: .iPhoneMirroring)
        recorder.record(whatsApp)
        recorder.record(unknown)
        recorder.recordUpgrade(applicationKey: whatsApp.applicationKey, source: .appStoreLookup,
                               iosBundleIdentifier: "net.whatsapp.WhatsApp", confidence: .high)
        recorder.recordFailure(applicationKey: unknown.applicationKey, reason: .ambiguousAppName)

        #expect(recorder.officialCount == 1)
        #expect(recorder.entries[whatsApp.applicationKey]?.iosBundleIdentifier == "net.whatsapp.WhatsApp")
        #expect(recorder.entries[unknown.applicationKey]?.failure == .ambiguousAppName)

        let report = recorder.markdownReport()
        #expect(report.contains("**1 / 2**"))
        #expect(report.contains("ambiguousAppName"))
        #expect(!report.contains("Neredesin")) // never content
    }

    @Test func failureNeverOverwritesOfficial() {
        let recorder = IconCoverageRecorder()
        let installed = makeNotification(app: "FaceTime", bundle: "com.apple.FaceTime")
            .withIcon(NSImage(), source: .installedBundle, remoteBundleIdentifier: nil)
        recorder.record(installed)
        recorder.recordFailure(applicationKey: installed.applicationKey, reason: .networkLookupFailed)
        #expect(recorder.entries[installed.applicationKey]?.failure == nil)
    }
}

// MARK: - Presentation modes

@MainActor
@Suite("Presentation modes")
struct PresentationModeTests {
    let scheduler = ManualScheduler()
    let controller: NotchPresentationController

    init() {
        var timing = PresentationTiming(openDelay: 0, settleDuration: 0.5, contentOutDuration: 0.1, collapseDuration: 0.4)
        timing.expandDwell = 0.45
        controller = NotchPresentationController(scheduler: scheduler, animator: ImmediateIslandAnimator(), timing: timing)
        controller.displayDuration = { .five }
    }

    @Test func notificationArrivesAsPeekNotDashboard() {
        #expect(controller.mode == .idle)
        controller.enqueue(makeNotification())
        #expect(controller.mode == .notificationPeek)
        scheduler.advance(by: 1)
        #expect(controller.mode == .notificationPeek)
    }

    @Test func hoverDwellExpandsAndExitReturnsToPeek() {
        controller.enqueue(makeNotification())
        scheduler.advance(by: 1)
        controller.hoverChanged(true)
        scheduler.advance(by: 0.3)
        #expect(controller.mode == .notificationPeek)   // just passing over: no expansion
        scheduler.advance(by: 0.2)
        #expect(controller.mode == .expanded)
        controller.hoverChanged(false)
        #expect(controller.mode == .notificationPeek)
    }

    @Test func quickPassDoesNotExpand() {
        controller.enqueue(makeNotification())
        scheduler.advance(by: 1)
        controller.hoverChanged(true)
        scheduler.advance(by: 0.2)
        controller.hoverChanged(false)
        scheduler.advance(by: 1)
        #expect(controller.mode == .notificationPeek)
    }

    @Test func expansionCanBeDisabled() {
        controller.expandsOnHover = { false }
        controller.enqueue(makeNotification())
        controller.hoverChanged(true)
        scheduler.advance(by: 5)
        #expect(controller.mode == .notificationPeek)
    }

    @Test func expandedStillPausesAndDismissesNormally() {
        controller.enqueue(makeNotification())
        scheduler.advance(by: 2)
        controller.hoverChanged(true)
        scheduler.advance(by: 30)
        #expect(controller.mode == .expanded)
        #expect(controller.phase == .expanded)          // paused while hovering
        controller.hoverChanged(false)                   // 3 s were left
        scheduler.advance(by: 3)
        #expect(controller.phase == .dismissing)
        scheduler.advance(by: 1)
        #expect(controller.phase == .hidden)
        #expect(controller.mode == .idle)
    }

    @Test func nextQueuedNotificationStartsAsPeek() {
        controller.enqueue(makeNotification(bundle: "a", title: "A"))
        controller.enqueue(makeNotification(bundle: "b", title: "B"))
        scheduler.advance(by: 1)
        controller.hoverChanged(true)
        scheduler.advance(by: 1)
        #expect(controller.mode == .expanded)
        controller.dismissCurrent()
        scheduler.advance(by: 0.6)
        #expect(controller.current?.title == "B")
        #expect(controller.mode == .notificationPeek)
    }

    @Test func resetReturnsToIdle() {
        controller.enqueue(makeNotification())
        controller.reset()
        #expect(controller.mode == .idle)
    }
}
