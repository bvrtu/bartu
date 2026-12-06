import Foundation
import Testing
@testable import BartuKit

private func sandbox() -> ProductPaths {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("identity-\(UUID().uuidString)", isDirectory: true)
    return ProductPaths(applicationSupportRoot: root.appendingPathComponent("Support", isDirectory: true),
                        cachesRoot: root.appendingPathComponent("Caches", isDirectory: true),
                        logsRoot: root.appendingPathComponent("Logs", isDirectory: true))
}

private func write(_ text: String, to url: URL) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: url)
}

private func read(_ url: URL) -> String? {
    (try? Data(contentsOf: url)).map { String(decoding: $0, as: UTF8.self) }
}

@Suite("Product identity")
struct ProductIdentityTests {
    @Test func everyPathDerivesFromTheNamespaces() {
        let paths = sandbox()
        let support = paths.applicationSupport
        #expect(support.lastPathComponent == ProductIdentity.storageNamespace)
        #expect(paths.activitySocket == support.appendingPathComponent(ProductIdentity.socketName))
        #expect(paths.clipboardHistory.deletingLastPathComponent() == support)
        #expect(paths.iconCache.deletingLastPathComponent() == support)
        #expect(paths.caches.lastPathComponent == ProductIdentity.cacheNamespace)
        #expect(paths.shelfFiles.deletingLastPathComponent() == paths.caches)
        #expect(paths.diagnostics.lastPathComponent == ProductIdentity.storageNamespace)
    }

    @Test func socketPathFitsSunPath() {
        // sockaddr_un.sun_path is 104 bytes on macOS.
        #expect(ProductPaths.standard.activitySocket.path.utf8.count < 104)
    }

    @Test func bartuIdentityWithItsLegacyName() {
        #expect(ProductIdentity.displayName == "Bartu")
        #expect(ProductIdentity.defaultBundleIdentifier == "com.bartuerdem.Bartu")
        #expect(ProductIdentity.storageNamespace == "Bartu")
        #expect(ProductIdentity.platformName == "Bartu for macOS")
        #expect(ProductIdentity.diskImageName(version: "1.0.0") == "Bartu-1.0.0.dmg")
        #expect(ProductIdentity.legacyStorageNamespaces == ["NotchNotifications"])
        #expect(ProductIdentity.legacyBundleIdentifiers == ["com.bartuerdem.NotchNotifications"])
        #expect(!ProductIdentity.legacyBundleIdentifiers.contains(ProductIdentity.bundleIdentifier))
        #expect(!ProductIdentity.legacyStorageNamespaces.contains(ProductIdentity.storageNamespace))
        #expect(ProductIdentity.legacyClipboardKeychainServices == ["com.bartuerdem.NotchNotifications.clipboard"])
    }

    @Test func userAgentHasNoUserData() {
        #expect(ProductIdentity.userAgent.hasPrefix(ProductIdentity.displayName + "/"))
    }
}


@Suite("Storage migration")
struct StorageMigrationTests {
    private func defaults() -> UserDefaults { UserDefaults(suiteName: "migration-\(UUID().uuidString)")! }

    private func run(_ paths: ProductPaths, _ defaults: UserDefaults, legacyDomain: [String: Any]? = nil) -> StorageMigrator.Report {
        StorageMigrator.run(paths: paths, defaults: defaults, legacyNamespaces: ["NotchNotifications"], currentStorage: "Bartu",
                            legacyDomains: ["com.bartuerdem.NotchNotifications"], legacyName: "NotchNotifications",
                            readDomain: { _ in legacyDomain })
    }

