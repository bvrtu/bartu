import AppKit

/// A notification observed from some `NotificationSource`, normalized and
/// ready for presentation.
struct CapturedNotification: Identifiable, Equatable {
    let id: UUID

    let appName: String
    let bundleIdentifier: String?

    let title: String?
    let subtitle: String?
    let body: String?

    let appIcon: NSImage?

    let receivedAt: Date

    let source: NotificationOrigin

    /// How many notifications were merged into this one by the queue
    /// (e.g. three quick WhatsApp messages from the same sender).
    var coalescedCount: Int = 1

    /// Provenance of `appIcon` (DEBUG diagnostics, merge preference).
    var iconSource: AppIconSource = .monogram

    /// Bundle identifier of the app that *sent* the notification when it is
    /// not installed on this Mac (e.g. the iOS app of a mirrored
    /// notification). Only set when verified. Never used to open apps.
    var remoteBundleIdentifier: String?

    /// How sure we are about which app sent this.
    var identityConfidence: IdentityConfidence = .unknown

    /// App-provided banner actions (valid while the native banner exists).
    var actions: [NotificationAction] = []

    /// Earlier messages merged into this one (same sender), oldest first.
    /// In memory only, while the notification is on screen or queued —
    /// never a history.
    var earlier: [GroupedMessage] = []
    static let maxEarlier = 4

    /// Everything in the group, oldest first (just this one when not merged).
    var groupedMessages: [GroupedMessage] { earlier + [GroupedMessage(self)] }

    /// Web links in the text (detected locally, never fetched unless the
    /// user turned rich previews on).
    var links: [URL] { NotificationLinks.detect(in: [title, subtitle, body]) }

    init(
        id: UUID = UUID(),
        appName: String,
        bundleIdentifier: String?,
        title: String?,
        subtitle: String?,
        body: String?,
        appIcon: NSImage?,
        receivedAt: Date = Date(),
        source: NotificationOrigin,
        coalescedCount: Int = 1,
        iconSource: AppIconSource = .monogram,
        remoteBundleIdentifier: String? = nil,
        identityConfidence: IdentityConfidence = .unknown
    ) {
        self.id = id
        self.appName = appName
        self.bundleIdentifier = bundleIdentifier
        self.title = title
        self.subtitle = subtitle
        self.body = body
        self.appIcon = appIcon
        self.receivedAt = receivedAt
        self.source = source
        self.coalescedCount = coalescedCount
        self.iconSource = iconSource
        self.remoteBundleIdentifier = remoteBundleIdentifier
        self.identityConfidence = identityConfidence
    }

    /// Display name used when a banner exposes no app name at all.
    static let unnamedSourceName = "Notification"

    var hasUnnamedSource: Bool {
        appName == Self.unnamedSourceName && bundleIdentifier == nil && remoteBundleIdentifier == nil
    }

    /// Who sent this notification, without guessing.
    var sourceIdentity: NotificationSourceIdentity {
        NotificationSourceIdentity(
            displayName: appName,
            macBundleIdentifier: bundleIdentifier,
            iosBundleIdentifier: remoteBundleIdentifier,
            origin: source,
            confidence: identityConfidence
        )
    }

    /// Stable key identifying the sending application, used for block lists
    /// and coalescing. Prefers the bundle identifier; falls back to the name.
    var applicationKey: String {
        Self.applicationKey(appName: appName, bundleIdentifier: bundleIdentifier)
    }

    static func applicationKey(appName: String, bundleIdentifier: String?) -> String {
        if let bundleIdentifier, !bundleIdentifier.isEmpty { return bundleIdentifier }
        return "name:" + appName.lowercased()
    }

    /// Notifications with the same key may be merged into one presentation.
    var coalescingKey: String {
        applicationKey + "|" + (title?.lowercased() ?? "")
    }

    /// Returns a copy that represents `newer` merged into `self`: the newest
    /// content wins, the identity (and therefore the on-screen view) is kept.
    func merging(_ newer: CapturedNotification) -> CapturedNotification {
        var merged = CapturedNotification(
            id: id,
            appName: newer.appName,
            bundleIdentifier: newer.bundleIdentifier ?? bundleIdentifier,
            title: newer.title,
            subtitle: newer.subtitle,
            body: newer.body,
            appIcon: keepsOwnIcon(over: newer) ? appIcon : newer.appIcon,
            receivedAt: newer.receivedAt,
            source: newer.source,
            coalescedCount: coalescedCount + newer.coalescedCount,
            iconSource: keepsOwnIcon(over: newer) ? iconSource : newer.iconSource,
            remoteBundleIdentifier: newer.remoteBundleIdentifier ?? remoteBundleIdentifier,
            identityConfidence: max(identityConfidence, newer.identityConfidence)
        )
        // Actions belong to the newest banner.
        merged.actions = newer.actions
        merged.earlier = Array((groupedMessages + newer.earlier).suffix(Self.maxEarlier))
        return merged
    }

    /// Official artwork already on screen is never swapped for a fallback.
    private func keepsOwnIcon(over newer: CapturedNotification) -> Bool {
        newer.appIcon == nil || iconSource.rank > newer.iconSource.rank
    }

    /// Same notification with better artwork (e.g. official App Store icon
    /// that arrived after presentation started).
    func withIcon(
        _ icon: NSImage, source: AppIconSource, remoteBundleIdentifier: String?,
        confidence: IdentityConfidence? = nil
    ) -> CapturedNotification {
        var copy = CapturedNotification(
            id: id, appName: appName, bundleIdentifier: bundleIdentifier, title: title, subtitle: subtitle,
            body: body, appIcon: icon, receivedAt: receivedAt, source: self.source, coalescedCount: coalescedCount,
            iconSource: source, remoteBundleIdentifier: remoteBundleIdentifier ?? self.remoteBundleIdentifier,
            identityConfidence: max(identityConfidence, confidence ?? identityConfidence)
        )
        copy.actions = actions
        copy.earlier = earlier
        return copy
    }

    /// Log-safe description: never includes notification text.
    var redactedDescription: String {
        "app=\(appName) bundle=\(bundleIdentifier ?? "-") "
            + "title=\(title?.count ?? 0)ch subtitle=\(subtitle?.count ?? 0)ch body=\(body?.count ?? 0)ch "
            + "origin=\(source.rawValue) count=\(coalescedCount) icon=\(iconSource.rawValue) identity=\(identityConfidence) "
            + "actions=\(actions.count)"
    }
}

// NSImage is not Sendable, but icons are created once and never mutated after
// being attached to a notification, so passing them across actors is safe.
extension CapturedNotification: @unchecked Sendable {}

/// One message of a merged group (text only, in memory).
struct GroupedMessage: Equatable, Sendable {
    let title: String?
    let body: String?
    let receivedAt: Date

    init(title: String?, body: String?, receivedAt: Date) {
        self.title = title
        self.body = body
        self.receivedAt = receivedAt
    }

    init(_ notification: CapturedNotification) {
        self.init(title: notification.title, body: notification.body ?? notification.subtitle, receivedAt: notification.receivedAt)
    }
}
