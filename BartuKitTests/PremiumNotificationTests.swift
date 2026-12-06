import AppKit
import ApplicationServices
import Foundation
import Testing
@testable import BartuKit

private let banner = AXElementHandle(element: AXUIElementCreateApplication(getpid()))

private func note(body: String? = "hello", actions: [NotificationAction] = []) -> CapturedNotification {
    var notification = CapturedNotification(appName: "Messages", bundleIdentifier: "com.apple.MobileSMS", title: "Alex",
                                            subtitle: nil, body: body, appIcon: nil, source: .macApplication)
    notification.actions = actions
    return notification
}

@Suite("Notification actions")
struct NotificationActionTests {
    @Test func onlyAppActionsAreOffered() {
        let raw = [
            "AXPress", "AXShowMenu",
            "Name:Kapat\nTarget:0x0\nSelector:(null)",
            "Name:Ayrıntıları Göster\nTarget:0x0\nSelector:(null)",
            "Name:\u{200E}Cevapla\nTarget:0x0\nSelector:(null)",
            "Name:Mark as Read\nTarget:0x0\nSelector:(null)",
            "Name:Third\nTarget:0x0\nSelector:(null)",
        ]
        let actions = NotificationActionCatalog.appActions(from: raw, banner: banner)
        #expect(actions.map(\.title) == ["Cevapla", "Mark as Read"]) // system ones never, at most two
        #expect(actions.first?.rawName == raw[4]) // performed by its exact AX name
    }

    @Test func systemTitlesComeFromEveryLocalization() {
        let system = NotificationActionCatalog.systemTitles
        for title in ["Close", "Clear", "Show", "Show Details", "Options", "Kapat"] {
            #expect(system.contains(NotificationActionCatalog.normalize(title)), "\(title)")
        }
    }

    @Test func standardActionsHaveNoTitle() {
        #expect(NotificationActionCatalog.title(fromRaw: "AXPress") == nil)
        #expect(NotificationActionCatalog.title(fromRaw: "Name:Reply\nTarget:0x0") == "Reply")
    }

    @Test func mergingKeepsTheNewestBannersActions() {
        let first = note(actions: [NotificationAction(title: "Old", rawName: "Name:Old", banner: banner)])
        let second = note(actions: [NotificationAction(title: "Reply", rawName: "Name:Reply", banner: banner)])
        #expect(first.merging(second).actions.map(\.title) == ["Reply"])
        #expect(first.merging(note()).actions.isEmpty)
        #expect(first.withIcon(NSImage(), source: .installedBundle, remoteBundleIdentifier: nil).actions.count == 1)
    }

    @Test func redactedDescriptionHasNoActionText() {
        let described = note(actions: [NotificationAction(title: "Secret", rawName: "Name:Secret", banner: banner)]).redactedDescription
        #expect(!described.contains("Secret"))
        #expect(described.contains("actions=1"))
    }
}

@Suite("Notification links")
struct NotificationLinkTests {
    @Test func detectsWebLinksOnly() {
        let links = NotificationLinks.detect(in: ["See https://www.github.com/a/b and mailto:x@y.z", nil, "ftp://files.example.com x.com/y"])
        #expect(links.first == URL(string: "https://www.github.com/a/b"))
        #expect(!links.contains { $0.scheme == "mailto" || $0.scheme == "ftp" })
        #expect(links.count <= 2)
    }

    @Test func domainIsTheWholeHost() {
        #expect(NotificationLinks.displayDomain(URL(string: "https://www.github.com/x")!) == "github.com")
        #expect(NotificationLinks.displayDomain(URL(string: "https://paypal.com.evil.example/login")!) == "paypal.com.evil.example")
    }

    @Test func richPreviewsAreOffByDefault() async {
        let settings = await AppSettings(defaults: UserDefaults(suiteName: "links-\(UUID().uuidString)")!)
        #expect(await settings.richLinkPreviews == false)
    }
}

@Suite("Expanded notification")
struct ExpandedNotificationTests {
    private let geometry = NotchGeometry(
        kind: .physical, screenFrame: CGRect(x: 0, y: 0, width: 1512, height: 982),
        visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 944),
        notchRect: CGRect(x: 663, y: 950, width: 185, height: 32), backingScaleFactor: 2, displayID: nil
    )

    @Test func footerOnlyWhenExpanded() {
        let display = NotificationDisplayModel(notification: note())
        let peek = IslandLayoutCalculator.layout(for: display, geometry: geometry, widthPreference: .automatic, mode: .notificationPeek)
        let expanded = IslandLayoutCalculator.layout(for: display, geometry: geometry, widthPreference: .automatic, mode: .expanded)
        #expect(!peek.showsFooter)
        #expect(expanded.showsFooter)
        #expect(expanded.expandedSize.height >= peek.expandedSize.height + NotificationFooterMetrics.height)
        let panel = IslandLayoutCalculator.panelSize(for: geometry)
        #expect(expanded.expandedSize.height <= panel.height)
    }

    @Test func extrasMakeExpansionWorthwhile() {
        let plain = NotificationDisplayModel(notification: note(body: "hi"))
        let linked = NotificationDisplayModel(notification: note(body: "https://example.com"))
        #expect(!IslandLayoutCalculator.expansionRevealsMore(plain, geometry: geometry, widthPreference: .automatic))
        #expect(IslandLayoutCalculator.expansionRevealsMore(linked, geometry: geometry, widthPreference: .automatic))
    }

    @Test func relativeTime() {
        let now = Date()
        #expect(NotificationFooterView.relative(now.addingTimeInterval(-10), now: now) == String(localized: "now"))
        #expect(NotificationFooterView.relative(now.addingTimeInterval(-600), now: now) != String(localized: "now"))
    }
}

@MainActor
@Suite("Notification actions in presentation")
struct PresentationActionTests {
    @Test func droppingActionsKeepsTheNotification() {
        let controller = NotchPresentationController(scheduler: ManualScheduler(), animator: ImmediateIslandAnimator(), timing: PresentationTiming(openDelay: 0, settleDuration: 0.5, contentOutDuration: 0.1, collapseDuration: 0.4))
        controller.enqueue(note(actions: [NotificationAction(title: "Reply", rawName: "Name:Reply", banner: banner)]))
        controller.dropActions()
        #expect(controller.current?.actions.isEmpty == true)
        #expect(controller.current?.title == "Alex")
    }
}
