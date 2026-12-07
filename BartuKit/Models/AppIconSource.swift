import Foundation

/// Where the icon shown for a notification came from. Ranks decide which
/// artwork wins when several are available and guarantee:
///
///     real / official  >  user verified  >  user custom  >  temporary
///
/// A drawn stand-in can never outrank real artwork.
enum AppIconSource: String, Sendable, Codable, CaseIterable {
    /// The app is installed on this Mac: its real bundle icon.
    case installedBundle
    /// An Apple system notification bundle's own artwork
    /// (`/System/Library/UserNotifications/Bundles`, `UNNotificationIcons`).
    case systemBundle
    /// Exact iOS app from the mirrored-notification store (this very
    /// notification matched a delivered record), official artwork.
    case mirroredLocalMetadata
    /// Exact iOS app from the local mirrored-app catalog (the banner's name
    /// matches exactly one mirrored app), official artwork.
    case mirroredLocalCatalog
    /// Official App Store artwork from the on-disk cache.
    case officialCache
    /// Official App Store artwork fetched just now by exact bundle id.
    case appStoreLookup
    /// Official App Store artwork found by a verified name search.
    case appStoreSearch
    /// Official App Store artwork of the app the user picked for this name.
    case userVerifiedMapping
    /// An icon the user chose (image file or app bundle), for apps without
    /// public artwork.
    case userCustomIcon
    /// The app's icon as the notification banner itself drew it (captured
    /// from the screen): exact for any app, but small. Official artwork
    /// replaces it when found.
    case bannerCapture
    /// TEMPORARY: locally drawn stand-in for a known app, shown only until
    /// the official artwork arrives.
    case knownFallback
    /// TEMPORARY: neutral initial tile.
    case monogram

    /// Higher is better.
    var rank: Int {
        switch self {
        case .installedBundle, .systemBundle: 7
        case .mirroredLocalMetadata, .mirroredLocalCatalog: 6
        case .officialCache, .appStoreLookup, .appStoreSearch: 5
        case .userVerifiedMapping: 4
        case .userCustomIcon: 3
        case .bannerCapture: 2
        case .knownFallback: 1
        case .monogram: 0
        }
    }

    /// The app's real artwork (from its bundle, Apple, or the App Store).
    var isOfficialArtwork: Bool { rank >= 4 }

    /// Resolution isn't finished: work remains (lookup, prewarm, or the user).
    var isTemporary: Bool { rank <= 1 }

    /// The status shown in Settings › Applications.
    var status: AppIconStatus {
        switch self {
        case .installedBundle, .systemBundle: .installed
        case .mirroredLocalMetadata, .mirroredLocalCatalog: .iPhoneExact
        case .officialCache, .appStoreLookup, .appStoreSearch: .appStore
        case .userVerifiedMapping: .userVerified
        case .userCustomIcon: .custom
        case .bannerCapture: .banner
        case .knownFallback, .monogram: .fallback
        }
    }
}

/// Plain-language icon status (no technical provenance in normal UI).
enum AppIconStatus: String, Sendable {
    case installed, iPhoneExact, appStore, userVerified, custom, banner, fallback

    var label: String {
        switch self {
        case .installed: "Installed"
        case .iPhoneExact: "iPhone Exact"
        case .appStore: "App Store"
        case .userVerified: "User Verified"
        case .custom: "Custom Icon"
        case .banner: "From Notification"
        case .fallback: "Fallback"
        }
    }
}

/// How sure we are about *which app* sent a notification.
enum IdentityConfidence: Int, Sendable, Codable, Comparable, CustomStringConvertible {
    /// Nothing identifies the app beyond a display name we can't match.
    case unknown = 0
    /// Plausible, but not verified by an exact identifier.
    case inferred = 1
    /// Verified by name against exactly one installed app / known identity /
    /// unambiguous App Store result.
    case high = 2
    /// An exact bundle identifier (from the system or the notification store).
    case exact = 3

    static func < (lhs: IdentityConfidence, rhs: IdentityConfidence) -> Bool { lhs.rawValue < rhs.rawValue }

    var description: String {
        switch self {
        case .unknown: "unknown"
        case .inferred: "inferred"
        case .high: "high"
        case .exact: "exact"
        }
    }
}

/// Who sent a notification, as far as we can tell without guessing.
struct NotificationSourceIdentity: Equatable, Sendable {
    let displayName: String
    /// Installed (openable) Mac app or system bundle.
    let macBundleIdentifier: String?
    /// The iOS app of a mirrored notification.
    let iosBundleIdentifier: String?
    let origin: NotificationOrigin
    let confidence: IdentityConfidence
}

/// Why official artwork couldn't be shown (Icon Coverage Report, Settings).
enum IconResolutionFailure: String, Sendable, Codable, CaseIterable {
    /// No bundle id and no unambiguous name match.
    case identityUnavailable
    /// The App Store has several plausible apps with this name.
    case ambiguousAppName
    /// Lookup/search failed (offline, server error).
    case networkLookupFailed
    /// A private/system source without a public bundle or artwork.
    case privateSystemNotification
    /// Looks like an installed/system app but isn't in our index.
    case appNotIndexed
    /// App Store lookups are switched off in Settings.
    case lookupsDisabled
    /// The exact bundle id is known, but no public App Store listing exists
    /// (private / TestFlight / enterprise app), in this or the US storefront.
    case notOnAppStore

    /// Plain-language reason for Settings.
    var label: String {
        switch self {
        case .identityUnavailable: "App not identified"
        case .ambiguousAppName: "Several apps share this name"
        case .networkLookupFailed: "Lookup failed (offline?)"
        case .privateSystemNotification: "System source without artwork"
        case .appNotIndexed: "App not found on this Mac"
        case .lookupsDisabled: "Official icon lookups are off"
        case .notOnAppStore: "Not on the App Store"
        }
    }
}
