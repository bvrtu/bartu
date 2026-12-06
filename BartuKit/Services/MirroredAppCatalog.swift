import Foundation

/// The iPhone apps whose notifications this Mac mirrors, by exact iOS
/// bundle identifier, read-only from macOS's local notification store:
///
///     …/UserNotifications/Remote/default/Library.plist         [bundle id: storage UUID]
///     …/UserNotifications/Remote/default/SectionSettings/<bundle id>.sectionsettings
///
/// Only bundle identifiers are read here — never notification content. The
/// store needs Full Disk Access on macOS 27, so the catalog is used only when
/// the user turns on *Enhanced iPhone App Identification*.
///
/// Names come from exact App Store lookups of those bundle ids (the store
/// holds no display names). A banner name then resolves locally, without
/// correlating any notification.
struct MirroredAppCatalog: Equatable, Sendable {
    /// Exact iOS bundle identifiers.
    let bundleIdentifiers: Set<String>
    /// Official names per bundle id (App Store `trackName`), when known.
    let names: [String: String]

    init(bundleIdentifiers: Set<String>, names: [String: String] = [:]) {
        self.bundleIdentifiers = bundleIdentifiers
        self.names = names.filter { bundleIdentifiers.contains($0.key) }
    }

    static let empty = MirroredAppCatalog(bundleIdentifiers: [])

    /// The one catalog app this banner name refers to, or nil. Accepted:
    /// - the name equals the app's official name (normalized), or
    /// - the name equals its name before a separator ("Trendyol: …"), or
    /// - a known identity's alias names a catalog bundle id.
    /// Anything matching two apps is rejected (never a guess).
    func match(appName: String) -> String? {
        let key = AppStoreClient.normalizedName(appName)
        guard key.count >= 2 else { return nil }
        var matches = Set<String>()
        for (bundle, name) in names {
            var forms = [AppStoreClient.normalizedName(name), AppStoreClient.normalizedName(AppStoreClient.namePrefix(name))]
            // Apple's own apps: the store says "Apple Fitness", the banner "Fitness".
            if bundle.hasPrefix("com.apple."), let short = forms.last, short.hasPrefix("apple ") {
                forms.append(String(short.dropFirst("apple ".count)))
            }
            if forms.contains(key) { matches.insert(bundle) }
        }
        if matches.isEmpty, let known = KnownAppIdentity.match(appName: appName, bundleIdentifier: nil) {
            matches = Set(known.bundleIdentifiers.filter(bundleIdentifiers.contains))
        }
        return matches.count == 1 ? matches.first : nil
    }

    /// Catalog bundle ids without a known name yet (need a lookup).
    var unnamed: [String] { bundleIdentifiers.filter { names[$0] == nil }.sorted() }

    // MARK: - Reading the store (read-only)

    /// Bundle ids from `SectionSettings/<bundle id>.sectionsettings` names.
    static func bundleIdentifiers(sectionSettingsFileNames names: [String]) -> Set<String> {
        let suffix = ".sectionsettings"
        return Set(names.compactMap { name -> String? in
            guard name.hasSuffix(suffix) else { return nil }
            let bundle = String(name.dropLast(suffix.count))
            return RemoteNotificationStore.isPlausibleBundleIdentifier(bundle) ? bundle : nil
        })
    }

    /// Everything the store lists. Throws when it can't be read.
    static func load(directory: URL = RemoteNotificationStore.directory) throws -> Set<String> {
        var result = Set(try RemoteNotificationStore.loadLibrary(directory: directory).map(\.bundleIdentifier))
        let sections = directory.appendingPathComponent("SectionSettings", isDirectory: true)
        if let files = try? FileManager.default.contentsOfDirectory(atPath: sections.path) {
            result.formUnion(bundleIdentifiers(sectionSettingsFileNames: files))
        }
        return result
    }
}
