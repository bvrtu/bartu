import AppKit
import Testing
@testable import BartuKit

@Suite("Notch geometry")
struct NotchGeometryTests {
    // 14" MacBook Pro at the default scaled resolution (values observed on device).
    let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)

    @Test func computesNotchBetweenAuxiliaryAreas() throws {
        let rect = try #require(NotchGeometryResolver.notchRect(
            screenFrame: screen, safeAreaTop: 32, auxiliaryLeftWidth: 663.5, auxiliaryRightWidth: 663.5
        ))
        #expect(rect == CGRect(x: 663.5, y: 950, width: 185, height: 32))
        #expect(rect.midX == screen.midX)
    }

    @Test func respectsScreenOrigin() throws {
        // Notched display to the right of another display.
        let offset = screen.offsetBy(dx: 1920, dy: -100)
        let rect = try #require(NotchGeometryResolver.notchRect(
            screenFrame: offset, safeAreaTop: 32, auxiliaryLeftWidth: 663.5, auxiliaryRightWidth: 663.5
        ))
        #expect(rect.minX == 1920 + 663.5)
        #expect(rect.maxY == offset.maxY)
    }

    @Test func noNotchWithoutSafeAreaOrAuxiliaryAreas() {
        #expect(NotchGeometryResolver.notchRect(screenFrame: screen, safeAreaTop: 0, auxiliaryLeftWidth: 663, auxiliaryRightWidth: 663) == nil)
        #expect(NotchGeometryResolver.notchRect(screenFrame: screen, safeAreaTop: 32, auxiliaryLeftWidth: nil, auxiliaryRightWidth: 663) == nil)
    }

    @Test func rejectsImplausibleNotch() {
        #expect(NotchGeometryResolver.notchRect(screenFrame: screen, safeAreaTop: 32, auxiliaryLeftWidth: 10, auxiliaryRightWidth: 10) == nil)
        #expect(NotchGeometryResolver.notchRect(screenFrame: screen, safeAreaTop: 32, auxiliaryLeftWidth: 800, auxiliaryRightWidth: 800) == nil)
    }

    @Test func islandFrameHangsFromTopCentered() {
        let geometry = NotchGeometry.fixture()
        let frame = geometry.islandFrame(size: CGSize(width: 400, height: 100))
        #expect(frame.midX == geometry.centerX)
        #expect(frame.maxY == geometry.topY)
    }

    @Test func pixelAlignment() {
        let geometry = NotchGeometry.fixture()
        #expect(geometry.pixelAligned(10.3) == 10.5)
        #expect(geometry.pixelAligned(10.2) == 10.0)
    }
}

@Suite("Island layout — notification peek vs expanded")
struct IslandLayoutTests {
    let geometry = NotchGeometry.fixture()

    private func layout(
        _ notification: CapturedNotification,
        width: IslandWidthPreference = .automatic,
        mode: IslandPresentationMode = .notificationPeek
    ) -> IslandLayout {
        IslandLayoutCalculator.layout(
            for: NotificationDisplayModel(notification: notification), geometry: geometry, widthPreference: width, mode: mode
        )
    }

    let longBody = String(repeating: "Toplantı yarın 10:30'a alındı, sunumu gönder. ", count: 6)

    @Test func collapsedMatchesPhysicalNotch() {
        #expect(layout(makeNotification()).collapsedSize == geometry.notchRect.size)
    }

    @Test func oneLinePeekIsCompact() {
        // "Berrak / Sacımı kurutuyordum / 📱 WhatsApp"
        let result = layout(makeNotification(title: "Berrak", body: "Sacımı kurutuyordum", origin: .iPhoneMirroring))
        #expect(result.mode == .notificationPeek)
        #expect(result.bodyLineLimit == 1)
        #expect((290...335).contains(result.bodyWidth))
        #expect((60...72).contains(result.heightBelowNotch))
    }

    @Test func shortContentUsesOnlyTheSpaceItNeeds() {
        let short = layout(makeNotification(title: "Ali", body: "ok"))
        let longer = layout(makeNotification(title: "Berrak Yılmaz", body: "Sacımı kurutuyordum şimdi geliyorum"))
        #expect(short.bodyWidth < longer.bodyWidth)
        #expect(short.bodyWidth >= IslandMetrics.notificationPeek.minWidth)
    }

    @Test func twoLinePeekStaysWithinTargets() {
        let result = layout(makeNotification(body: longBody))
        #expect(result.bodyLineLimit == 2)
        #expect((325...390).contains(result.bodyWidth))
        #expect((76...90).contains(result.heightBelowNotch))
    }

    @Test func longSenderWithShortMessageTruncatesInsteadOfWidening() {
        let result = layout(makeNotification(title: "Berrak Yılmaz (Üniversite Proje Grubu)", body: "Tamam", origin: .iPhoneMirroring))
        #expect(result.bodyWidth <= IslandMetrics.notificationPeek.oneLineMaxWidth)
        #expect(result.bodyLineLimit == 1)
    }

    @Test func peekNeverExceedsHardCeiling() {
        let huge = makeNotification(app: "An Application With A Very Long Name", title: String(repeating: "Sender ", count: 20), body: longBody)
        #expect(layout(huge).bodyWidth <= IslandMetrics.notificationPeek.hardMaxWidth)
    }

