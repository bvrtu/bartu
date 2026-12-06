import Foundation

/// Carries user data from earlier product identities to the current one
/// (NotchNotifications → Bartu). One-time, idempotent, bounded:
///
/// - **Application Support** of every legacy namespace is *copied* into the
///   current one. The legacy folder is left intact (the old app may still
///   be installed and is the rollback path). Timestamps are preserved;
///   sockets and other special files are skipped. Each copy lands under a
///   temporary name and is renamed into place, so an interrupted run leaves
///   no half-copied item and simply resumes next launch. Existing current
///   data always wins; nothing is overwritten.
/// - **Preferences** of legacy bundle identifiers: an explicit allowlist
///   (`preferenceKeys`) is copied for keys the current domain doesn't have
///   yet. TCC-bound and debug state is deliberately left behind.
/// - **Caches and logs** are not migrated: caches rebuild (App Store icons
///   live in Application Support), shelf bookmarks keep resolving to the
///   intact legacy files, and logs are DEBUG diagnostics.
/// - A completion marker in the current domain ends it for good: later
///   launches don't scan legacy folders or read legacy domains again. A
///   failing copy is retried on at most `maxAttempts` launches.
///
/// Only names are logged — never file contents.
struct StorageMigrator {
    struct Report: Equatable {
        var copiedFolders: [String] = []
        var copiedItems: [String] = []
        var skippedItems: [String] = []
        var failedItems: [String] = []
        var migratedPreferenceKeys = 0
        /// Legacy data (a folder or a preferences domain) was found.
        var foundLegacyData = false
        /// A previous launch already finished the migration.
        var alreadyCompleted = false

        var isEmpty: Bool { copiedFolders.isEmpty && copiedItems.isEmpty && migratedPreferenceKeys == 0 }
    }

    /// Current-domain markers.
    enum Marker {
        static let completed = "identityMigration.v1.completed"
        static let attempts = "identityMigration.v1.attempts"
        /// The identity the data came from ("NotchNotifications"), shown once.
        static let migratedFrom = "identityMigration.v1.migratedFrom"
        /// The one-time "new application identity" notice is still due.
        static let noticePending = "identityMigration.v1.noticePending"
    }

    static let maxAttempts = 3

    /// Preferences worth carrying over. Deliberately not included:
    /// `onboardingDismissed` / `hasRequestedAccessibility` (belong to the old
    /// identity's TCC state: Bartu must offer onboarding again),
    /// `debugShowGeometryOverlay`, `NNSkipOnboarding` (debug), `activityTrust`
    /// (obsolete pre-v2 trust store), `NSWindow Frame …` (AppKit).
    static let preferenceKeys: Set<String> = [
        // General / appearance / displays / gestures
        "showNotifications", "displayDuration", "islandWidth", "animationIntensity", "noNotchBehavior",
        "islandDisplayChoice", "disabledDisplayUUIDs", "swipeGesturesEnabled", "hoverExpandsMedia",
        "hapticFeedbackEnabled", "hideWhenScreenLocked", "idleNotchHoverEnabled", "longDwellOpensHome",
        "notchHoverSensitivity", "interactionFeel", "islandDensity", "homeModules", "hiddenHomeModules",
        "islandAppearance",
        // Notifications and app identity knowledge
        "disabledApplications", "observedApplications", "downloadOfficialAppIcons", "expandNotificationOnHover",
        "richLinkPreviews", "experimentalHideNativeBanner", "confirmedBannerOwnerBundleIdentifier",
        "enhancedIPhoneAppIdentification", "appIdentityMappings", "learnedAppStoreIdentities",
        // Media
        "showNowPlaying", "showTrackChangePeek", "systemWideNowPlaying", "mediaSkipButtons", "mediaSwipeAction",
        "artworkAppearance", "syncedLyricsEnabled", "visualizerStyle",
        // Live activities / HUDs
        "showVolumeHUD", "showBrightnessHUD", "experimentalReplaceVolumeHUD", "showPowerActivities",
        "showDeviceActivities", "showPrivacyActivities", "showFocusActivities",
        // Shelf, clipboard, timers, calendar, weather, tools
        "shelfEnabled", "shelfRetention", "shelfItems",
        "clipboardHistoryEnabled", "clipboardHistoryPersistent", "clipboardHotKeyEnabled", "clipboardPrivateMode",
        "clipboardExpiry", "clipboardMaxItems", "clipboardCapturesImages", "clipboardCapturesFiles",
        "clipboardIgnoredApps", "clipboardEncrypted",
        "timersEnabled", "runningTimers", "calendarEnabled", "weatherEnabled", "weatherPlace", "weatherSnapshot",
        "showWeatherBesideNotch", "showStatsBesideNotch", "productivityShortcutsEnabled", "dictationPastesText",
        "mirrorEnabled", "mirrorCameraID", "mirrorShowsMirrored", "colorPickerEnabled",
        // Integrations (metadata; token digests live in the Keychain)
        "activityAPIEnabled", "activityIntegrations",
    ]

