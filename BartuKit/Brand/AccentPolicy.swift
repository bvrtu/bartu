import AppKit
import SwiftUI

/// Where color may appear. The island is monochrome by design, like the
/// hardware notch it extends. Color is information, never decoration:
///
/// - **Island chrome** (text, glyphs, controls): white at the design-system
///   opacities. Never the system accent, never a brand color.
/// - **Semantic status**: a fixed, small palette for meaning (charging,
///   warning, error, Focus). Always paired with a glyph or text, so it
///   survives Differentiate Without Color.
/// - **Media**: the current artwork's own accent, only when it reaches 4.5:1
///   contrast on black (`ArtworkPalette.accessible`), else white.
/// - **App windows and overlays** (Settings, onboarding, annotation, element
///   outline): the user's system accent color, like any Mac app.
enum AccentPolicy {
    enum Context: Equatable {
        case islandChrome
        case semantic(StatusContent.Tint)
        case mediaArtwork(PaletteColor?)
        case appWindow
    }

    static func color(_ context: Context) -> Color {
        switch context {
        case .islandChrome:
            return .white
        case .semantic(let tint):
            return semantic(tint)
        case .mediaArtwork(let accent):
            guard let accent else { return .white }
            let safe = ArtworkPalette.accessible(accent)
            return Color(red: safe.red, green: safe.green, blue: safe.blue)
        case .appWindow:
            return .accentColor
        }
    }

    /// The overlay outline (element capture) and other AppKit drawing.
    static var systemAccent: NSColor { .controlAccentColor }

    static func semantic(_ tint: StatusContent.Tint) -> Color {
        guard let color = semanticComponents(tint) else { return .white.opacity(IslandOpacity.primary) }
        return Color(red: color.red, green: color.green, blue: color.blue)
    }

    /// The semantic palette (sRGB, tuned for black; nil = white chrome).
    static func semanticComponents(_ tint: StatusContent.Tint) -> PaletteColor? {
        switch tint {
        case .none: nil
        case .green: PaletteColor(red: 0.30, green: 0.85, blue: 0.45)
        case .orange: PaletteColor(red: 1.0, green: 0.62, blue: 0.2)
        case .red: PaletteColor(red: 1.0, green: 0.36, blue: 0.33)
        case .indigo: PaletteColor(red: 0.55, green: 0.52, blue: 1.0)
        }
    }
}
