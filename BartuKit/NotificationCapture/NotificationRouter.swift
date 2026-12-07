import AppKit
import Observation

/// Connects notification sources to the presentation controller and applies
/// user preferences (global switch, per-app block list).
@MainActor
@Observable
final class NotificationRouter {
    private let settings: AppSettings
    private let presentation: NotchPresentationController
    @ObservationIgnored private var consumers: [ObjectIdentifier: Task<Void, Never>] = [:]

    #if DEBUG
    /// Last notification seen by any source (DEBUG diagnostics only; memory only).
    private(set) var lastCaptured: CapturedNotification?
    #endif
    private(set) var routedCount = 0
    /// Official App Store artwork for apps not installed on this Mac.
    @ObservationIgnored var officialIcons: OfficialAppIconService?
    /// Per-app icon coverage (identity metadata only).
    @ObservationIgnored var coverage: IconCoverageRecorder?

    init(settings: AppSettings, presentation: NotchPresentationController) {
        self.settings = settings
        self.presentation = presentation
    }

    /// The island is already opening with the local icon; if official
    /// artwork turns up (network or remote store), swap it in. Never delays
    /// presentation.
    private func upgradeIconIfNeeded(_ notification: CapturedNotification, recordsCoverage: Bool) {
        // Temporary artwork (and a custom icon, in case official artwork now
        // exists) means work remains; real artwork is final.
        guard !notification.iconSource.isOfficialArtwork else { return }
        guard let officialIcons, notification.bundleIdentifier == nil else {
            // Installed/system source without artwork, or lookups unavailable.
            if recordsCoverage {
                coverage?.recordFailure(
                    applicationKey: notification.applicationKey,
                    reason: notification.bundleIdentifier != nil ? .privateSystemNotification : .lookupsDisabled
                )
            }
            return
        }
        Task { [weak self] in
            let outcome = await officialIcons.resolveOfficial(
                appName: notification.appName,
                title: notification.title,
                body: notification.body,
                capturedAt: notification.receivedAt
            )
            guard let self else { return }
            guard let artwork = outcome.artwork else {
                if recordsCoverage, let failure = outcome.failure {
                    self.coverage?.recordFailure(applicationKey: notification.applicationKey, reason: failure)
                }
                return
            }
            self.presentation.upgradeIcon(
                applicationKey: notification.applicationKey,
                icon: artwork.icon,
                source: artwork.source,
                remoteBundleIdentifier: artwork.bundleIdentifier,
                confidence: artwork.confidence
            )
            if recordsCoverage {
                self.coverage?.recordUpgrade(
                    applicationKey: notification.applicationKey, source: artwork.source,
                    iosBundleIdentifier: artwork.bundleIdentifier, confidence: artwork.confidence
                )
            }
            #if DEBUG
            if let last = self.lastCaptured, last.applicationKey == notification.applicationKey {
                self.lastCaptured = last.withIcon(
                    artwork.icon, source: artwork.source, remoteBundleIdentifier: artwork.bundleIdentifier,
                    confidence: artwork.confidence
                )
            }
            #endif
        }
    }

    /// The banner's own icon arrived (captured from the screen): show it
    /// now, keep it for this app's next notifications, and — the first time —
    /// let it pick the app's App Store listing for full-size artwork.
    func bannerIconCaptured(_ notification: CapturedNotification, icon: NSImage) {
        presentation.upgradeIcon(applicationKey: notification.applicationKey, icon: icon,
                                 source: .bannerCapture, remoteBundleIdentifier: nil)
        guard !notification.hasUnnamedSource, let officialIcons else { return }
        guard officialIcons.learnBannerIcon(icon, appName: notification.appName) else { return }
        guard notification.bundleIdentifier == nil else { return }
        Task { [weak self] in
            // A lookup started before the icon arrived may still be running.
            var outcome = await officialIcons.resolveOfficial(appName: notification.appName, title: nil, body: nil,
                                                              capturedAt: notification.receivedAt)
            if outcome.artwork == nil {
                outcome = await officialIcons.resolveOfficial(appName: notification.appName, title: nil, body: nil,
                                                              capturedAt: notification.receivedAt)
            }
            guard let self, let artwork = outcome.artwork else { return }
            self.presentation.upgradeIcon(applicationKey: notification.applicationKey, icon: artwork.icon,
                                          source: artwork.source, remoteBundleIdentifier: artwork.bundleIdentifier,
                                          confidence: artwork.confidence)
            self.coverage?.recordUpgrade(applicationKey: notification.applicationKey, source: artwork.source,
                                         iosBundleIdentifier: artwork.bundleIdentifier, confidence: artwork.confidence)
        }
    }

    /// Starts consuming a source's event stream (idempotent per source).
    /// Simulated sources pass `recordsApplications: false` so test
    /// notifications don't add apps to the Applications list.
    #if DEBUG
    /// While true, real notifications are dropped (simulated ones still show).
    var demoMuted = false
    #endif

    func attach(_ source: NotificationSource, recordsApplications: Bool = true) {
        let key = ObjectIdentifier(source)
        guard consumers[key] == nil else { return }
        let stream = source.events
        consumers[key] = Task { [weak self] in
            for await notification in stream {
                guard let self else { return }
                self.route(notification, recordsApplication: recordsApplications)
            }
        }
    }

    func route(_ notification: CapturedNotification, recordsApplication: Bool = true) {
        routedCount += 1
        #if DEBUG
        lastCaptured = notification
        #endif
        // A banner without any app name isn't an app to remember.
        if recordsApplication, !notification.hasUnnamedSource {
            settings.recordObservedApplication(
                key: notification.applicationKey,
                displayName: notification.appName,
                bundleIdentifier: notification.bundleIdentifier
            )
        }
        #if DEBUG
        // The demo tour plays only synthetic content (safe to record).
        if demoMuted, recordsApplication { return }
        #endif
        guard settings.showNotifications else {
            Log.presentation.debug("Dropped: notifications in the island are off")
            return
        }
        guard settings.isApplicationEnabled(notification.applicationKey) else {
            Log.presentation.debug("Dropped: \(notification.appName, privacy: .public) is disabled")
            return
        }
        presentation.enqueue(notification)
        if recordsApplication { coverage?.record(notification) }
        upgradeIconIfNeeded(notification, recordsCoverage: recordsApplication)
    }
}
