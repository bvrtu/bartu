import AppKit

/// What we could find out about the app that posted a notification.
struct ResolvedApplication {
    let displayName: String?
    /// Installed Mac app or system bundle (openable apps only are opened).
    let bundleIdentifier: String?
    let icon: NSImage?
    /// The app is currently running on this Mac.
    let isRunningLocally: Bool
    var iconSource: AppIconSource = .monogram
    /// Verified bundle id of an app that isn't installed (e.g. its iOS app).
    var remoteBundleIdentifier: String?
    var confidence: IdentityConfidence = .unknown

    static let unknown = ResolvedApplication(displayName: nil, bundleIdentifier: nil, icon: nil, isRunningLocally: false)
}

@MainActor
protocol ApplicationResolving: AnyObject {
    func resolve(appName: String?, bundleIdentifier: String?) -> ResolvedApplication
}

/// Resolves app name / bundle identifier → identity + icon. Synchronous and
/// local only (never waits for the network):
///
/// 1. installed Mac app by bundle id                  → real bundle icon (exact)
/// 2. installed Mac app by (localized) name           → real bundle icon (high)
/// 3. Apple system notification bundle by name        → its declared artwork (high)
/// 4. known app installed under one of its bundle ids → real bundle icon (high)
/// 5. official artwork already cached: the user's choice, the mirrored
///    catalog, a verified mapping or a known identity (identity as verified)
/// 6. the user's custom icon for this name              (user)
/// 7. TEMPORARY drawn fallback for a known app          (inferred)
/// 8. TEMPORARY monogram                                (unknown)
///
/// 7–8 mean "work remains": the router resolves in the background and the
/// prewarmer retries; Settings shows them as Fallback with Resolve.
///
/// Official artwork that isn't cached yet is resolved *after* presentation
/// by `OfficialAppIconService` (exact bundle-id lookup, verified search)
/// and swapped in.
@MainActor
final class ApplicationIconResolver: ApplicationResolving {
    private var index: [String: InstalledApplication] = [:]
    private var systemBundles: [String: SystemNotificationBundle] = [:]
    private var indexBuiltAt: Date?
    private var iconCache: [String: NSImage] = [:]
    private var knownIconCache: [String: NSImage] = [:]
    private var isRebuilding = false
    /// Official App Store artwork cache (optional; off when disabled).
    weak var officialIcons: OfficialAppIconService?

    /// Minimum time between index rebuilds triggered by lookup misses
    /// (e.g. an app installed while we are running).
    private let rebuildInterval: TimeInterval = 300

    /// Builds the installed-app and system-bundle indexes off the main thread.
    func warmUp() async {
        await rebuildIndex()
    }

