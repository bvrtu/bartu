import AppKit
import SwiftUI

/// The island's single design system. Every module (notifications, media,
/// HUDs, and later timers, shelf …) takes its type, spacing, radii,
/// opacities, control sizes and motion from here — no constants in views.
enum IslandDesign {}

// MARK: - Typography

enum IslandTypography {
    /// Primary line: notification sender, track title in the expanded panel.
    static var title: NSFont { system(16, .semibold) }
    /// Message body.
    static var body: NSFont { system(14, .regular) }
    /// Secondary line (artist, subtitle).
    static var secondary: NSFont { system(13, .regular) }
    /// Compact strip (hovered media): title and artist on one line.
    static var stripTitle: NSFont { system(12.5, .semibold) }
    static var stripSecondary: NSFont { system(12.5, .regular) }
    /// Tertiary metadata: source app, player name.
    static var metadata: NSFont { system(10.5, .medium) }
    /// Times next to progress.
    static var time: NSFont { digits(10, .medium) }
    static var badge: NSFont { digits(9.5, .semibold) }

    static func font(_ font: NSFont) -> Font { Font(font as CTFont) }

    /// The theme's typeface at a size and weight (system by default).
    static func system(_ size: CGFloat, _ weight: NSFont.Weight) -> NSFont {
        themed(size, weight) ?? NSFont.systemFont(ofSize: size, weight: weight)
    }

    static func digits(_ size: CGFloat, _ weight: NSFont.Weight) -> NSFont {
        themed(size, weight) ?? NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
    }

    private static func themed(_ size: CGFloat, _ weight: NSFont.Weight) -> NSFont? {
        switch IslandTheme.current.typeface {
        case .system:
            return nil
        case .monospaced:
            return NSFont.monospacedSystemFont(ofSize: size * 0.94, weight: weight)
        case .rounded:
            let base = NSFont.systemFont(ofSize: size, weight: weight == .regular ? .medium : .bold)
            return base.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: size) } ?? base
        case .pixel:
            return IslandFonts.pixel(size: size * 1.05, weight: weight)
        }
    }
}

// MARK: - Color / opacity (monochrome on black)

/// Text / fill opacities. With Increase Contrast (System Settings ›
/// Accessibility) secondary levels move closer to full white.
enum IslandOpacity {
    private static var contrast: Bool { SystemAccessibility.current.increaseContrast }
    /// Secondary text opacity for a contrast setting (pure; for tests and docs).
    static func secondary(increaseContrast: Bool) -> Double { increaseContrast ? 0.85 : 0.62 }
    static func tertiary(increaseContrast: Bool) -> Double { increaseContrast ? 0.72 : 0.46 }
    static let primary: Double = 0.97
    static var body: Double { contrast ? 0.95 : 0.84 }
    static var secondary: Double { secondary(increaseContrast: contrast) }
    static var tertiary: Double { tertiary(increaseContrast: contrast) }
    static var tertiaryHover: Double { contrast ? 0.85 : 0.6 }
    static var disabled: Double { contrast ? 0.4 : 0.28 }
    static var trackPassive: Double { contrast ? 0.34 : 0.18 }
    static var trackHover: Double { contrast ? 0.42 : 0.26 }
    static let fillPassive: Double = 0.62
    static let fillActive: Double = 1.0
    static let badgeFill: Double = 0.16
    static let badgeText: Double = 0.85
    static let controlHoverFill: Double = 0.12
    static let artworkHairline: Double = 0.08
    static let fallbackTile: Double = 0.1
    static let shadow: Double = 0.18
}

// MARK: - Spacing & sizes

enum IslandSpacing {
    /// Concave flare where the island leaves the top edge.
    static let flare: CGFloat = 10
    /// Gap between the physical notch and content below it.
    static let belowNotch: CGFloat = 8
    static let panelHorizontal: CGFloat = 14
    static let panelBottom: CGFloat = 12
    static let iconToText: CGFloat = 10
    static let lineGap: CGFloat = 1
    static let metadataGap: CGFloat = 6
    static let controlGap: CGFloat = 6
}

