import Testing
@testable import BartuKit

@Suite("Source app identity")
struct AppIdentityTests {
    private func resolve(
        _ name: String?, bundle: String? = nil,
        installed: Set<String> = [], names: [String: String] = [:]
    ) -> AppIdentityResolution {
        AppIdentityResolution.resolve(
            appName: name,
            bundleIdentifier: bundle,
            isInstalled: { installed.contains($0) },
            bundleIdentifierForName: { names[ApplicationIndex.normalize($0)] }
        )
    }

    // MARK: Known identities

    @Test func matchesByNameIgnoringCaseAndDiacritics() {
        #expect(KnownAppIdentity.match(appName: "WhatsApp", bundleIdentifier: nil) == .whatsApp)
        #expect(KnownAppIdentity.match(appName: "whatsapp", bundleIdentifier: nil) == .whatsApp)
        #expect(KnownAppIdentity.match(appName: " WHATSAPP ", bundleIdentifier: nil) == .whatsApp)
        #expect(KnownAppIdentity.match(appName: "Instagram", bundleIdentifier: nil) == .instagram)
        #expect(KnownAppIdentity.match(appName: "Unknown Example App", bundleIdentifier: nil) == nil)
    }

    @Test func matchesByBundleIdentifierFirst() {
        #expect(KnownAppIdentity.match(appName: "Something", bundleIdentifier: "ph.telegra.Telegraph") == .telegram)
        #expect(KnownAppIdentity.match(appName: nil, bundleIdentifier: "net.whatsapp.WhatsAppSMB") == .whatsAppBusiness)
    }

    @Test func businessAppIsNotConfusedWithWhatsApp() {
        #expect(KnownAppIdentity.match(appName: "WhatsApp Business", bundleIdentifier: nil) == .whatsAppBusiness)
    }

    @Test func mailAppsUseSenderAndSubject() {
        #expect(KnownAppIdentity.isMailApp(appName: "Mail", bundleIdentifier: "com.apple.mail"))
        #expect(KnownAppIdentity.isMailApp(appName: "Gmail", bundleIdentifier: nil))
        #expect(!KnownAppIdentity.isMailApp(appName: "WhatsApp", bundleIdentifier: nil))
    }

    @Test func everyKnownIdentityHasArtwork() {
        for identity in KnownAppIdentity.all {
            #expect(!identity.glyphs.isEmpty)
            #expect(identity.colors.count >= 2)
            #expect(!identity.bundleIdentifiers.isEmpty)
        }
    }

    // MARK: Resolution order

    @Test func installedBundleIdentifierWins() {
        #expect(resolve("WhatsApp", bundle: "net.whatsapp.WhatsApp", installed: ["net.whatsapp.WhatsApp"])
            == .installed(bundleIdentifier: "net.whatsapp.WhatsApp"))
    }

    @Test func localizedNameResolvesToInstalledApp() {
        #expect(resolve("Mesajlar", names: ["mesajlar": "com.apple.MobileSMS"])
            == .installed(bundleIdentifier: "com.apple.MobileSMS"))
        #expect(resolve("Betik Düzenleyici", names: ["betik duzenleyici": "com.apple.ScriptEditor2"])
            == .installed(bundleIdentifier: "com.apple.ScriptEditor2"))
    }

    @Test func knownIdentityPrefersAnInstalledCopy() {
        // Notification says "WhatsApp" (iPhone), but the Mac app is installed.
        #expect(resolve("WhatsApp", installed: ["net.whatsapp.WhatsApp"])
            == .installed(bundleIdentifier: "net.whatsapp.WhatsApp"))
    }

    @Test func iPhoneOnlyWhatsAppGetsItsIdentityNotAMonogram() {
        // The real case on the development Mac: mirrored from the iPhone,
        // no bundle identifier, WhatsApp not installed.
        #expect(resolve("WhatsApp") == .known(.whatsApp))
        #expect(resolve("Instagram") == .known(.instagram))
    }

    @Test func unknownAppFallsBackToMonogram() {
        #expect(resolve("Unknown Example App") == .monogram)
        #expect(resolve(nil) == .monogram)
        #expect(resolve("") == .monogram)
    }

    @Test func uninstalledBundleIdentifierFallsThroughToName() {
        #expect(resolve("Telegram", bundle: "ru.keepcoder.Telegram") == .known(.telegram))
    }

    // MARK: Display model

    @Test func mailShowsSenderAndSubject() {
        let mail = makeNotification(app: "Mail", bundle: "com.apple.mail", title: "Apple", subtitle: "Your receipt is ready.", body: "Thanks for your purchase.")
        let model = NotificationDisplayModel(notification: mail)
        #expect(model.style == .mail)
        #expect(model.primary == "Apple")
        #expect(model.body == "Your receipt is ready.")
        #expect(model.secondary == nil)
    }

    @Test func messagingShowsSenderAndMessage() {
        let model = NotificationDisplayModel(notification: makeNotification(title: "Berrak", body: "Yanlış anladıysan özür dileriiim", origin: .iPhoneMirroring))
        #expect(model.style == .standard)
        #expect(model.primary == "Berrak")
        #expect(model.caption == "WhatsApp")
        #expect(model.showsIPhoneGlyph)
    }
}
