import Foundation

/// The Accessibility permission drives notification capture: capture runs
/// exactly while the app is trusted. Also warms the official-icon cache once
/// capture can matter. Other permissions are requested lazily by their
/// features (see `PermissionCenter`).
@MainActor
final class PermissionCoordinator {
    private let settings: AppSettings
    private let permissions: AccessibilityPermissionManager
    private let source: AccessibilityNotificationSource
    private let remoteIdentity: RemoteNotificationIdentityProvider
    private let officialIcons: OfficialAppIconService
    private let resolver: ApplicationIconResolver

    init(settings: AppSettings, permissions: AccessibilityPermissionManager, source: AccessibilityNotificationSource,
         remoteIdentity: RemoteNotificationIdentityProvider, officialIcons: OfficialAppIconService, resolver: ApplicationIconResolver) {
        self.settings = settings
        self.permissions = permissions
        self.source = source
        self.remoteIdentity = remoteIdentity
        self.officialIcons = officialIcons
        self.resolver = resolver
    }

    func connect() {
        Task {
            await resolver.warmUp()
            await prewarmOfficialIcons()
        }
        permissions.addObserver { [weak self] trusted in
            self?.trustChanged(trusted)
        }
        if permissions.isTrusted { startCapture() }
    }

    func stop() {
        source.stop()
    }

    private func trustChanged(_ trusted: Bool) {
        if trusted { startCapture() } else { source.stop() }
    }

    func startCapture() {
        Task {
            do {
                try await source.start()
            } catch {
                Log.accessibility.notice("Capture not started: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// Fills the official-icon cache in the background, slowly: apps seen in
    /// the mirrored-notification store (only readable with Full Disk
    /// Access), identities learned earlier, and known apps that have posted
    /// notifications but aren't installed here.
    ///
    /// Then every observed app still showing a temporary icon is resolved,
    /// one request at a time, so its next notification opens with the real
    /// icon. Low priority, never on the presentation path.
    func prewarmOfficialIcons() async {
        await remoteIdentity.refreshAvailability(force: true)
        guard settings.downloadOfficialAppIcons else { return }
        var bundles = await remoteIdentity.recentBundleIdentifiers(limit: 12)
        bundles += officialIcons.learnedBundleIdentifiers
        for app in settings.observedApplications where app.bundleIdentifier == nil {
            if let known = KnownAppIdentity.match(appName: app.displayName, bundleIdentifier: nil) {
                bundles += known.bundleIdentifiers
            }
        }
        var seen = Set<String>()
        await officialIcons.prewarm(bundleIdentifiers: bundles.filter { seen.insert($0).inserted })
        let observed = settings.observedApplications
            .filter { $0.displayName != CapturedNotification.unnamedSourceName && !BannerLabelCatalog.system.isLabel($0.displayName) }
            .map { app in
                (name: app.displayName,
                 needsArtwork: resolver.resolve(appName: app.displayName, bundleIdentifier: app.bundleIdentifier).iconSource.isTemporary)
            }
        await officialIcons.prewarmObserved(observed)
    }
}
