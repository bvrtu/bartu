import AppKit

/// Window, geometry and behavior constants of the notch panel.
///
/// Visual tokens (type, spacing, radii, opacity, motion, control sizes) live
/// in the design system: `UI/DesignSystem/IslandDesign.swift`, plus the
/// per-mode notification sizes in `IslandMetrics`.
enum NotchStyle {
    // MARK: Window

    /// Level of the notch panel: above the menu bar (`.mainMenu` 24,
    /// `.statusBar` 25), pop-up menus (101) and other notch utilities, and
    /// shown over full-screen apps (`.fullScreenAuxiliary`).
    ///
    /// 500, not `.screenSaver` (1000): measured on macOS 27 with a real
    /// cross-app file drag, windows at 999 and above are never offered as
    /// drag destinations (the drop is refused), while ≤ 500 receive it —
    /// the shelf needs drops. The panel only exists while something is on
    /// screen, so the level never blocks anything when idle.
    static let windowLevel = NSWindow.Level(rawValue: 500)

    /// Transparent room around the island inside the panel so the shadow and
    /// the spring overshoot are never clipped by the window bounds.
    static let panelMargin: CGFloat = 32

    /// Minimum distance between the island and the screen edges.
    static let screenEdgeMargin: CGFloat = 24

    // MARK: Island shape

    /// Radius of the concave "flare" where the island meets the top bezel.
    static var topFlareRadius: CGFloat { IslandSpacing.flare }
    /// Upper bound for the collapsed (notch-sized) bottom radius; the real
    /// value is derived from the notch height.
    static let collapsedBottomRadiusMax: CGFloat = 10

    // MARK: Shadow (barely there: keeps the island legible over bright
    // windows without detaching it from the notch)

    static let shadowRadius: CGFloat = 10
    static let shadowYOffset: CGFloat = 3

    // MARK: Simulated island (displays without a notch)

    static let simulatedNotchWidth: CGFloat = 180
    static let simulatedNotchHeightFallback: CGFloat = 24
    /// Header row of the floating pill on displays without a notch
    /// (MacBook notch height, so wings look the same everywhere).
    static let pillHeaderHeight: CGFloat = 32
    /// Gap between the screen's top edge and the floating pill.
    static let pillTopInset: CGFloat = 6

    // MARK: Behaviour

    static let maxQueueSize = 10
    /// How long a fingerprint stays "seen" after the banner was last visible.
    static let deduplicationTTL: TimeInterval = 10
    /// When the pointer leaves the island, it stays at least this long.
    static let minimumResumeDuration: TimeInterval = 1.5
    /// "Until hovered and exited" mode: delay after the pointer leaves.
    static let hoverExitGrace: TimeInterval = 1.0
    /// "Until hovered and exited" mode still advances when others are waiting.
    static let stickyFallbackDuration: TimeInterval = 8
    /// Trackpad scroll distance for a swipe (vertical; horizontal needs 1.5×).
    static let swipeDismissThreshold: CGFloat = 24
}
