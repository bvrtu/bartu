import AppKit
import CryptoKit
import Foundation

/// A verified "banner display name → app" fact on this Mac.
///
/// Identity only: the observed app name, the bundle id, how it was verified
/// and when. Never a sender, title or message.
struct AppIdentityMapping: Codable, Equatable, Sendable {
    enum Source: String, Codable, Sendable {
        /// This very notification matched a mirrored-store record (exact).
        case remoteStoreMatch
        /// The name matched exactly one app of the local mirrored catalog.
        case mirroredCatalog
        /// Exact bundle-id lookup of a known identity.
        case exactLookup
        /// Unambiguous App Store name search.
        case verifiedSearch
        /// App Store search result whose artwork is the icon the banner
        /// itself showed (compared visually).
        case bannerArtworkMatch
        /// The user picked the app (Settings › Applications › Resolve).
        case user
        /// The user chose a custom icon (no bundle id needed).
        case userCustomIcon
        /// Carried over from the old name → bundle id store.
        case legacy

        /// Automatic sources never overwrite a user decision.
        var isUserChoice: Bool { self == .user || self == .userCustomIcon }
    }

    /// Normalized display name (key).
    let key: String
    /// Name as seen in the banner.
    let displayName: String
    let bundleIdentifier: String?
    let confidence: IdentityConfidence
    let source: Source
    let verifiedAt: Date
    /// File name of the custom icon in the store's icon folder.
    var customIconFile: String?
}

/// Persisted identity mappings (UserDefaults JSON) and user-chosen icons
/// (PNG files in Application Support). Main actor.
@MainActor
final class AppIdentityMappingStore {
    private let defaults: UserDefaults
    private let iconDirectory: URL
    private let now: () -> Date
    private(set) var mappings: [String: AppIdentityMapping]
    private var iconCache: [String: NSImage] = [:]

    static let storageKey = "appIdentityMappings"
    /// The pre-v2 store: `[normalized name: bundle id]`, no provenance.
    static let legacyKey = "learnedAppStoreIdentities"

    init(defaults: UserDefaults = .standard,
         iconDirectory: URL = ProductPaths.standard.applicationSupport.appendingPathComponent("CustomIcons", isDirectory: true),
         now: @escaping () -> Date = Date.init) {
        self.defaults = defaults
        self.iconDirectory = iconDirectory
        self.now = now
        if let data = defaults.data(forKey: Self.storageKey),
           let decoded = try? JSONDecoder().decode([String: AppIdentityMapping].self, from: data) {
            mappings = decoded
        } else {
            mappings = [:]
        }
        migrateLegacy()
    }

    static func key(_ name: String) -> String { ApplicationIndex.normalize(name) }

    func mapping(for name: String) -> AppIdentityMapping? { mappings[Self.key(name)] }

    /// Bundle ids known for prewarming (automatic + user).
    var bundleIdentifiers: [String] { Array(Set(mappings.values.compactMap(\.bundleIdentifier))).sorted() }

    /// Records an automatically verified mapping.
    /// - Never replaces a user choice.
    /// - A different bundle id replaces the old one only with at least the
    ///   same confidence (a conflict: logged, old mapping invalidated).
    @discardableResult
    func record(name: String, bundleIdentifier: String, confidence: IdentityConfidence, source: AppIdentityMapping.Source) -> Bool {
        let key = Self.key(name)
        guard !key.isEmpty else { return false }
        if let existing = mappings[key] {
            if existing.source.isUserChoice { return false }
            if existing.bundleIdentifier == bundleIdentifier {
                guard confidence > existing.confidence || existing.source == .legacy else { return false }
            } else if confidence < existing.confidence {
                return false
            } else {
                Log.app.notice("[AppIcons] mapping conflict for \"\(name, privacy: .public)\": \(existing.bundleIdentifier ?? "-", privacy: .public) → \(bundleIdentifier, privacy: .public) (\(source.rawValue, privacy: .public))")
            }
        }
        mappings[key] = AppIdentityMapping(key: key, displayName: name, bundleIdentifier: bundleIdentifier,
                                           confidence: confidence, source: source, verifiedAt: now())
        save()
        return true
    }

    /// The user picked this app for the name (final, until they reset it).
    func setUserMapping(name: String, bundleIdentifier: String) {
        let key = Self.key(name)
        removeIconFile(for: key)
        mappings[key] = AppIdentityMapping(key: key, displayName: name, bundleIdentifier: bundleIdentifier,
                                           confidence: .exact, source: .user, verifiedAt: now())
        save()
    }

    /// The user chose an icon image for the name (non-App-Store apps).
    func setCustomIcon(name: String, pngData: Data) throws {
        let key = Self.key(name)
        try FileManager.default.createDirectory(at: iconDirectory, withIntermediateDirectories: true)
        let file = Self.iconFileName(for: key)
        try pngData.write(to: iconDirectory.appendingPathComponent(file), options: .atomic)
        iconCache[key] = nil
        mappings[key] = AppIdentityMapping(key: key, displayName: name, bundleIdentifier: mappings[key]?.bundleIdentifier,
                                           confidence: .exact, source: .userCustomIcon, verifiedAt: now(), customIconFile: file)
        save()
    }

    func customIcon(for name: String) -> NSImage? {
        let key = Self.key(name)
        if let cached = iconCache[key] { return cached }
        guard let file = mappings[key]?.customIconFile,
              let image = NSImage(contentsOf: iconDirectory.appendingPathComponent(file)) else { return nil }
        image.size = NSSize(width: 128, height: 128)
        iconCache[key] = image
        return image
    }

    /// Forgets a mapping (conflict, or the user resets a choice).
    func remove(name: String) {
        let key = Self.key(name)
        removeIconFile(for: key)
        mappings[key] = nil
        save()
    }

    func removeAll() {
        for key in mappings.keys { removeIconFile(for: key) }
        mappings.removeAll()
        save()
    }

    // MARK: - Private

    private func migrateLegacy() {
        guard let legacy = defaults.dictionary(forKey: Self.legacyKey) as? [String: String], !legacy.isEmpty else { return }
        for (key, bundle) in legacy where mappings[key] == nil {
            mappings[key] = AppIdentityMapping(key: key, displayName: key, bundleIdentifier: bundle,
                                               confidence: .high, source: .legacy, verifiedAt: now())
        }
        defaults.removeObject(forKey: Self.legacyKey)
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(mappings) { defaults.set(data, forKey: Self.storageKey) }
    }

    private func removeIconFile(for key: String) {
        iconCache[key] = nil
        guard let file = mappings[key]?.customIconFile else { return }
        try? FileManager.default.removeItem(at: iconDirectory.appendingPathComponent(file))
    }

    /// Stable file name that doesn't reveal the app name on disk.
    static func iconFileName(for key: String) -> String {
        let digest = SHA256.hash(data: Data(key.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        return "\(digest).png"
    }
}
