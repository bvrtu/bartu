import AppKit

/// What the island is doing, which decides how big it may get.
///
/// A notification arriving is a *peek*, not the user opening the island:
/// passive content stays compact; only deliberate interaction (hover dwell,
/// click) or user-opened modules use the larger modes.
enum IslandPresentationMode: String, Sendable, CaseIterable {
    /// Only the physical notch; nothing of ours is visible.
    case idle
    /// Tiny persistent information beside the notch (music, timer). (Milestone 2)
    case compactActivity
    /// Compact temporary incoming notification.
    case notificationPeek
    /// Very small temporary level feedback (volume, brightness). (Milestone 2)
    case hud
    /// Intentional hover / click interaction with the current activity.
    case expanded
    /// Full user-opened modules. (Milestone 2+)
    case dashboard
    /// File drag in progress. (Milestone 4)
    case dragTarget
}

/// Design tokens for one presentation mode: typography, spacing and the
/// size bounds the sizing engine may use.
struct IslandMetrics: Sendable, Equatable {
    // Typography (NSFont descriptors kept as values; built on demand).
    let titleSize: CGFloat
    let titleWeight: NSFont.Weight
    let subtitleSize: CGFloat
    let bodySize: CGFloat
    let captionSize: CGFloat
    let badgeFontSize: CGFloat

    // Layout
    /// Icon *canvas*; the visible tile is ~80 % of it (macOS icon grid).
    let iconSize: CGFloat
    let leadingPadding: CGFloat
    let trailingPadding: CGFloat
    let iconTextSpacing: CGFloat
    let lineSpacing: CGFloat
    let captionSpacing: CGFloat
    let badgeSize: CGFloat
    let captionMaxWidth: CGFloat
    /// Gap between the bottom of the notch and the content.
    let contentTopGap: CGFloat
    let bottomPadding: CGFloat
    let bottomRadius: CGFloat

    // Width bounds (island body, without flares)
    let minWidth: CGFloat
    /// Upper bound when everything fits on one body line.
    let oneLineMaxWidth: CGFloat
    /// Upper bound when the body needs two or more lines.
    let multiLineMaxWidth: CGFloat
    /// Never exceeded for this mode.
    let hardMaxWidth: CGFloat
    /// The island extends at least this far past each side of the notch.
    let minimumSideExtension: CGFloat

    // Content rules
    let bodyLineLimit: Int
    let showsSubtitle: Bool

    var titleFont: NSFont { .systemFont(ofSize: titleSize, weight: titleWeight) }
    var subtitleFont: NSFont { .systemFont(ofSize: subtitleSize, weight: .medium) }
    var bodyFont: NSFont { .systemFont(ofSize: bodySize, weight: .regular) }
    var captionFont: NSFont { .systemFont(ofSize: captionSize, weight: .medium) }
    var badgeFont: NSFont { .monospacedDigitSystemFont(ofSize: badgeFontSize, weight: .semibold) }

    /// Compact incoming notification (≈290–400 pt wide; ≈62 pt below the
    /// notch for one body line, ≈79 pt for two). Icon canvas 36 pt → the
    /// visible tile is ≈29 pt on the macOS icon grid.
    static let notificationPeek = IslandMetrics(
        titleSize: 16, titleWeight: .semibold, subtitleSize: 14, bodySize: 14, captionSize: 10.5, badgeFontSize: 9.5,
        iconSize: 36, leadingPadding: 12, trailingPadding: 14, iconTextSpacing: 10, lineSpacing: 1,
        captionSpacing: 6, badgeSize: 16, captionMaxWidth: 92,
        contentTopGap: 9, bottomPadding: 15, bottomRadius: 22,
        minWidth: 290, oneLineMaxWidth: 360, multiLineMaxWidth: 390, hardMaxWidth: 400, minimumSideExtension: 52,
        bodyLineLimit: 2, showsSubtitle: false
    )

    /// Hover-dwell disclosure of a notification: same type and icon as the
    /// peek (nothing jumps), more lines and the subtitle.
    static let expanded = IslandMetrics(
        titleSize: 16, titleWeight: .semibold, subtitleSize: 14, bodySize: 14, captionSize: 10.5, badgeFontSize: 9.5,
        iconSize: 36, leadingPadding: 12, trailingPadding: 14, iconTextSpacing: 10, lineSpacing: 1,
        captionSpacing: 6, badgeSize: 16, captionMaxWidth: 110,
        contentTopGap: 9, bottomPadding: 15, bottomRadius: 24,
        minWidth: 320, oneLineMaxWidth: 400, multiLineMaxWidth: 430, hardMaxWidth: 440, minimumSideExtension: 52,
        bodyLineLimit: 6, showsSubtitle: true
    )

    static func forMode(_ mode: IslandPresentationMode) -> IslandMetrics {
        switch mode {
        case .expanded, .dashboard: .expanded
        default: .notificationPeek
        }
    }
}
