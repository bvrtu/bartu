import AppKit
import SwiftUI

/// Geometry of a macOS app icon (Big Sur+ grid): the rounded tile occupies
/// 824 of the 1024 pt canvas, with ~22% continuous corner radius. Drawing
/// our own tiles on the same grid makes them the same optical size as real
/// app icons next to them.
enum AppIconGrid {
    static let tileFraction: CGFloat = 824.0 / 1024.0
    static let cornerFraction: CGFloat = 185.0 / 824.0

    static func tileSide(canvas: CGFloat) -> CGFloat { canvas * tileFraction }
    static func cornerRadius(tile: CGFloat) -> CGFloat { tile * cornerFraction }
}

/// FALLBACK artwork only: a locally drawn stand-in (brand gradient tile +
/// SF Symbol glyph) for a known app that isn't installed, used until — or
/// when — the official App Store icon can't be resolved (offline, lookups
/// disabled, no verified match). Never shown when official artwork exists.
@MainActor
enum KnownAppFallbackArtwork {
    static let canvas: CGFloat = 128

    static func image(for identity: KnownAppIdentity, cache: inout [String: NSImage]) -> NSImage? {
        if let cached = cache[identity.canonicalName] { return cached }
        let image = render(identity)
        cache[identity.canonicalName] = image
        return image
    }

    private static func render(_ identity: KnownAppIdentity) -> NSImage? {
        let renderer = ImageRenderer(content: KnownAppIconTile(identity: identity).frame(width: canvas, height: canvas))
        renderer.scale = 2
        guard let image = renderer.nsImage else { return nil }
        image.size = NSSize(width: canvas, height: canvas)
        return image
    }
}

private struct KnownAppIconTile: View {
    let identity: KnownAppIdentity

    var body: some View {
        GeometryReader { proxy in
            let side = AppIconGrid.tileSide(canvas: proxy.size.width)
            let shape = RoundedRectangle(cornerRadius: AppIconGrid.cornerRadius(tile: side), style: .continuous)
            ZStack {
                shape.fill(LinearGradient(
                    colors: identity.colors.map(Color.init(hex:)),
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ))
                if let glyph = identity.glyphs.first(where: { NSImage(systemSymbolName: $0, accessibilityDescription: nil) != nil }) {
                    Image(systemName: glyph)
                        .font(.system(size: side * 0.46, weight: .semibold))
                        .foregroundStyle(Color(hex: identity.glyphColor))
                } else {
                    Text(String(identity.canonicalName.prefix(1)))
                        .font(.system(size: side * 0.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(Color(hex: identity.glyphColor))
                }
            }
            .frame(width: side, height: side)
            // Hairline edge so light tiles (Gmail) don't dissolve into the text.
            .overlay(shape.strokeBorder(.black.opacity(0.08), lineWidth: 1))
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
    }
}

/// Final fallback when nothing is known about the app: a neutral tile on the
/// app-icon grid with the app's initial.
struct MonogramIconView: View {
    let appName: String
    /// Canvas size (same meaning as a real icon's frame).
    let size: CGFloat

    var body: some View {
        let side = AppIconGrid.tileSide(canvas: size)
        let shape = RoundedRectangle(cornerRadius: AppIconGrid.cornerRadius(tile: side), style: .continuous)
        shape
            .fill(LinearGradient(colors: [Color(white: 0.30), Color(white: 0.21)], startPoint: .top, endPoint: .bottom))
            .overlay(shape.strokeBorder(.white.opacity(0.07), lineWidth: 0.5))
            .overlay {
                if let initial = appName.trimmingCharacters(in: .whitespacesAndNewlines).first {
                    Text(String(initial).uppercased())
                        .font(.system(size: side * 0.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.88))
                } else {
                    Image(systemName: "app.badge")
                        .font(.system(size: side * 0.44, weight: .medium))
                        .foregroundStyle(.white.opacity(0.85))
                }
            }
            .frame(width: side, height: side)
            .frame(width: size, height: size)
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }
}
