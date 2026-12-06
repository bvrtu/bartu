import Foundation

/// Where a captured notification most likely came from.
///
/// Only set `.iPhoneMirroring` when Notification Center exposes explicit
/// evidence (see `NotificationParser`). When in doubt, use `.unknown` —
/// never guess.
enum NotificationOrigin: String, Codable, Sendable, CaseIterable {
    case macApplication
    case iPhoneMirroring
    case unknown
}