    @Test func applicationSupportIsCopiedAndTheLegacyFolderKept() throws {
        let paths = sandbox()
        let old = paths.applicationSupport(namespace: "NotchNotifications")
        try write("clip", to: old.appendingPathComponent("ClipboardHistory.json"))
        try write("icon", to: old.appendingPathComponent("AppIcons/x.png"))
        try write("custom", to: old.appendingPathComponent("CustomIcons/abc.png"))
        let stamp = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: stamp], ofItemAtPath: old.appendingPathComponent("ClipboardHistory.json").path)
        let report = run(paths, defaults())
        let new = paths.applicationSupport(namespace: "Bartu")
        #expect(read(new.appendingPathComponent("ClipboardHistory.json")) == "clip")
        #expect(read(new.appendingPathComponent("AppIcons/x.png")) == "icon")
        #expect(read(new.appendingPathComponent("CustomIcons/abc.png")) == "custom")
        #expect(read(old.appendingPathComponent("ClipboardHistory.json")) == "clip") // rollback path intact
        let copiedDate = try FileManager.default.attributesOfItem(atPath: new.appendingPathComponent("ClipboardHistory.json").path)[.modificationDate] as? Date
        #expect(copiedDate == stamp)
        #expect(report.foundLegacyData && report.copiedFolders == ["NotchNotifications"])
    }

    @Test func currentDataIsNeverOverwritten() throws {
        let paths = sandbox()
        let old = paths.applicationSupport(namespace: "NotchNotifications"), new = paths.applicationSupport(namespace: "Bartu")
        try write("old", to: old.appendingPathComponent("ClipboardHistory.json"))
        try write("icon", to: old.appendingPathComponent("AppIcons/x.png"))
        try write("new", to: new.appendingPathComponent("ClipboardHistory.json"))
        let report = run(paths, defaults())
        #expect(read(new.appendingPathComponent("ClipboardHistory.json")) == "new")
        #expect(read(new.appendingPathComponent("AppIcons/x.png")) == "icon")
        #expect(report.skippedItems == ["ClipboardHistory.json"])
    }

    @Test func socketsAreSkippedAndInterruptedCopiesResume() throws {
        let paths = sandbox()
        let old = paths.applicationSupport(namespace: "NotchNotifications"), new = paths.applicationSupport(namespace: "Bartu")
        try write("clip", to: old.appendingPathComponent("ClipboardHistory.json"))
        // A socket (the old activity endpoint) can't be copied and isn't data.
        let socketPath = old.appendingPathComponent("activity.sock").path
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            _ = socketPath.withCString { strncpy(buffer.baseAddress!.assumingMemoryBound(to: CChar.self), $0, buffer.count - 1) }
        }
        _ = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        defer { close(fd) }
        // Leftover of an interrupted run.
        try write("half", to: new.appendingPathComponent("AppIcons.migrating/partial.png"))
        try write("icon", to: old.appendingPathComponent("AppIcons/x.png"))
        let report = run(paths, defaults())
        #expect(!FileManager.default.fileExists(atPath: new.appendingPathComponent("activity.sock").path))
        #expect(!FileManager.default.fileExists(atPath: new.appendingPathComponent("AppIcons.migrating").path))
        #expect(read(new.appendingPathComponent("AppIcons/x.png")) == "icon")
        #expect(report.failedItems.isEmpty)
    }

    @Test func runsOnceThenNeverScansAgain() throws {
        let paths = sandbox()
        let store = defaults()
        try write("clip", to: paths.applicationSupport(namespace: "NotchNotifications").appendingPathComponent("ClipboardHistory.json"))
        _ = run(paths, store)
        #expect(store.bool(forKey: StorageMigrator.Marker.completed))
        // New legacy data after completion is not picked up (no repeat scans).
        try write("late", to: paths.applicationSupport(namespace: "NotchNotifications").appendingPathComponent("Late.json"))
        let again = run(paths, store)
        #expect(again.alreadyCompleted)
        #expect(!FileManager.default.fileExists(atPath: paths.applicationSupport(namespace: "Bartu").appendingPathComponent("Late.json").path))
    }

    @Test func preferencesUseTheAllowlistAndNeverOverwrite() {
        let store = defaults()
        store.set("liquidGlass", forKey: "islandAppearance") // Bartu already has its own value
        let legacy: [String: Any] = [
            "islandAppearance": "classicBlack", "clipboardHistoryPersistent": true, "appIdentityMappings": Data([1, 2]),
            "observedApplications": Data([3]), "activityIntegrations": Data([4]),
            "onboardingDismissed": true, "hasRequestedAccessibility": true, "debugShowGeometryOverlay": true,
            "activityTrust": Data([5]), "NSWindow Frame Settings": "0 0 10 10",
        ]
        let report = run(sandbox(), store, legacyDomain: legacy)
        #expect(store.string(forKey: "islandAppearance") == "liquidGlass")
        #expect(store.bool(forKey: "clipboardHistoryPersistent"))
        #expect(store.data(forKey: "appIdentityMappings") == Data([1, 2]))
        #expect(store.data(forKey: "observedApplications") == Data([3]))
        #expect(store.data(forKey: "activityIntegrations") == Data([4]))
        for excluded in ["onboardingDismissed", "hasRequestedAccessibility", "debugShowGeometryOverlay", "activityTrust", "NSWindow Frame Settings"] {
            #expect(store.object(forKey: excluded) == nil, "\(excluded)")
        }
        #expect(report.migratedPreferenceKeys == 4)
        // The notice is due once.
        #expect(store.string(forKey: StorageMigrator.Marker.migratedFrom) == "NotchNotifications")
        #expect(store.bool(forKey: StorageMigrator.Marker.noticePending))
    }

    @Test func cleanInstallShowsNoNotice() {
        let store = defaults()
        let report = run(sandbox(), store)
        #expect(!report.foundLegacyData)
        #expect(store.string(forKey: StorageMigrator.Marker.migratedFrom) == nil)
        #expect(store.bool(forKey: StorageMigrator.Marker.completed))
    }

    @Test func allowlistCoversTheSettingsThatMatter() {
        for key in ["appIdentityMappings", "observedApplications", "activityIntegrations", "clipboardHistoryPersistent",
                    "clipboardEncrypted", "notchHoverSensitivity", "enhancedIPhoneAppIdentification", "shelfItems", "runningTimers"] {
            #expect(StorageMigrator.preferenceKeys.contains(key), "\(key)")
        }
        #expect(!StorageMigrator.preferenceKeys.contains("onboardingDismissed"))
        #expect(!StorageMigrator.preferenceKeys.contains("hasRequestedAccessibility"))
    }
}