    @Test func peekHidesSubtitleExpandedShowsIt() {
        let notification = makeNotification(app: "Slack", bundle: "com.tinyspeck.slackmacgap", title: "#general", subtitle: "Deniz", body: longBody)
        let peek = layout(notification)
        let expanded = layout(notification, mode: .expanded)
        #expect(!peek.showsSecondary)
        #expect(expanded.showsSecondary)
        #expect(expanded.bodyLineLimit > peek.bodyLineLimit)
        #expect(expanded.expandedSize.height > peek.expandedSize.height)
        #expect(expanded.bodyWidth > peek.bodyWidth)
    }

    @Test func mailPeekShowsSubject() {
        let mail = makeNotification(app: "Mail", bundle: "com.apple.mail", title: "Apple", subtitle: "Your receipt is ready.", body: "Thanks")
        let display = NotificationDisplayModel(notification: mail)
        #expect(display.body == "Your receipt is ready.")
        #expect(layout(mail).bodyLineLimit == 1)
    }

    @Test func widthPreferences() {
        let compact = layout(makeNotification(body: longBody), width: .compact)
        let automatic = layout(makeNotification(body: longBody))
        let wide = layout(makeNotification(), width: .wide)
        #expect(compact.bodyWidth <= automatic.bodyWidth)
        #expect(wide.bodyWidth == IslandMetrics.notificationPeek.hardMaxWidth)
    }

    @Test func neverNarrowerThanTheNotchPlusMargins() {
        let wideNotch = NotchGeometry(
            kind: .physical, screenFrame: geometry.screenFrame, visibleFrame: geometry.visibleFrame,
            notchRect: CGRect(x: 606, y: 950, width: 300, height: 32), backingScaleFactor: 2, displayID: 1
        )
        let result = IslandLayoutCalculator.layout(
            for: NotificationDisplayModel(notification: makeNotification(title: "A", body: "b")),
            geometry: wideNotch, widthPreference: .automatic
        )
        #expect(result.bodyWidth >= 300 + IslandMetrics.notificationPeek.minimumSideExtension * 2)
    }

    @Test func panelFitsEveryModeAndContent() {
        let panel = IslandLayoutCalculator.panelSize(for: geometry)
        for mode in [IslandPresentationMode.notificationPeek, .expanded] {
            for width in IslandWidthPreference.allCases {
                let result = layout(makeNotification(subtitle: "Subject", body: String(repeating: "word ", count: 120)), width: width, mode: mode)
                #expect(result.expandedSize.width <= panel.width)
                #expect(result.expandedSize.height <= panel.height)
            }
        }
    }

    @Test func simulatedIslandFadesWhenCollapsed() {
        let simulated = NotchGeometry(
            kind: .simulated, screenFrame: geometry.screenFrame, visibleFrame: geometry.visibleFrame,
            notchRect: CGRect(x: 666, y: 958, width: 180, height: 24), backingScaleFactor: 2, displayID: nil
        )
        let result = IslandLayoutCalculator.layout(
            for: NotificationDisplayModel(notification: makeNotification()), geometry: simulated, widthPreference: .automatic
        )
        #expect(result.fadesWhenCollapsed)
        #expect(!layout(makeNotification()).fadesWhenCollapsed)
    }
}

@Suite("Display model")
struct NotificationDisplayModelTests {
    @Test func senderAndMessage() {
        let model = NotificationDisplayModel(notification: makeNotification())
        #expect(model.primary == "Ayşe")
        #expect(model.caption == "WhatsApp")
        #expect(model.body == "Neredesin?")
        #expect(model.bodyLineLimit == 2)
    }

    @Test func missingTitleFallsBackToAppName() {
        let model = NotificationDisplayModel(notification: makeNotification(app: "Calendar", title: nil, body: "Standup"))
        #expect(model.primary == "Calendar")
        #expect(model.caption == nil)
    }

    @Test func badgeAndIPhoneGlyph() {
        var notification = makeNotification(origin: .iPhoneMirroring)
        notification.coalescedCount = 3
        let model = NotificationDisplayModel(notification: notification)
        #expect(model.badgeCount == 3)
        #expect(model.showsIPhoneGlyph)
    }
}

@Suite("Text normalization")
struct NotificationTextNormalizerTests {
    @Test func cleansText() {
        #expect(NotificationTextNormalizer.clean("  a   b\t c ") == "a b c")
        #expect(NotificationTextNormalizer.clean("\u{200E}\u{2068}Ayşe\u{2069}") == "Ayşe")
        #expect(NotificationTextNormalizer.clean("line1\r\n\r\nline2") == "line1\nline2")
        #expect(NotificationTextNormalizer.clean("   ") == nil)
        #expect(NotificationTextNormalizer.clean(nil) == nil)
    }

    @Test func composesUnicode() {
        // "ş" as s + combining cedilla → precomposed U+015F.
        #expect(NotificationTextNormalizer.clean("Ay\u{0073}\u{0327}e") == "Ay\u{015F}e")
    }
}

extension NotchGeometry {
    static func fixture() -> NotchGeometry {
        NotchGeometry(
            kind: .physical,
            screenFrame: CGRect(x: 0, y: 0, width: 1512, height: 982),
            visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 944),
            notchRect: CGRect(x: 663.5, y: 950, width: 185, height: 32),
            backingScaleFactor: 2,
            displayID: 1
        )
    }
}
