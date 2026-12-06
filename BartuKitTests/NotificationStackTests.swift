import AppKit
import Foundation
import Testing
@testable import BartuKit

private func message(_ body: String, at seconds: TimeInterval) -> CapturedNotification {
    CapturedNotification(appName: "WhatsApp", bundleIdentifier: nil, title: "Berrak", subtitle: nil, body: body, appIcon: nil,
                         receivedAt: Date(timeIntervalSinceReferenceDate: seconds), source: .iPhoneMirroring)
}

private let geometry = NotchGeometry(
    kind: .physical, screenFrame: CGRect(x: 0, y: 0, width: 1512, height: 982),
    visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 944),
    notchRect: CGRect(x: 663, y: 950, width: 185, height: 32), backingScaleFactor: 2, displayID: nil
)

@Suite("Notification stack")
struct NotificationStackTests {
    @Test func mergingKeepsRecentMessagesInOrder() {
        var group = message("one", at: 1)
        for (index, body) in ["two", "three", "four", "five", "six"].enumerated() {
            group = group.merging(message(body, at: Double(index + 2)))
        }
        #expect(group.body == "six")
        #expect(group.coalescedCount == 6)
        #expect(group.earlier.map(\.body) == ["two", "three", "four", "five"]) // capped
        #expect(group.groupedMessages.map(\.body) == ["two", "three", "four", "five", "six"])
    }

    @Test func singleNotificationHasNoRows() {
        #expect(NotificationDisplayModel(notification: message("hi", at: 0)).groupRows.isEmpty)
        let pair = message("a", at: 0).merging(message("b", at: 1))
        #expect(NotificationDisplayModel(notification: pair).groupRows.map(\.body) == ["a", "b"])
    }

    @Test func peekStaysCompactExpandedShowsRows() {
        var group = message("first message", at: 1)
        group = group.merging(message("second message", at: 2)).merging(message("third message", at: 3))
        let display = NotificationDisplayModel(notification: group)
        let peek = IslandLayoutCalculator.layout(for: display, geometry: geometry, widthPreference: .automatic, mode: .notificationPeek)
        let expanded = IslandLayoutCalculator.layout(for: display, geometry: geometry, widthPreference: .automatic, mode: .expanded)
        #expect(!peek.showsGroupRows)
        #expect(expanded.showsGroupRows)
        let single = IslandLayoutCalculator.layout(for: NotificationDisplayModel(notification: message("third message", at: 3)),
                                                   geometry: geometry, widthPreference: .automatic, mode: .notificationPeek)
        #expect(peek.expandedSize.height == single.expandedSize.height) // passive state unchanged by grouping
        #expect(expanded.expandedSize.height <= IslandLayoutCalculator.panelSize(for: geometry).height)
        #expect(IslandLayoutCalculator.expansionRevealsMore(display, geometry: geometry, widthPreference: .automatic))
    }

    @Test func textStaysOutOfLogs() {
        let group = message("secret one", at: 1).merging(message("secret two", at: 2))
        #expect(!group.redactedDescription.contains("secret"))
    }

    @MainActor @Test func presenterMergesSameSenderIntoTheStack() {
        let scheduler = ManualScheduler()
        let controller = NotchPresentationController(scheduler: scheduler, animator: ImmediateIslandAnimator(),
                                                     timing: PresentationTiming(openDelay: 0, settleDuration: 0.5, contentOutDuration: 0.1, collapseDuration: 0.4))
        controller.enqueue(message("one", at: 1))
        controller.enqueue(message("two", at: 2))
        controller.enqueue(message("three", at: 3))
        #expect(controller.current?.groupedMessages.map(\.body) == ["one", "two", "three"])
        #expect(controller.queuedCount == 0)
    }
}
