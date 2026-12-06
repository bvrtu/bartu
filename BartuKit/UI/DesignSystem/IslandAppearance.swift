import AppKit
import SwiftUI

/// The island's surface (Settings › Appearance). Every mode keeps a pure
/// black "bridge" over the physical notch, so the island still reads as
/// one piece with the hardware; only the part below the notch changes.
enum IslandAppearance: String, CaseIterable, Identifiable, Sendable {
    case classicBlack, softBlack, liquidGlass, mediaAccent

    var id: String { rawValue }

    var title: String {
        switch self {
        case .classicBlack: "Classic Black"
        case .softBlack: "Soft Black"
        case .liquidGlass: "Liquid Glass"
        case .mediaAccent: "Media Accent"
        }
    }

    /// What is actually drawn: no translucency with Reduce Transparency.
    func effective(reduceTransparency: Bool) -> IslandAppearance {
        self == .liquidGlass && reduceTransparency ? .softBlack : self
    }

    var detail: String {
        switch self {
        case .classicBlack: "Pure black, one with the notch."
        case .softBlack: "A lifted charcoal below the notch — easier on OLED-like contrast."
        case .liquidGlass: "Real translucent material below the notch; the desktop shows through, blurred."
        case .mediaAccent: "Black, with a faint wash of the artwork's colour while music is shown."
        }
    }
}

/// Fill of the island shell (clipped to its shape by the caller).
struct IslandShellFill: View {
    let appearance: IslandAppearance
    /// Height kept pure black at the top (the notch); 0 on notchless pills.
    let bridgeHeight: CGFloat
    /// Artwork accent for Media Accent (nil = not showing music).
    var accent: NSColor?

    var body: some View {
        ZStack(alignment: .top) {
            surface
            if bridgeHeight > 0, effectiveAppearance != .classicBlack {
                // The bridge: black over the notch, fading into the surface.
                VStack(spacing: 0) {
                    Color.black.frame(height: bridgeHeight)
                    LinearGradient(colors: [.black, .black.opacity(0)], startPoint: .top, endPoint: .bottom)
                        .frame(height: 10)
                }
                .allowsHitTesting(false)
            }
        }
    }

    /// Reduce Transparency: glass becomes the opaque Soft Black.
    private var effectiveAppearance: IslandAppearance {
        appearance.effective(reduceTransparency: SystemAccessibility.current.reduceTransparency)
    }

    @ViewBuilder
    private var surface: some View {
        switch effectiveAppearance {
        case .classicBlack:
            Color.black
        case .softBlack:
            Color(white: 0.085)
        case .liquidGlass:
            ZStack {
                IslandMaterial()
                // Keeps white text legible over bright wallpapers.
                Color.black.opacity(0.32)
            }
        case .mediaAccent:
            ZStack {
                Color.black
                if let accent {
                    LinearGradient(colors: [Color(nsColor: accent).opacity(0), Color(nsColor: accent).opacity(0.22)],
                                   startPoint: .top, endPoint: .bottom)
                        .transition(.opacity)
                }
            }
            .animation(IslandMotion.mediaTrackChange, value: accent)
        }
    }
}

/// Behind-window blur (the system material; no custom blur shaders).
struct IslandMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        view.isEmphasized = false
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}
