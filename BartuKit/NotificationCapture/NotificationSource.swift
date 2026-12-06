import Foundation

/// Anything that produces notifications for the island.
///
/// Implementations:
/// - `AccessibilityNotificationSource`: reads Notification Center banners
///   through the Accessibility API (the real thing).
/// - `MockNotificationSource`: simulated notifications for UI work and tests.
///
/// The capture layer knows nothing about presentation; `NotificationRouter`
/// connects sources to the presentation controller.
@MainActor
protocol NotificationSource: AnyObject {
    /// Human-readable name for diagnostics.
    var name: String { get }
    /// Single-consumer stream of captured notifications.
    var events: AsyncStream<CapturedNotification> { get }
    func start() async throws
    func stop()
}

enum NotificationSourceError: LocalizedError, Equatable {
    case accessibilityPermissionMissing
    case notificationCenterNotRunning

    var errorDescription: String? {
        switch self {
        case .accessibilityPermissionMissing:
            "Accessibility permission has not been granted."
        case .notificationCenterNotRunning:
            "The Notification Center process is not running."
        }
    }
}
