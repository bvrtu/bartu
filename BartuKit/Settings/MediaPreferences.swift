import Foundation

/// What a horizontal two-finger swipe on the music island does. Separate
/// from the ±10 s buttons, so either can be on without the other.
enum MediaSwipeAction: String, CaseIterable, Identifiable, Sendable {
    /// Left = next track, right = previous.
    case tracks
    /// Left = +10 s, right = −10 s.
    case seek
    case off

    var id: String { rawValue }

    var title: String {
        switch self {
        case .tracks: "Change Track"
        case .seek: "Skip 10 Seconds"
        case .off: "Nothing"
        }
    }
}

/// How the artwork colours the expanded music island.
enum ArtworkAppearance: String, CaseIterable, Identifiable, Sendable {
    /// The shell stays black; only the artwork has colour.
    case pureBlack
    /// Controls and progress take the artwork's accent colour.
    case accent
    /// A soft artwork-coloured glow behind the art, plus the accent.
    case glow

    var id: String { rawValue }

    var title: String {
        switch self {
        case .pureBlack: "Pure Black"
        case .accent: "Artwork Accent"
        case .glow: "Artwork Glow"
        }
    }
}