enum IslandRadius {
    static let compactBottom: CGFloat = 12
    static let stripBottom: CGFloat = 18
    static let panelBottom: CGFloat = 24
    /// Cards / tiles inside panels.
    static let tile: CGFloat = 12
    /// Continuous corner as a fraction of artwork size (≈ iOS album tiles).
    static func artwork(_ size: CGFloat) -> CGFloat { max(4, size * 0.18) }
}

enum IslandControlSize {
    /// Minimum hit target for any control.
    static let hitTarget: CGFloat = 28
    static let glyph: CGFloat = 13
    static let primaryGlyph: CGFloat = 17
    /// Previous / next in the media panel.
    static let transportGlyph: CGFloat = 16
    /// ±10 s: lighter than the transport glyphs.
    static let secondaryGlyph: CGFloat = 12
    /// Shuffle / repeat / output on the source line.
    static let auxGlyph: CGFloat = 10
    static let auxHitTarget: CGFloat = 20
    /// Invisible extra reach around small controls: glyphs stay compact,
    /// targets reach ~28–34 pt without the layout growing.
    static let auxHitSlop: CGFloat = 4
    static let iconHitSlop: CGFloat = 3
    static let chipHitSlop: CGFloat = 4
    static let closeDisc: CGFloat = 16
}

/// Progress / scrubber geometry.
enum IslandProgressStyle {
    static let passiveHeight: CGFloat = 4
    static let hoverHeight: CGFloat = 6
    static let thumbDiameter: CGFloat = 11
    /// Vertical hit area of the scrubber (much taller than the line).
    static let hitHeight: CGFloat = 16
}

/// Media sizes (island body widths exclude the two flares).
/// Rows of an expanded merged notification.
enum NotificationGroupMetrics {
    static let rowGap: CGFloat = 3
}

/// Footer of an expanded notification.
enum NotificationFooterMetrics {
    static let height: CGFloat = 22
    static let gap: CGFloat = 8
    /// Link chip text cap (the domain is never hidden, only truncated).
    static let linkMaxWidth: CGFloat = 150
    /// Text column width an expanded notification with links / actions needs.
    static let minTextWidthWithExtras: CGFloat = 330
}

enum MediaMetrics {
    static let wingWidth: CGFloat = 40
    static let wingArtwork: CGFloat = 22
    static let stripMinWidth: CGFloat = 330
    static let stripHeightBelowNotch: CGFloat = 50
    static let panelWidth: CGFloat = 430
    static let panelArtwork: CGFloat = 64
    static let panelHeightBelowNotch: CGFloat = 112
    /// Play / pause disc in the panel.
    static let playDisc: CGFloat = 36
    /// Extra height for the synced-lyrics line.
    static let lyricsRow: CGFloat = 30
}

/// Semantic accents for status activities (the island is otherwise
/// monochrome). Muted system hues, never large fills.
/// Semantic status colors (see `AccentPolicy`).
enum IslandTint {
    static func color(_ tint: StatusContent.Tint) -> Color { AccentPolicy.semantic(tint) }
}

enum StatusMetrics {
    static let wingWidth: CGFloat = 80
    static let stripMinWidth: CGFloat = 320
    /// Below the notch: one text row, or a text row + level chips.
    static let stripHeightBelowNotch: CGFloat = 44
    static let stripWithLevelsHeightBelowNotch: CGFloat = 54
    /// A headset connecting: big device glyph + battery rings.
    static let deviceCardHeightBelowNotch: CGFloat = 76
    static let deviceCardMinWidth: CGFloat = 360
    static let deviceGlyph: CGFloat = 54
    static let deviceRing: CGFloat = 40
    static let batteryWidth: CGFloat = 20
    static let batteryHeight: CGFloat = 10
}

/// User-opened dashboard (shelf, clipboard).
enum DashboardMetrics {
    static let width: CGFloat = 480
    static let shelfHeightBelowNotch: CGFloat = 150
    static let clipboardHeightBelowNotch: CGFloat = 300
    static let todayHeightBelowNotch: CGFloat = 320
    static let timersHeightBelowNotch: CGFloat = 270
    static let statsHeightBelowNotch: CGFloat = 290
    static let toolsHeightBelowNotch: CGFloat = 290
    static let tabBarHeight: CGFloat = 26
    static let fileTile: CGFloat = 76
    static let fileIcon: CGFloat = 44
    static let rowHeight: CGFloat = 36
}

