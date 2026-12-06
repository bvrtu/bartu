import Foundation

/// The one place the product's names and namespaces live. Renaming the
/// product means changing these values (plus `project.yml` for the bundle
/// identifier and product name) and listing the old values in the
/// `legacy…` arrays so `StorageMigrator` can carry user data over.
/// Changing the product name or bundle id: update this file and `ProductPaths`.
enum ProductIdentity {
    /// User-visible name (menus, windows, onboarding, permission rows).
    static let displayName = "Bartu"
    /// When copy needs the platform: "Bartu for macOS".
    static var platformName: String { "\(displayName) for macOS" }
    /// The running bundle's identifier (fallback for tests / SwiftPM runs).
    static let bundleIdentifier = Bundle.main.bundleIdentifier ?? defaultBundleIdentifier
    static let defaultBundleIdentifier = "com.bartuerdem.Bartu"
    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
    static let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"

    /// Folder name under Application Support and Logs.
    static let storageNamespace = "Bartu"
    /// Folder name under Caches (bundle-identifier style, as macOS does).
    static var cacheNamespace: String { bundleIdentifier }
    /// Unified-logging subsystem.
    static var logNamespace: String { bundleIdentifier }
    /// File name of the local activity socket (inside Application Support).
    static let socketName = "activity.sock"
    /// Keychain service prefix for integration credentials.
    static var keychainNamespace: String { bundleIdentifier + ".integrations" }
    /// Keychain service for the clipboard history encryption key.
    static var clipboardKeychainService: String { bundleIdentifier + ".clipboard" }
    /// Prefix for queue labels and distributed notifications.
    static var reverseDNSPrefix: String { bundleIdentifier }
    /// HTTP User-Agent for the few network services (never identifies the user).
    static var userAgent: String { "\(displayName)/\(version) (macOS)" }
    /// Keychain service the activity CLI (`scripts/notch-activity`) keeps its tokens under.
    static var cliKeychainService: String { "\(displayName) Activity" }
    /// Release disk image name for a version: `Bartu-1.0.0.dmg`.
    static func diskImageName(version: String) -> String { "\(displayName)-\(version).dmg" }

    // MARK: - Earlier identities (migration only)

    /// The product's earlier name (2026: NotchNotifications → Bartu).
    static let legacyDisplayName = "NotchNotifications"
    /// Earlier storage namespaces, oldest first.
    static let legacyStorageNamespaces: [String] = ["NotchNotifications"]
    /// Earlier bundle identifiers (preferences, caches, Keychain services).
    static let legacyBundleIdentifiers: [String] = ["com.bartuerdem.NotchNotifications"]
    /// Keychain services of earlier identities, per current service.
    static var legacyKeychainNamespaces: [String] { legacyBundleIdentifiers.map { $0 + ".integrations" } }
    static var legacyClipboardKeychainServices: [String] { legacyBundleIdentifiers.map { $0 + ".clipboard" } }
}

/// Every on-disk location, derived from `ProductIdentity`. Modules ask for
/// a path here instead of composing product names themselves.
struct ProductPaths: Sendable {
    let applicationSupportRoot: URL
    let cachesRoot: URL
    let logsRoot: URL

    /// The real user folders.
    static let standard: ProductPaths = {
        let fileManager = FileManager.default
        let library = fileManager.homeDirectoryForCurrentUser.appendingPathComponent("Library", isDirectory: true)
        return ProductPaths(
            applicationSupportRoot: fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? library.appendingPathComponent("Application Support", isDirectory: true),
            cachesRoot: fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? library.appendingPathComponent("Caches", isDirectory: true),
            logsRoot: library.appendingPathComponent("Logs", isDirectory: true)
        )
    }()

    /// `~/Library/Application Support/<storage namespace>`
    var applicationSupport: URL { applicationSupport(namespace: ProductIdentity.storageNamespace) }
    /// `~/Library/Caches/<cache namespace>`
    var caches: URL { cachesRoot.appendingPathComponent(ProductIdentity.cacheNamespace, isDirectory: true) }
    /// `~/Library/Logs/<storage namespace>` — DEBUG diagnostics only.
    var logs: URL { logs(namespace: ProductIdentity.storageNamespace) }

    func applicationSupport(namespace: String) -> URL {
        applicationSupportRoot.appendingPathComponent(namespace, isDirectory: true)
    }

    func logs(namespace: String) -> URL {
        logsRoot.appendingPathComponent(namespace, isDirectory: true)
    }

    func caches(namespace: String) -> URL {
        cachesRoot.appendingPathComponent(namespace, isDirectory: true)
    }

    var activitySocket: URL { applicationSupport.appendingPathComponent(ProductIdentity.socketName) }
    var clipboardHistory: URL { applicationSupport.appendingPathComponent("ClipboardHistory.json") }
    var iconCache: URL { applicationSupport.appendingPathComponent("AppIcons", isDirectory: true) }
    var shelfFiles: URL { caches.appendingPathComponent("Shelf", isDirectory: true) }
    var debugRenders: URL { caches.appendingPathComponent("Renders", isDirectory: true) }
    var debugDemoShelf: URL { caches.appendingPathComponent("DemoShelf", isDirectory: true) }
    var diagnostics: URL { logs }
}
