import AppKit

/// Geometry of the notch (or a simulated one) on a specific screen.
///
/// All rects are in AppKit global screen coordinates (origin bottom-left of
/// the primary display, y grows upwards).
struct NotchGeometry: Equatable, Sendable {
    enum Kind: String, Sendable {
        /// Real notch reported by the display.
        case physical
        /// No notch; we draw a centered island at the top of the screen.
        case simulated
    }

    let kind: Kind
    let screenFrame: CGRect
    let visibleFrame: CGRect
    /// The (physical or simulated) notch area.
    let notchRect: CGRect
    let backingScaleFactor: CGFloat
    let displayID: CGDirectDisplayID?

    var hasPhysicalNotch: Bool { kind == .physical }
    /// Displays without a notch show a floating, fully rounded pill.
    var isPill: Bool { kind == .simulated }
    /// Vertical offset of the island from the top edge.
    var islandTopInset: CGFloat { isPill ? NotchStyle.pillTopInset : 0 }
    var notchWidth: CGFloat { notchRect.width }
    var notchHeight: CGFloat { notchRect.height }
    var centerX: CGFloat { notchRect.midX }
    var topY: CGFloat { screenFrame.maxY }

    /// Frame of an island of `size` hanging from the top edge, centered on the notch.
    func islandFrame(size: CGSize) -> CGRect {
        CGRect(x: centerX - size.width / 2, y: topY - size.height, width: size.width, height: size.height)
    }

    /// Rounds a value to the nearest device pixel so edges stay crisp on Retina.
    func pixelAligned(_ value: CGFloat) -> CGFloat {
        let scale = max(backingScaleFactor, 1)
        return (value * scale).rounded() / scale
    }
}