enum TimerMetrics {
    /// Wide enough for "1:02:03".
    static let wingWidth: CGFloat = 70
    /// Hovered timer: title + one row of controls below the notch.
    static let stripHeightBelowNotch: CGFloat = 44
    static let controlHeight: CGFloat = 28
}

/// Idle notch presence.
enum IdleMetrics {
    /// Stage 1: extra width per side / extra height below the notch.
    static let approachGrowth = CGSize(width: 5, height: 5)
    static let approachRadius: CGFloat = 13
    static let flare: CGFloat = 6
    /// Stage 2 wings.
    static let glanceWing: CGFloat = 54
}

enum HUDMetrics {
    static let wingWidth: CGFloat = 74
    static let levelWidth: CGFloat = GaugeMetrics.levelWidth
    static let levelHeight: CGFloat = GaugeMetrics.levelHeight
    static let glyph: CGFloat = 14
}

// MARK: - Motion

/// Named motion presets. Small things move fast and firm; large panels
/// slightly slower. Nothing bounces text.
/// Named animations, all from `MotionPreset` (one source of truth, Reduce
/// Motion aware). Small changes fast and firm; panels slower, controlled.
enum IslandMotion {
    private static var reduced: Bool { SystemAccessibility.current.reduceMotion }
    /// Notification peek growing out of the notch.
    static var notificationPeek: Animation { MotionPreset.peekIn.animation }
    /// Hover disclosure (media strip, notification lines).
    static var compactHover: Animation { MotionPreset.hoverReveal.animation }
    /// Deliberate expansion to a full panel.
    static var expandPanel: Animation { MotionPreset.panelOpen.animation }
    /// Any collapse. Critically damped: no overshoot into the bezel.
    static var collapsePanel: Animation { MotionPreset.panelClose.animation }
    /// One activity replacing another in the same shell.
    static var activitySwitch: Animation { MotionPreset.activitySwap.animation }
    /// Volume / brightness wings.
    static var hudPeek: Animation { reduced ? .easeInOut(duration: 0.12) : .spring(response: 0.28, dampingFraction: 0.88) }
    /// Content fade after the shell starts moving.
    static var contentIn: Animation { reduced ? .easeOut(duration: 0.12) : .spring(response: 0.34, dampingFraction: 0.86).delay(0.04) }
    static let contentOut = Animation.easeIn(duration: 0.12)
    /// Small state changes inside a control (hover, press).
    static let control = Animation.easeOut(duration: 0.14)
    /// Values that update (level, text).
    static var value: Animation { reduced ? .easeInOut(duration: 0.12) : .smooth(duration: 0.2) }
    static var idleHover: Animation { MotionPreset.idleHover.animation }
    static var idleLeave: Animation { MotionPreset.idleLeave.animation }
    static var tabMorph: Animation { MotionPreset.tabMorph.animation }
    static var dragMagnet: Animation { MotionPreset.dragMagnet.animation }
    static var dropCommit: Animation { MotionPreset.dropCommit.animation }
    static var mediaTrackChange: Animation { MotionPreset.mediaTrackChange.animation }
    static var notificationMerge: Animation { MotionPreset.notificationMerge.animation }
    static var notificationStack: Animation { MotionPreset.notificationStack.animation }
    static var hudValueChange: Animation { MotionPreset.hudValueChange.animation }
    static var attentionPulse: Animation { MotionPreset.attentionPulse.animation }
    /// Button press (scale 0.97).
    static var press: Animation { reduced ? .easeOut(duration: 0.08) : .spring(response: 0.16, dampingFraction: 0.8) }
    /// Parallax follow (damped).
    static let parallax = Animation.interpolatingSpring(stiffness: 170, damping: 22)
}

/// Pointer interaction timings.
enum IslandTiming {
    /// Rest on a compact activity before the hover disclosure.
    static let hoverDwell: TimeInterval = 0.2
    /// Leaving the island before hover disclosure collapses.
    static let hoverExitGrace: TimeInterval = 0.25
    /// Leaving an expanded panel before it collapses on its own.
    static let expandedExitGrace: TimeInterval = 1.2
    static let openDelay: TimeInterval = 0.034
    static let collapseDuration: TimeInterval = 0.36
}
