import Foundation

/// A notification as an island activity: everything the shell and the
/// views need, published by the notification presenter on every change.
///
/// The presenter (`NotchPresentationController`) keeps the notification
/// *semantics* — queue, same-sender merging, display timer, hover pause,
/// dwell-to-expand. Who owns the island, where input goes and when the
/// panel shows or hides are decided in one place for every activity:
/// `ActivityEngine` + `IslandCoordinator`.
struct NotificationPresentationModel: Equatable, Sendable {
    enum Phase: String, Equatable, Sendable {
        /// Growing out of the notch.
        case appearing
        /// Settled on screen.
        case expanded
        /// Content out, then the shell shrinks back.
        case dismissing
    }

    let notification: CapturedNotification
    var mode: IslandPresentationMode
    var phase: Phase
    /// The shell has grown to the notification's size (vs. notch size).
    var isShellExpanded: Bool
    /// Text and icon visible (they fade in after the shell opens).
    var isContentVisible: Bool
    /// The pointer is on the notification (timer paused).
    var isHovering: Bool
    /// Notifications waiting behind this one.
    var queuedCount: Int

    static func == (lhs: NotificationPresentationModel, rhs: NotificationPresentationModel) -> Bool {
        lhs.notification.id == rhs.notification.id && lhs.notification == rhs.notification && lhs.mode == rhs.mode
            && lhs.phase == rhs.phase && lhs.isShellExpanded == rhs.isShellExpanded
            && lhs.isContentVisible == rhs.isContentVisible && lhs.isHovering == rhs.isHovering
            && lhs.queuedCount == rhs.queuedCount
    }
}

/// What the island forwards to the notification presenter while a
/// notification owns it.
@MainActor
protocol NotificationInputHandling: AnyObject {
    func hoverChanged(_ inside: Bool)
    /// Click on the island: open the source app and dismiss.
    func activateCurrent()
    /// Swipe up, drag up, Escape, the close control.
    func dismissCurrent()
    /// Swipe down / hover dwell: the expanded notification.
    func expandCurrent()
    /// The banner's actions went away.
    func dropActions()
    /// The island became available again (a dashboard closed, an
    /// interaction ended, the screen unlocked): show what waited.
    func resumeIfPending()
}

extension ActivityContent {
    var isNotification: Bool {
        if case .notification = self { return true }
        return false
    }

    var notificationModel: NotificationPresentationModel? {
        if case .notification(let model) = self { return model }
        return nil
    }
}
