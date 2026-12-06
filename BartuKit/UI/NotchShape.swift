import SwiftUI

/// Outline of the island: flat top edge flush with the bezel, concave
/// "flares" where it leaves the top edge, straight sides and large rounded
/// bottom corners.
///
///     ╭─╮                      ╭─╮   ← flares (radius `flareRadius`)
///       │                      │
///       ╰──────────────────────╯     ← bottom corners (`bottomRadius`)
///
/// With `flareRadius == 0` and a small `bottomRadius` it matches the
/// physical notch, which is what the island collapses into.
struct NotchShape: Shape {
    var flareRadius: CGFloat
    var bottomRadius: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(flareRadius, bottomRadius) }
        set {
            flareRadius = newValue.first
            bottomRadius = newValue.second
        }
    }

    /// Control-point factor that turns a cubic Bézier into a quarter circle.
    private static let circleFactor: CGFloat = 0.5523

    func path(in rect: CGRect) -> Path {
        let flare = max(0, min(flareRadius, rect.width / 4, rect.height / 2))
        let bodyMinX = rect.minX + flare
        let bodyMaxX = rect.maxX - flare
        let radius = max(0, min(bottomRadius, (bodyMaxX - bodyMinX) / 2, rect.height - flare))
        let k = Self.circleFactor

        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))

        // Top-left flare: concave quarter curve from the bezel into the side.
        path.addCurve(
            to: CGPoint(x: bodyMinX, y: rect.minY + flare),
            control1: CGPoint(x: rect.minX + flare * k, y: rect.minY),
            control2: CGPoint(x: bodyMinX, y: rect.minY + flare * (1 - k))
        )
        path.addLine(to: CGPoint(x: bodyMinX, y: rect.maxY - radius))

        // Bottom-left corner.
        path.addCurve(
            to: CGPoint(x: bodyMinX + radius, y: rect.maxY),
            control1: CGPoint(x: bodyMinX, y: rect.maxY - radius * (1 - k)),
            control2: CGPoint(x: bodyMinX + radius * (1 - k), y: rect.maxY)
        )
        path.addLine(to: CGPoint(x: bodyMaxX - radius, y: rect.maxY))

        // Bottom-right corner.
        path.addCurve(
            to: CGPoint(x: bodyMaxX, y: rect.maxY - radius),
            control1: CGPoint(x: bodyMaxX - radius * (1 - k), y: rect.maxY),
            control2: CGPoint(x: bodyMaxX, y: rect.maxY - radius * (1 - k))
        )
        path.addLine(to: CGPoint(x: bodyMaxX, y: rect.minY + flare))

        // Top-right flare.
        path.addCurve(
            to: CGPoint(x: rect.maxX, y: rect.minY),
            control1: CGPoint(x: bodyMaxX, y: rect.minY + flare * (1 - k)),
            control2: CGPoint(x: rect.maxX - flare * k, y: rect.minY)
        )
        path.closeSubpath()
        return path
    }
}