    func resolve(appName: String?, bundleIdentifier: String?) -> ResolvedApplication {
        let plan = AppIdentityResolution.resolve(
            appName: appName,
            bundleIdentifier: bundleIdentifier,
            isInstalled: { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil },
            bundleIdentifierForName: { [unowned self] in self.installedBundleIdentifier(forName: $0) },
            systemBundleForName: { [unowned self] in self.systemBundles[ApplicationIndex.normalize($0)]?.bundleIdentifier }
        )
        let confidence = plan.confidence(requestedBundleIdentifier: bundleIdentifier)
        switch plan {
        case .installed(let identifier):
            let known = KnownAppIdentity.match(appName: appName, bundleIdentifier: identifier)
            return ResolvedApplication(
                displayName: appName ?? known?.canonicalName ?? installedDisplayName(identifier),
                bundleIdentifier: identifier,
                icon: icon(forBundleIdentifier: identifier),
                isRunningLocally: isRunning(identifier),
                iconSource: .installedBundle,
                confidence: confidence
            )

        case .systemBundle(let identifier):
            let bundle = systemBundles.values.first { $0.bundleIdentifier == identifier }
            let icon = bundle.flatMap(systemIcon(for:))
            return ResolvedApplication(
                displayName: appName ?? bundle?.displayName,
                bundleIdentifier: identifier,
                icon: icon ?? appName.flatMap { officialIcons?.bannerIcon(appName: $0) },
                isRunningLocally: false,
                iconSource: icon != nil ? .systemBundle : (appName.flatMap { officialIcons?.bannerIcon(appName: $0) } != nil ? .bannerCapture : .monogram),
                confidence: confidence
            )

        case .known(let identity):
            if let official = officialIcons?.cachedIcon(appName: appName ?? identity.canonicalName) {
                return ResolvedApplication(
                    displayName: appName ?? identity.canonicalName, bundleIdentifier: nil, icon: official.icon,
                    isRunningLocally: false, iconSource: official.source,
                    remoteBundleIdentifier: official.bundleIdentifier, confidence: max(.high, official.confidence)
                )
            }
            if let custom = officialIcons?.customIcon(appName: appName ?? identity.canonicalName) {
                return ResolvedApplication(displayName: appName ?? identity.canonicalName, bundleIdentifier: nil, icon: custom,
                                           isRunningLocally: false, iconSource: .userCustomIcon, confidence: .high)
            }
            if let captured = officialIcons?.bannerIcon(appName: appName ?? identity.canonicalName) {
                return ResolvedApplication(displayName: appName ?? identity.canonicalName, bundleIdentifier: nil, icon: captured,
                                           isRunningLocally: false, iconSource: .bannerCapture, confidence: confidence)
            }
            return ResolvedApplication(
                displayName: identity.canonicalName,
                bundleIdentifier: nil,
                icon: KnownAppFallbackArtwork.image(for: identity, cache: &knownIconCache),
                isRunningLocally: false,
                iconSource: .knownFallback,
                confidence: confidence
            )

        case .monogram:
            if appName != nil { scheduleRebuildIfStale() }
            if let appName, let official = officialIcons?.cachedIcon(appName: appName) {
                return ResolvedApplication(
                    displayName: appName, bundleIdentifier: nil, icon: official.icon,
                    isRunningLocally: false, iconSource: official.source,
                    remoteBundleIdentifier: official.bundleIdentifier, confidence: max(.high, official.confidence)
                )
            }
            if let appName, let custom = officialIcons?.customIcon(appName: appName) {
                return ResolvedApplication(displayName: appName, bundleIdentifier: nil, icon: custom,
                                           isRunningLocally: false, iconSource: .userCustomIcon, confidence: .high)
            }
            if let appName, let captured = officialIcons?.bannerIcon(appName: appName) {
                return ResolvedApplication(displayName: appName, bundleIdentifier: nil, icon: captured,
                                           isRunningLocally: false, iconSource: .bannerCapture, confidence: .unknown)
            }
            return ResolvedApplication(displayName: appName, bundleIdentifier: nil, icon: nil, isRunningLocally: false)
        }
    }

    /// Icon of an installed app by bundle identifier (cached).
    func icon(forBundleIdentifier identifier: String) -> NSImage? {
        if let cached = iconCache[identifier] { return cached }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier) else { return nil }
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        icon.size = NSSize(width: 128, height: 128)
        iconCache[identifier] = icon
        return icon
    }

    /// Icon for Settings › Applications rows (same order as notifications).
    func icon(appName: String, bundleIdentifier: String?) -> NSImage? {
        resolve(appName: appName, bundleIdentifier: bundleIdentifier).icon
    }

    /// Is this name a known system notification source? (coverage report)
    func isSystemNotificationSource(_ name: String) -> Bool {
        systemBundles[ApplicationIndex.normalize(name)] != nil
    }

    var indexedNameCount: Int { index.count }
    var indexedSystemBundleCount: Int { Set(systemBundles.values.map(\.bundleIdentifier)).count }

    // MARK: - Lookups

    private func installedBundleIdentifier(forName name: String) -> String? {
        let key = ApplicationIndex.normalize(name)
        if let running = NSWorkspace.shared.runningApplications.first(where: {
            $0.localizedName.map(ApplicationIndex.normalize) == key
        }), let identifier = running.bundleIdentifier {
            return identifier
        }
        return index[key]?.bundleIdentifier
    }

    private func installedDisplayName(_ identifier: String) -> String? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier).map {
            FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "")
        }
    }

    private func systemIcon(for bundle: SystemNotificationBundle) -> NSImage? {
        let key = "system:" + bundle.bundleIdentifier
        if let cached = iconCache[key] { return cached }
        let icon = SystemNotificationBundleIndex.icon(for: bundle)
        if let icon { iconCache[key] = icon }
        return icon
    }

    private func isRunning(_ bundleIdentifier: String) -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).isEmpty
    }

    private func scheduleRebuildIfStale() {
        if let builtAt = indexBuiltAt, Date().timeIntervalSince(builtAt) < rebuildInterval { return }
        Task { await rebuildIndex() }
    }

    private func rebuildIndex() async {
        guard !isRebuilding else { return }
        isRebuilding = true
        defer { isRebuilding = false }
        let (apps, system) = await Task.detached(priority: .utility) {
            (ApplicationIndex.build(), SystemNotificationBundleIndex.build())
        }.value
        index = apps
        systemBundles = system
        indexBuiltAt = Date()
        Log.app.info("Indexes built: \(apps.count) app names, \(Set(system.values.map(\.bundleIdentifier)).count) system notification bundles")
    }
}
