import Foundation
import Testing
@testable import BartuKit

/// Fixtures model the hierarchy shapes Notification Center has used
/// (macOS 13–15: window › group › scroll area › group › AXNotificationCenterBanner…)
/// plus variations the parser must survive. Replace / extend them with real
/// JSON dumps from DEBUG › "Dump Notification Center AX Tree" (see README).
@Suite("Notification Center parser")
struct NotificationParserTests {
    let parser = NotificationParser()
    let bannerFrame = CGRect(x: 1130, y: 40, width: 360, height: 70)

    // MARK: Subrole strategy

    @Test func parsesBannerWithIdentifiedFields() {
        let banner = AX.group(subrole: "AXNotificationCenterBanner", description: "WhatsApp, Ayşe, Neredesin?", frame: bannerFrame, [
            AX.image(),
            AX.text("Ayşe", id: "title"),
            AX.text("Neredesin?", id: "body"),
            AX.button("Close"),
        ])
        let result = parser.parse(AX.app([AX.window([AX.group([banner])])]))

        #expect(result.banners.count == 1)
        let parsed = try! #require(result.banners.first)
        #expect(parsed.appName == "WhatsApp")
        #expect(parsed.title == "Ayşe")
        #expect(parsed.body == "Neredesin?")
        #expect(parsed.subtitle == nil)
        #expect(parsed.strategy == .subrole)
        #expect(!parsed.hasIPhoneEvidence)
    }

    @Test func parsesPositionallyWithoutIdentifiers() {
        let banner = AX.group(subrole: "AXNotificationCenterBanner", description: "Mail, Apple, Your receipt from Apple, Your receipt is ready.", [
            AX.text("Apple"),
            AX.text("Your receipt from Apple"),
            AX.text("Your receipt is ready."),
        ])
        let parsed = try! #require(parser.parse(AX.app([AX.window([banner])])).banners.first)
        #expect(parsed.appName == "Mail")
        #expect(parsed.title == "Apple")
        #expect(parsed.subtitle == "Your receipt from Apple")
        #expect(parsed.body == "Your receipt is ready.")
    }

    @Test func singleTextBecomesBody() {
        let banner = AX.group(subrole: "AXNotificationCenterBanner", description: "Calendar, Standup in 5 minutes", [
            AX.text("Standup in 5 minutes"),
        ])
        let parsed = try! #require(parser.parse(AX.app([AX.window([banner])])).banners.first)
        #expect(parsed.title == nil)
        #expect(parsed.body == "Standup in 5 minutes")
        #expect(parsed.appName == "Calendar")
    }

    @Test func bodyWithCommasDoesNotLeakIntoAppName() {
        let banner = AX.group(subrole: "AXNotificationCenterBanner", description: "Telegram, Kaan, Merhaba, akşam geliyor musun?", [
            AX.text("Kaan"),
            AX.text("Merhaba, akşam geliyor musun?"),
        ])
        let parsed = try! #require(parser.parse(AX.app([AX.window([banner])])).banners.first)
        #expect(parsed.appName == "Telegram")
        #expect(parsed.body == "Merhaba, akşam geliyor musun?")
    }

    @Test func appNameMentionedInBodyIsStillRecognized() {
        let banner = AX.group(subrole: "AXNotificationCenterBanner", description: "Mail, Apple, Check your mail settings", [
            AX.text("Apple"),
            AX.text("Check your mail settings"),
        ])
        let parsed = try! #require(parser.parse(AX.app([AX.window([banner])])).banners.first)
        #expect(parsed.appName == "Mail")
    }

    @Test func unknownAppNameStaysNil() {
        // Description only repeats the texts: nothing to infer, don't invent.
        let banner = AX.group(subrole: "AXNotificationCenterBanner", description: "Ayşe, Neredesin?", [
            AX.text("Ayşe"),
            AX.text("Neredesin?"),
        ])
        let parsed = try! #require(parser.parse(AX.app([AX.window([banner])])).banners.first)
        #expect(parsed.appName == nil)
        #expect(parsed.title == "Ayşe")
    }

