import Foundation
@testable import BartuKit

extension NotificationPresentationModel {
    /// A notification on screen, for arbitration tests.
    static func fixture(title: String = "Sender", phase: Phase = .expanded, queued: Int = 0,
                        id: UUID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!) -> NotificationPresentationModel {
        NotificationPresentationModel(
            notification: CapturedNotification(id: id, appName: "Messages", bundleIdentifier: "com.apple.MobileSMS", title: title,
                                               subtitle: nil, body: "Hello", appIcon: nil,
                                               receivedAt: Date(timeIntervalSinceReferenceDate: 0), source: .macApplication),
            mode: .notificationPeek, phase: phase, isShellExpanded: true, isContentVisible: true,
            isHovering: false, queuedCount: queued)
    }
}

extension ActivityContent {
    static var notificationFixture: ActivityContent { .notification(.fixture()) }
}

extension IslandCoordinator {
    /// A notification starts / stops presenting (what the presenter publishes).
    func notificationWillShow() { notificationStateChanged(.fixture()) }
    func notificationDidHide() { notificationStateChanged(nil) }
}
