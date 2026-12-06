import Foundation

/// What the island shows for a notification: one adaptable model instead of
/// per-app layouts.
///
/// - Messaging (WhatsApp, Telegram, Messages…): sender · message
/// - Mail: sender · subject (the subject *is* the message line)
/// - Generic: title · body, plus an optional subtitle line
///
/// Hierarchy: `primary` (who / what) → `body` (what it says) → `caption`
/// (which app, tertiary, top-right) → `badgeCount`.
struct NotificationDisplayModel: Equatable {
    enum Style: Equatable {
        case standard
        case mail
    }

    let style: Style
    let primary: String
    /// Extra line between primary and body (generic subtitles only).
    let secondary: String?
    let body: String?
    /// Source app name; shown top-right unless it is already the primary line.
    let caption: String?
    let badgeCount: Int?
    let showsIPhoneGlyph: Bool
    /// Links or app actions: the expanded view has something to offer.
    let hasExtras: Bool
    /// Expanded view of a merged group: its recent messages, oldest first
    /// (empty for a single notification — the body is shown instead).
    let groupRows: [GroupedMessage]
    static let maxGroupRows = 4

    init(notification: CapturedNotification) {
        hasExtras = !notification.actions.isEmpty || !notification.links.isEmpty
        let messages = notification.groupedMessages
        groupRows = messages.count > 1 ? Array(messages.suffix(Self.maxGroupRows)) : []
        let appName = notification.appName
        let primary = notification.title ?? appName
        self.primary = primary
        caption = primary.caseInsensitiveCompare(appName) == .orderedSame ? nil : appName
        badgeCount = notification.coalescedCount > 1 ? notification.coalescedCount : nil
        showsIPhoneGlyph = notification.source == .iPhoneMirroring

        // Don't repeat the primary line.
        let subtitle = notification.subtitle.flatMap { $0 == primary ? nil : $0 }
        if KnownAppIdentity.isMailApp(appName: appName, bundleIdentifier: notification.bundleIdentifier) {
            style = .mail
            secondary = nil
            body = subtitle ?? notification.body
        } else {
            style = .standard
            secondary = subtitle
            body = notification.body
        }
    }

    /// Maximum lines for the body, leaving room for the secondary line.
    var bodyLineLimit: Int {
        secondary == nil ? IslandMetrics.notificationPeek.bodyLineLimit : 1
    }
}
