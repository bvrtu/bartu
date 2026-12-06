import Foundation

/// Canned notifications used by the simulator ("Show Test Notification") and tests.
struct NotificationFixture: Sendable, Equatable {
    let appName: String
    let bundleIdentifier: String?
    let title: String?
    let subtitle: String?
    let body: String?
    let origin: NotificationOrigin
    /// Pre-merged count (as if several messages were coalesced).
    var count: Int = 1

    /// Mirrors the real captures on the development Mac: WhatsApp exists only
    /// on the iPhone, so there is no Mac bundle identifier.
    static let whatsApp = NotificationFixture(
        appName: "WhatsApp", bundleIdentifier: nil,
        title: "Berrak", subtitle: nil, body: "Yanlış anladıysan özür dileriiim",
        origin: .iPhoneMirroring, count: 2
    )
    static let telegram = NotificationFixture(
        appName: "Telegram", bundleIdentifier: nil,
        title: "Berk", subtitle: nil, body: "Akşam geliyor musun?", origin: .unknown
    )
    static let mail = NotificationFixture(
        appName: "Mail", bundleIdentifier: "com.apple.mail",
        title: "Apple", subtitle: "Your receipt is ready.",
        body: "Thanks for your purchase. Your receipt is attached.", origin: .macApplication
    )
    static let genericFallback = NotificationFixture(
        appName: "Unknown Example App", bundleIdentifier: nil,
        title: "Test Notification", subtitle: nil, body: "This tests the fallback source identity.",
        origin: .unknown
    )
    static let messagesLong = NotificationFixture(
        appName: "Messages", bundleIdentifier: "com.apple.MobileSMS",
        title: "Deniz Yılmaz",
        subtitle: nil,
        body: "Toplantı yarın 10:30'a alındı, sunumun son halini de akşam gönderirsen harika olur. Bir de kahveleri unutma!",
        origin: .unknown
    )
    static let instagramFromIPhone = NotificationFixture(
        appName: "Instagram", bundleIdentifier: nil,
        title: "zeynep.k", subtitle: nil, body: "gönderini beğendi.", origin: .iPhoneMirroring
    )
    static let longSender = NotificationFixture(
        appName: "WhatsApp", bundleIdentifier: nil,
        title: "Berrak Yılmaz (Üniversite Proje Grubu)", subtitle: nil, body: "Tamam", origin: .iPhoneMirroring
    )
    static let shortPeek = NotificationFixture(
        appName: "WhatsApp", bundleIdentifier: nil,
        title: "Berrak", subtitle: nil, body: "Sacımı kurutuyordum", origin: .iPhoneMirroring
    )
    static let calendarNoTitle = NotificationFixture(
        appName: "Calendar", bundleIdentifier: "com.apple.iCal",
        title: nil, subtitle: nil, body: "Standup in 5 minutes", origin: .macApplication
    )

    static let instagramLong = NotificationFixture(
        appName: "Instagram", bundleIdentifier: nil,
        title: "zeynep.k", subtitle: nil,
        body: "hikayende senden bahsetti: \"bu hafta sonu kampa gidiyoruz, sen de gelsene, yer var!\"",
        origin: .iPhoneMirroring
    )
    static let grouped = NotificationFixture(
        appName: "WhatsApp", bundleIdentifier: nil,
        title: "Berk", subtitle: nil, body: "Tamam, 8'de oradayım", origin: .iPhoneMirroring, count: 4
    )

    /// Order used by "Show Test Notification".
    static let rotation: [NotificationFixture] = [
        .whatsApp, .telegram, .mail, .genericFallback, .messagesLong, .instagramFromIPhone, .calendarNoTitle,
    ]
}
