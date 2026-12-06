import Foundation
import Testing
@testable import BartuKit

/// Description shapes Notification Center (macOS 27, tr) produces for
/// iPhone-mirrored banners — from its own format strings
/// ("%@, %@, from iPhone", "%@, %@, stacked, from iPhone", "Summary: %@").
/// Message fragments must never become the app name.
@Suite("Notification identity shapes")
struct NotificationIdentityShapeTests {
    let parser = NotificationParser(configuration: {
        var configuration = NotificationParser.Configuration()
        configuration.bannerLabels = BannerLabelCatalog(values: BannerLabelCatalog.englishDefaultValues + [
            "iPhone’dan", "From iPhone", "şimdi", "now", "%@, %@, yığın", "%@, %@, stacked", "Özet: %@", "Summary: %@",
        ])
        return configuration
    }())

    private func parse(_ description: String, _ texts: [(String, String)]) -> ParsedNotification? {
        let banner = AX.group(subrole: "AXNotificationCenterBanner", description: description,
                              texts.map { AX.text($0.1, id: $0.0) })
        return parser.parse(AX.app([AX.window([AX.group([banner])])])).banners.first
    }

    @Test func stackedMarkerIsNeverTheAppName() {
        // Title text differs from the description (truncated on screen).
        let parsed = parse("Mackolik, 👉 Final mücadelesini, Sadece beIN'de izle, yığın, iPhone’dan",
                           [("title", "Mackolik"), ("body", "👉 Final mücadelesini, Sadece beIN'de…")])
        #expect(parsed?.appName == "Mackolik")
    }

    @Test func appTitledWithItsOwnNameKeepsTheName() {
        // The app titles its notifications with its own name and the body
        // differs from the description: no fragment may win.
        let parsed = parse("Mackolik, 👉 Final mücadelesini, beIN'de, iPhone’dan",
                           [("title", "Mackolik"), ("body", "👉 Final mücadelesini, beIN'de\nhemen izle")])
        #expect(parsed?.appName == "Mackolik")
    }

    @Test func promotionalBodyFragmentIsNotAnAppName() {
        let parsed = parse("Papara, Bu hafta sonu harcamaların, %5 geri, iPhone’dan",
                           [("title", "Papara"), ("body", "Bu hafta sonu harcamaların %5 geri dönüyor")])
        #expect(parsed?.appName == "Papara")
    }

    @Test func summaryIsNotAnAppName() {
        let parsed = parse("Özet: Maç başlıyor, iki yeni gol, iPhone’dan",
                           [("body", "Maç başlıyor, iki yeni gol")])
        #expect(parsed?.appName != "Özet: Maç başlıyor")
        #expect(parsed?.appName != "iki yeni gol")
    }

    @Test func iPhoneSuffixAndNowAreNotAppNames() {
        let parsed = parse("Ayşe, Neredesin?, şimdi, iPhone’dan", [("title", "Ayşe"), ("body", "Neredesin?")])
        #expect(parsed?.appName == nil)
    }

    @Test func plainMirroredBannerStillWorks() {
        let parsed = parse("WhatsApp, Ayşe, Neredesin?, iPhone’dan", [("title", "Ayşe"), ("body", "Neredesin?")])
        #expect(parsed?.appName == "WhatsApp")
    }

    @Test func catalogReadsStackedAndSourceWordsFromFormats() {
        let catalog = BannerLabelCatalog(values: ["%@, %@, yığın", "iPhone’dan", "Özet: %@"])
        #expect(catalog.isLabel("yığın"))
        #expect(catalog.isLabel("iPhone’dan"))
        #expect(catalog.isLabel("Özet: Maç başlıyor"))
        #expect(!catalog.isLabel("Mackolik"))
    }
}

@Suite("Observed application cleanup")
struct ObservedApplicationCleanupTests {
    private func app(_ name: String, bundle: String? = nil) -> ObservedApplication {
        ObservedApplication(key: bundle ?? "name:" + name.lowercased(), displayName: name, bundleIdentifier: bundle, lastSeen: Date())
    }

    @Test func messageFragmentsAreRecognized() {
        for name in ["👉 Final mücadelesini", "👉", "Bu Maçların Yayını SADECE", "Google Chrome (macOS) üzerinde",
                     "Öğretmenler Günü hediyeni seçtin mi? Mobilin", "Ⓜ️ Halı saha maçların yakında", "TIME SENSITIVE"] {
            #expect(app(name).looksLikeMessageFragment, "\(name)")
        }
    }

    @Test func realAppNamesAreKept() {
        for name in ["WhatsApp", "Binance TR", "Trendyol Go", "KK Yönetim", "PS App", "Royal Kingdom", "X", "Martı"] {
            #expect(!app(name).looksLikeMessageFragment, "\(name)")
        }
        #expect(!app("Denetim Bildirimlerini Kapat Şimdi", bundle: "com.apple.MuteControlUserNotifications").looksLikeMessageFragment)
    }
}

@Suite("Microphone notice ignores output taps")
struct PrivacyOutputTapTests {
    @Test func tapAggregatesAreNotMicrophones() {
        #expect(PrivacyMonitor.isOutputTap(name: "Anything", tapCount: 1))
        #expect(PrivacyMonitor.isOutputTap(name: ProductIdentity.displayName + " Visualizer", tapCount: 0))
        #expect(!PrivacyMonitor.isOutputTap(name: "MacBook Pro Microphone", tapCount: 0))
        #expect(!PrivacyMonitor.isOutputTap(name: nil, tapCount: 0))
    }
}

@MainActor
@Suite("Dashboard tints")
struct DashboardTintTests {
    @Test func loadTintEscalates() {
        #expect(StatsTint.load(0.2) == IslandTint.color(.green))
        #expect(StatsTint.load(0.7) == IslandTint.color(.orange))
        #expect(StatsTint.load(0.9) == IslandTint.color(.red))
    }

    @Test func weatherMoodFollowsConditionAndNight() {
        #expect(WeatherMood.tint(.clear, isDay: true) != WeatherMood.tint(.rain, isDay: true))
        #expect(WeatherMood.tint(.clear, isDay: false) == WeatherMood.tint(.rain, isDay: false))
    }

    @Test func statsSeedFillsHistory() {
        let stats = StatsModule(scheduler: ManualScheduler())
        let sample = SystemStatsSample(cpu: 0.5, memory: 0.4, memoryUsed: 1, memoryTotal: 2, networkIn: 1, networkOut: 1,
                                       diskFree: nil, diskTotal: nil, gpu: nil)
        stats.debugSeed(Array(repeating: sample, count: 70))
        #expect(stats.cpuHistory.count == StatsModule.historyLength)
        #expect(stats.latest == sample)
    }
}

@MainActor
@Suite("Updater configuration")
struct UpdaterConfigurationTests {
    @Test func needsHTTPSFeedAndKey() {
        #expect(!AppUpdates.isConfigured(["SUFeedURL": "", "SUPublicEDKey": ""]))
        #expect(!AppUpdates.isConfigured(["SUFeedURL": "http://example.com/appcast.xml", "SUPublicEDKey": "abc"]))
        #expect(!AppUpdates.isConfigured(["SUFeedURL": "https://example.com/appcast.xml", "SUPublicEDKey": " "]))
        #expect(AppUpdates.isConfigured(["SUFeedURL": "https://example.com/appcast.xml", "SUPublicEDKey": "abc"]))
        #expect(!AppUpdates.isConfigured(nil))
    }
}