    @Test func appNameFromGroupTitleHeader() {
        let banner = AX.group(subrole: "AXNotificationCenterBanner", title: "WhatsApp", [
            AX.text("WhatsApp"),
            AX.text("Ayşe"),
            AX.text("Neredesin?"),
        ])
        let parsed = try! #require(parser.parse(AX.app([AX.window([banner])])).banners.first)
        #expect(parsed.appName == "WhatsApp")
        #expect(parsed.title == "Ayşe")
        #expect(parsed.body == "Neredesin?")
        #expect(parsed.subtitle == nil)
    }

    @Test func buttonsAreNotContent() {
        let banner = AX.group(subrole: "AXNotificationCenterBanner", [
            AX.text("Ayşe"),
            AX.text("Neredesin?"),
            AX.button("Reply"),
            AXNodeSnapshot(role: "AXButton", children: [AX.text("Options")]),
        ])
        let parsed = try! #require(parser.parse(AX.app([AX.window([banner])])).banners.first)
        #expect(parsed.title == "Ayşe")
        #expect(parsed.body == "Neredesin?")
    }

    @Test func stackYieldsEachBannerOnce() {
        let stack = AX.group(subrole: "AXNotificationCenterBannerStack", [
            AX.group(subrole: "AXNotificationCenterBanner", description: "WhatsApp, Ayşe, Neredesin?", [AX.text("Ayşe"), AX.text("Neredesin?")]),
            AX.group(subrole: "AXNotificationCenterBanner", description: "Telegram, Kaan, Selam", [AX.text("Kaan"), AX.text("Selam")]),
        ])
        let result = parser.parse(AX.app([AX.window([stack])]))
        #expect(result.banners.map(\.title) == ["Ayşe", "Kaan"])
        #expect(result.banners.map(\.appName) == ["WhatsApp", "Telegram"])
    }

    @Test func alertSubroleIsAlsoANotification() {
        let alert = AX.group(subrole: "AXNotificationCenterAlert", description: "Reminders, Pay rent", [AX.text("Pay rent")])
        #expect(parser.parse(AX.app([AX.window([alert])])).banners.count == 1)
    }

    @Test func normalizesInvisibleCharactersAndWhitespace() {
        let banner = AX.group(subrole: "AXNotificationCenterBanner", [
            AX.text("\u{2068}Ayşe\u{2069}"),
            AX.text("  Neredesin?\n\n  Hemen gel  "),
        ])
        let parsed = try! #require(parser.parse(AX.app([AX.window([banner])])).banners.first)
        #expect(parsed.title == "Ayşe")
        #expect(parsed.body == "Neredesin?\nHemen gel")
    }

    @Test func missingTextYieldsNothing() {
        let banner = AX.group(subrole: "AXNotificationCenterBanner", [AX.image(), AX.button("Close")])
        #expect(parser.parse(AX.app([AX.window([banner])])).banners.isEmpty)
    }

    @Test func emptyAndMalformedTreesDoNotCrash() {
        #expect(parser.parse(AX.app([])).banners.isEmpty)
        #expect(parser.parse(AX.app([AXNodeSnapshot()])).banners.isEmpty)
        let weird = AXNodeSnapshot(role: nil, subrole: "AXNotificationCenterBanner", children: [AXNodeSnapshot(role: "AXStaticText")])
        #expect(parser.parse(AX.app([AX.window([weird])])).banners.isEmpty)
    }

    // MARK: Origin

    @Test func iPhoneEvidenceFromBadge() {
        let banner = AX.group(subrole: "AXNotificationCenterBanner", description: "Instagram, studio.mira, gönderini beğendi.", [
            AX.image(description: "iPhone"),
            AX.text("studio.mira"),
            AX.text("gönderini beğendi."),
        ])
        let parsed = try! #require(parser.parse(AX.app([AX.window([banner])])).banners.first)
        #expect(parsed.hasIPhoneEvidence)
        #expect(parsed.appName == "Instagram")
    }

    @Test func iPhoneInMessageTextIsNotEvidence() {
        let banner = AX.group(subrole: "AXNotificationCenterBanner", description: "Messages, Deniz, iPhone'umu buldum", [
            AX.text("Deniz"),
            AX.text("iPhone'umu buldum"),
        ])
        let parsed = try! #require(parser.parse(AX.app([AX.window([banner])])).banners.first)
        #expect(!parsed.hasIPhoneEvidence)
        #expect(parsed.appName == "Messages")
    }

