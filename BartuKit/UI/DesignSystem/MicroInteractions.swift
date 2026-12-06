import SwiftUI

/// Pointer responsiveness (Settings › Appearance › Interaction feel).
enum InteractionFeel: String, CaseIterable, Identifiable, Codable, Sendable {
    case off, subtle, responsive

    var id: String { rawValue }
    var label: String { rawValue.capitalized }

    /// Multiplier for parallax / magnetic offsets.
    var strength: CGFloat {
        switch self {
        case .off: 0
        case .subtle: 0.6
        case .responsive: 1
        }
    }
}

extension EnvironmentValues {
    @Entry var islandInteractionFeel: InteractionFeel = .subtle
}

// MARK: - Surface style (buttons, tiles, chips, tabs)

/// One interaction language for every clickable surface on the island:
/// normal → hover (slightly brighter fill) → pressed (0.97 scale) →
/// selected / disabled / attention. No big hover blobs.
struct IslandSurfaceStyle: ButtonStyle {
    enum Kind: Equatable {
        /// Card-like tile (Home, shelf items).
        case tile
        /// Small capsule shortcut / filter.
        case chip
        /// Primary action (white capsule, dark text).
        case prominent
        /// Secondary action capsule.
        case capsule
        /// Tab in the dashboard tab bar.
        case tab(selected: Bool)
        /// Needs attention (approval, error).
        case attention
    }

    var kind: Kind
    /// Inner padding / height, for styles that size the label themselves.
    var horizontalPadding: CGFloat = 0
    var height: CGFloat?

    func makeBody(configuration: Configuration) -> some View {
        SurfaceBody(configuration: configuration, kind: kind, horizontalPadding: horizontalPadding, height: height)
    }

    private struct SurfaceBody: View {
        let configuration: Configuration
        let kind: Kind
        let horizontalPadding: CGFloat
        let height: CGFloat?
        @Environment(\.isEnabled) private var isEnabled
        @State private var isHovered = false

        var body: some View {
            configuration.label
                .padding(.horizontal, horizontalPadding)
                .frame(height: height)
                .foregroundStyle(foreground)
                .background(shape.fill(fillStyle))
                // Light from above: a top-lit hairline, fading down the sides.
                .overlay(shape.strokeBorder(rim, lineWidth: 0.7))
                .scaleEffect(kind == .tile && isHovered && !configuration.isPressed ? 1.012 : 1)
                // Chips and tabs are ~22–26 pt tall; the target reaches further.
                .contentShape(Rectangle().inset(by: -IslandControlSize.chipHitSlop))
                .scaleEffect(configuration.isPressed ? 0.97 : 1)
                .opacity(isEnabled ? 1 : IslandOpacity.disabled / 0.5)
                .islandHover { isHovered = $0 && isEnabled }
                .animation(IslandMotion.control, value: isHovered)
                .animation(IslandMotion.press, value: configuration.isPressed)
        }

        private var shape: RoundedRectangle {
            switch kind {
            case .tile: RoundedRectangle(cornerRadius: IslandRadius.tile, style: .continuous)
            default: RoundedRectangle(cornerRadius: 100, style: .continuous)
            }
        }

        private var fill: Color {
            switch kind {
            case .prominent: return .white.opacity(isHovered ? 1 : 0.92)
            case .attention: return IslandTint.color(.orange).opacity(isHovered ? 0.32 : 0.22)
            case .tab(let selected): return .white.opacity(selected ? 0.14 : (isHovered ? 0.06 : 0))
            case .tile: return .white.opacity(isHovered ? 0.09 : 0.06)
            case .chip, .capsule: return .white.opacity(isHovered ? 0.14 : 0.09)
            }
        }

        /// Surfaces are a touch lighter at the top (lit from above).
        private var fillStyle: AnyShapeStyle {
            switch kind {
            case .prominent, .attention: return AnyShapeStyle(fill)
            default: return AnyShapeStyle(LinearGradient(colors: [fill.opacity(1.45), fill.opacity(0.8)],
                                                         startPoint: .top, endPoint: .bottom))
            }
        }

        private var rim: LinearGradient {
            let top: Double
            switch kind {
            case .tile: top = isHovered ? 0.16 : 0.1
            case .chip, .capsule: top = isHovered ? 0.14 : 0.08
            case .tab(let selected): top = selected ? 0.12 : 0
            case .prominent, .attention: top = 0
            }
            return LinearGradient(colors: [.white.opacity(top), .white.opacity(top * 0.15)], startPoint: .top, endPoint: .bottom)
        }

        private var foreground: Color {
            switch kind {
            case .prominent: return .black
            case .tab(let selected): return .white.opacity(selected || isHovered ? IslandOpacity.primary : IslandOpacity.tertiary)
            default: return .white.opacity(isHovered ? IslandOpacity.primary : IslandOpacity.body)
            }
        }
    }
}

// MARK: - Parallax

private struct ParallaxModifier: ViewModifier {
    let maximum: CGFloat
    @Environment(\.islandPointer) private var pointer
    @Environment(\.islandInteractionFeel) private var feel
    @State private var frame: CGRect = .zero

    func body(content: Content) -> some View {
        content
            .offset(offset)
            .animation(IslandMotion.parallax, value: offset)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame = $0 }
    }

    /// Toward the pointer, ≤ `maximum` pt, only while the pointer is over
    /// the island (event-driven: recomputed on mouse moves, nothing else).
    private var offset: CGSize {
        guard feel != .off, MotionPreset.allowsDecorativeMotion, let location = pointer?.location, frame.width > 0 else { return .zero }
        let reach = max(frame.width, 120)
        let dx = (location.x - frame.midX) / reach
        let dy = (location.y - frame.midY) / reach
        let limit = maximum * feel.strength
        return CGSize(width: max(-limit, min(limit, dx * limit * 2)), height: max(-limit, min(limit, dy * limit * 2)))
    }
}

extension View {
    /// Subtle pointer-driven translation (artwork ≤ 1.5 pt, glyphs ≤ 1 pt).
    func islandParallax(_ maximum: CGFloat) -> some View {
        modifier(ParallaxModifier(maximum: maximum))
    }
}