    let paths: ProductPaths
    var fileManager = FileManager.default

    // MARK: - Folders

    /// Copies each legacy Application Support folder into the current one.
    func copyFolders(legacyNamespaces: [String], currentStorage: String) -> Report {
        var report = Report()
        for legacy in legacyNamespaces where legacy != currentStorage {
            let source = paths.applicationSupport(namespace: legacy)
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: source.path, isDirectory: &isDirectory), isDirectory.boolValue else { continue }
            report.foundLegacyData = true
            copyContents(of: source, into: paths.applicationSupport(namespace: currentStorage), report: &report,
                         wholeFolderName: legacy)
        }
        return report
    }

    /// Top-level items missing from `destination` are copied in; present
    /// ones are left alone (current wins).
    private func copyContents(of source: URL, into destination: URL, report: inout Report, wholeFolderName: String) {
        try? fileManager.createDirectory(at: destination, withIntermediateDirectories: true)
        let items = (try? fileManager.contentsOfDirectory(atPath: source.path)) ?? []
        var copiedAll = !items.isEmpty
        for item in items where !item.hasSuffix(Self.temporarySuffix) {
            let from = source.appendingPathComponent(item)
            let to = destination.appendingPathComponent(item)
            guard Self.isCopyable(from, fileManager: fileManager) else { continue } // sockets, pipes
            if fileManager.fileExists(atPath: to.path) {
                report.skippedItems.append(item)
                copiedAll = false
                continue
            }
            if copyItem(from, to: to) {
                report.copiedItems.append(item)
            } else {
                report.failedItems.append(item)
                copiedAll = false
            }
        }
        if copiedAll { report.copiedFolders.append(wholeFolderName) }
    }

    static let temporarySuffix = ".migrating"

    /// Copies via a temporary sibling, then renames: never a half item.
    private func copyItem(_ source: URL, to destination: URL) -> Bool {
        let temporary = destination.deletingLastPathComponent()
            .appendingPathComponent(destination.lastPathComponent + Self.temporarySuffix)
        try? fileManager.removeItem(at: temporary) // left over from an interrupted run
        do {
            try copyTree(source, to: temporary)
            try fileManager.moveItem(at: temporary, to: destination)
            return true
        } catch {
            try? fileManager.removeItem(at: temporary)
            return false
        }
    }

    /// Recursive copy that keeps attributes (dates, permissions) and skips
    /// special files, which `FileManager.copyItem` can't copy.
    private func copyTree(_ source: URL, to destination: URL) throws {
        let values = try source.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        if values.isDirectory == true, values.isSymbolicLink != true {
            try fileManager.createDirectory(at: destination, withIntermediateDirectories: false)
            for child in try fileManager.contentsOfDirectory(atPath: source.path) {
                let from = source.appendingPathComponent(child)
                guard Self.isCopyable(from, fileManager: fileManager) else { continue }
                try copyTree(from, to: destination.appendingPathComponent(child))
            }
            if let attributes = try? fileManager.attributesOfItem(atPath: source.path) {
                let kept = attributes.filter { [.modificationDate, .creationDate, .posixPermissions].contains($0.key) }
                try? fileManager.setAttributes(kept, ofItemAtPath: destination.path)
            }
        } else {
            try fileManager.copyItem(at: source, to: destination) // preserves dates and permissions
        }
    }

    static func isCopyable(_ url: URL, fileManager: FileManager) -> Bool {
        guard let type = (try? fileManager.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType else { return false }
        return type == .typeRegular || type == .typeDirectory || type == .typeSymbolicLink
    }

    // MARK: - Preferences

    /// Copies allowlisted keys from legacy domains (missing keys only).
    static func migratePreferences(from legacyDomains: [String], into defaults: UserDefaults, keys: Set<String> = preferenceKeys,
                                   readDomain: (String) -> [String: Any]?) -> (copied: Int, foundDomain: Bool) {
        var copied = 0
        var found = false
        for domain in legacyDomains {
            guard let values = readDomain(domain), !values.isEmpty else { continue }
            found = true
            for (key, value) in values where keys.contains(key) && defaults.object(forKey: key) == nil {
                defaults.set(value, forKey: key)
                copied += 1
            }
        }
        return (copied, found)
    }

    // MARK: - Launch

    /// The whole migration with explicit inputs (tests use a sandbox).
    static func run(paths: ProductPaths, defaults: UserDefaults, legacyNamespaces: [String], currentStorage: String,
                    legacyDomains: [String], legacyName: String, readDomain: (String) -> [String: Any]?) -> Report {
        guard !defaults.bool(forKey: Marker.completed) else { return Report(alreadyCompleted: true) }
        let attempts = defaults.integer(forKey: Marker.attempts) + 1
        defaults.set(attempts, forKey: Marker.attempts)
        var report = StorageMigrator(paths: paths).copyFolders(legacyNamespaces: legacyNamespaces, currentStorage: currentStorage)
        let preferences = migratePreferences(from: legacyDomains, into: defaults, readDomain: readDomain)
        report.migratedPreferenceKeys = preferences.copied
        report.foundLegacyData = report.foundLegacyData || preferences.foundDomain
        if report.foundLegacyData, defaults.string(forKey: Marker.migratedFrom) == nil {
            defaults.set(legacyName, forKey: Marker.migratedFrom)
            defaults.set(true, forKey: Marker.noticePending)
        }
        // Done unless a copy failed and retries remain.
        if report.failedItems.isEmpty || attempts >= maxAttempts {
            defaults.set(true, forKey: Marker.completed)
        }
        return report
    }

    /// Launch-time entry point with the real folders and defaults. Runs
    /// before any store opens.
    @discardableResult
    static func runAtLaunch(defaults: UserDefaults = .standard) -> Report {
        let report = run(paths: .standard, defaults: defaults,
                         legacyNamespaces: ProductIdentity.legacyStorageNamespaces,
                         currentStorage: ProductIdentity.storageNamespace,
                         legacyDomains: ProductIdentity.legacyBundleIdentifiers.filter { $0 != ProductIdentity.bundleIdentifier },
                         legacyName: ProductIdentity.legacyDisplayName,
                         readDomain: { UserDefaults.standard.persistentDomain(forName: $0) })
        if !report.alreadyCompleted {
            Log.app.notice("[Migration] \(ProductIdentity.legacyDisplayName, privacy: .public) → \(ProductIdentity.displayName, privacy: .public): legacy=\(report.foundLegacyData) copied=\(report.copiedItems, privacy: .public) skipped=\(report.skippedItems, privacy: .public) failed=\(report.failedItems, privacy: .public) preferences=\(report.migratedPreferenceKeys)")
        }
        return report
    }
}