    // MARK: Panel (history) detection

    @Test func historyListSubroleMeansPanel() {
        let window = AX.window(frame: CGRect(x: 0, y: 0, width: 1512, height: 982), [
            AX.group(subrole: "AXNotificationListItems", [
                AX.group(subrole: "AXNotificationCenterBanner", [AX.text("Ayşe"), AX.text("Eski mesaj")]),
            ]),
        ])
        let result = parser.parse(AX.app([window]))
        #expect(result.banners.isEmpty)
        #expect(result.history.count == 1)
        #expect(result.isNotificationCenterPanelOpen)
    }

    @Test func widgetsDoNotMakeAWindowAPanel() {
        // macOS 27's banner window contains an empty "widgets-overlay-view".
        let window = AX.window(frame: CGRect(x: 0, y: 0, width: 1512, height: 982), [
            AX.group(subrole: "AXNotificationCenterBanner", [AX.text("Ayşe"), AX.text("Neredesin?")]),
            AX.group(identifier: "widgets-overlay-view"),
        ])
        let result = parser.parse(AX.app([window]))
        #expect(result.banners.count == 1)
        #expect(result.history.isEmpty)
    }

    @Test func fullScreenWindowWithSeveralBannersIsNotHistory() {
        // On macOS 27 every banner lives in one full-screen window, so a
        // stack of banners must not look like the history panel.
        let items = (1...4).map { index in
            AX.group(subrole: "AXNotificationCenterBanner", [AX.text("Sender \(index)"), AX.text("Message \(index)")])
        }
        let window = AX.window(frame: CGRect(x: 0, y: 0, width: 1512, height: 982), items)
        let result = parser.parse(AX.app([window]))
        #expect(result.banners.count == 4)
        #expect(result.history.isEmpty)
    }

    // MARK: Structural fallback

    @Test func structuralFallbackWhenSubrolesAreRenamed() {
        let banner = AX.group(frame: bannerFrame, [
            AX.image(),
            AX.group(frame: CGRect(x: 1180, y: 50, width: 280, height: 40), [
                AX.text("Ayşe"),
                AX.text("Neredesin?"),
            ]),
        ])
        let result = parser.parse(AX.app([AX.window([AX.group(frame: bannerFrame, [banner])])]))
        let parsed = try! #require(result.banners.first)
        #expect(result.banners.count == 1)
        #expect(parsed.strategy == .structure)
        #expect(parsed.title == "Ayşe")
        #expect(parsed.body == "Neredesin?")
    }

    @Test func structuralFallbackSplitsLists() {
        let list = AX.group(frame: CGRect(x: 1130, y: 40, width: 360, height: 160), [
            AX.group(frame: CGRect(x: 1130, y: 40, width: 360, height: 70), [AX.text("Ayşe"), AX.text("Neredesin?")]),
            AX.group(frame: CGRect(x: 1130, y: 120, width: 360, height: 70), [AX.text("Kaan"), AX.text("Selam")]),
        ])
        let result = parser.parse(AX.app([AX.window([list])]))
        #expect(result.banners.map(\.title) == ["Ayşe", "Kaan"])
    }

    // MARK: Fixtures round-trip

    @Test func snapshotJSONRoundTrips() throws {
        let snapshot = AX.app([AX.window([AX.group(subrole: "AXNotificationCenterBanner", [AX.text("Ayşe", id: "title")])])])
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(AXApplicationSnapshot.self, from: encoder.encode(snapshot))
        #expect(decoded == snapshot)
    }

    // MARK: Banner closer (experimental suppression)

    @Test func recognizesLocalizedCloseActions() {
        #expect(AccessibilityBannerCloser.isCloseAction("Name:Close\nTarget:0x0\nSelector:(null)"))
        #expect(AccessibilityBannerCloser.isCloseAction("Name:Kapat\nTarget:0x0\nSelector:(null)"))
        #expect(!AccessibilityBannerCloser.isCloseAction("Name:Show Details\nTarget:0x0\nSelector:(null)"))
        #expect(!AccessibilityBannerCloser.isCloseAction("AXPress"))
    }
}
