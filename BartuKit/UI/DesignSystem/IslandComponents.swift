import AppKit
import Observation
import SwiftUI

// MARK: - Pointer

/// Pointer position inside the island panel, in the hosting view's
/// top-left coordinate space (= SwiftUI `.global`). Fed by the panel's own
/// `.activeAlways` tracking area: SwiftUI's `onHover` is unreliable in a
/// non-activating panel of an inactive app. `nil` when outside.
@MainActor
@Observable
final class IslandPointer {
    var location: CGPoint?
}

extension EnvironmentValues {
    @Entry var islandPointer: IslandPointer?
}

private struct PointerHoverModifier: ViewModifier {
    @Environment(\.islandPointer) private var pointer
    @State private var frame: CGRect = .zero
    let inset: CGFloat
    let onChange: (Bool) -> Void

    func body(content: Content) -> some View {
        let inside = pointer?.location.map { frame.insetBy(dx: -inset, dy: -inset).contains($0) } ?? false
        content
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame = $0 }
            .onChange(of: inside, initial: true) { _, value in onChange(value) }
    }
}

extension View {
    /// Reports whether the pointer is over this view (optionally with a
    /// larger hit area).
    func islandHover(inset: CGFloat = 0, _ onChange: @escaping (Bool) -> Void) -> some View {
        modifier(PointerHoverModifier(inset: inset, onChange: onChange))
    }
}

// MARK: - Progress / scrubber

/// Monochrome progress line that becomes a scrubber when seeking is
/// supported.
///
/// - passive: 2 pt, low contrast
/// - pointer over it: 4 pt, clearer track
/// - dragging: 4 pt + 8 pt thumb, full white
///
/// Click seeks, drag scrubs (the value follows the pointer, `onSeek`
/// fires once on release). Without `onSeek` it is display-only.
struct IslandProgressBar: View {
    /// 0…1
    let progress: Double
    var isEnabled: Bool = true
    var onScrub: ((Double?) -> Void)? = nil
    var onSeek: ((Double) -> Void)? = nil
    /// Fill colour (white, or the artwork accent).
    var tint: Color = .white
    var accessibilityValue: String = ""
    var accessibilityStep: ((Int) -> Void)? = nil

    @State private var isHovered = false
    @State private var dragValue: Double?

    private var interactive: Bool { isEnabled && onSeek != nil }
    private var shown: Double { max(0, min(1, dragValue ?? progress)) }

    var body: some View {
        let height = (interactive && (isHovered || dragValue != nil)) ? IslandProgressStyle.hoverHeight : IslandProgressStyle.passiveHeight
        GeometryReader { proxy in
            let width = proxy.size.width
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(.white.opacity(isHovered || dragValue != nil ? IslandOpacity.trackHover : IslandOpacity.trackPassive))
                    .frame(height: height)
                Capsule()
                    .fill(tint.opacity(dragValue != nil || isHovered ? IslandOpacity.fillActive : IslandOpacity.fillPassive))
                    .frame(width: max(height, shown * width), height: height)
                if interactive, dragValue != nil || isHovered {
                    Circle()
                        .fill(.white)
                        .frame(width: IslandProgressStyle.thumbDiameter, height: IslandProgressStyle.thumbDiameter)
                        .shadow(color: .black.opacity(0.35), radius: 1.5)
                        // Scale before offsetting: scaling after would scale the offset too.
                        .scaleEffect(dragValue != nil ? 1 : 0.75)
                        .offset(x: shown * width - IslandProgressStyle.thumbDiameter / 2)
                        .transition(.opacity.combined(with: .scale(scale: 0.4)))
                }
            }
            .frame(height: IslandProgressStyle.hitHeight)
            .contentShape(Rectangle())
            .gesture(interactive ? scrub(width: width) : nil)
        }
        .frame(height: IslandProgressStyle.hitHeight)
        .islandHover(inset: 2) { isHovered = $0 }
        .animation(IslandMotion.control, value: isHovered)
        .animation(IslandMotion.control, value: dragValue == nil)
        .opacity(isEnabled ? 1 : 0.55)
        .accessibilityElement()
        .accessibilityLabel("Playback position")
        .accessibilityValue(accessibilityValue)
        .accessibilityAddTraits(interactive ? [] : .isStaticText)
        .accessibilityAdjustableAction { direction in
            guard interactive else { return }
            switch direction {
            case .increment: accessibilityStep?(1)
            case .decrement: accessibilityStep?(-1)
            @unknown default: break
            }
        }
    }

    private func scrub(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { value in
                let fraction = max(0, min(1, value.location.x / max(width, 1)))
                dragValue = fraction
                onScrub?(fraction)
            }
            .onEnded { value in
                let fraction = max(0, min(1, value.location.x / max(width, 1)))
                onSeek?(fraction)
                onScrub?(nil)
                // Hold the released value until the new position arrives.
                dragValue = nil
            }
    }
}

// MARK: - Buttons

/// SF Symbol control: small glyph, large hit target, subtle hover disc.
struct IslandIconButton: View {
    let symbol: String
    var glyphSize: CGFloat = IslandControlSize.glyph
    var isEnabled: Bool = true
    var tint: Color = .white
    let label: String
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: glyphSize, weight: .semibold))
                .contentTransition(.symbolEffect(.replace.downUp))
                .foregroundStyle(tint.opacity(isEnabled ? (isHovered ? 1 : 0.9) : IslandOpacity.disabled))
                .frame(width: IslandControlSize.hitTarget, height: IslandControlSize.hitTarget)
                .background(Circle().fill(.white.opacity(isHovered && isEnabled ? IslandOpacity.controlHoverFill : 0)))
                // Visual 28 pt, target 34 pt.
                .contentShape(Circle().inset(by: -IslandControlSize.iconHitSlop))
        }
        .buttonStyle(IslandPressStyle())
        .disabled(!isEnabled)
        .islandHover { isHovered = $0 }
        .animation(IslandMotion.control, value: isHovered)
        .accessibilityLabel(label)
    }
}

/// Press feedback: a slight scale, no system highlight.
struct IslandPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.9 : 1)
            .animation(IslandMotion.control, value: configuration.isPressed)
    }
}

// MARK: - Metadata

/// Tertiary source line: `[iPhone] Instagram`, `Spotify`.
struct IslandSourceLabel: View {
    let name: String?
    var showsIPhoneGlyph: Bool = false
    var isEmphasized: Bool = false
    /// Measured width; truncates before primary text does.
    var width: CGFloat? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 3) {
            if showsIPhoneGlyph {
                Image(systemName: "iphone")
                    .font(.system(size: IslandTypography.metadata.pointSize - 0.5, weight: .medium))
                    .accessibilityLabel("From iPhone")
            }
            if let name {
                Text(name)
                    .font(IslandTypography.font(IslandTypography.metadata))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(width: width, alignment: .trailing)
            }
        }
        .foregroundStyle(.white.opacity(isEmphasized ? IslandOpacity.tertiaryHover : IslandOpacity.tertiary))
        .animation(IslandMotion.control, value: isEmphasized)
    }
}

/// Monospaced time label (`1:03`, `-2:30`).
struct IslandMetadataLabel: View {
    let text: String

    var body: some View {
        Text(text)
            .font(IslandTypography.font(IslandTypography.time))
            .foregroundStyle(.white.opacity(IslandOpacity.secondary))
            .lineLimit(1)
            .fixedSize()
    }

    static func time(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        return total >= 3600
            ? String(format: "%d:%02d:%02d", total / 3600, (total / 60) % 60, total % 60)
            : String(format: "%d:%02d", total / 60, total % 60)
    }
}

/// Tiny count, only for counts > 1.
struct IslandCountBadge: View {
    let count: Int

    var body: some View {
        Text(count > 99 ? "99+" : "\(count)")
            .font(IslandTypography.font(IslandTypography.badge))
            .foregroundStyle(.white.opacity(IslandOpacity.badgeText))
            .padding(.horizontal, count > 9 ? 4 : 0)
            .frame(minWidth: 16, minHeight: 16)
            .background(Capsule(style: .continuous).fill(.white.opacity(IslandOpacity.badgeFill)))
            .accessibilityLabel("\(count) notifications")
    }
}

// MARK: - Artwork

/// Album artwork with a continuous corner and a hairline so dark covers
/// don't dissolve into the black island. Missing art: a neutral tile.
struct IslandArtwork: View {
    let image: NSImage?
    let size: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: IslandRadius.artwork(size), style: .continuous)
        ZStack {
            shape.fill(.white.opacity(IslandOpacity.fallbackTile))
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fill)
                    // A new cover resolves out of a soft blur over the old one,
                    // which melts away: a crossfade, not a cut.
                    .id(ObjectIdentifier(image))
                    .transition(SystemAccessibility.current.reduceMotion ? .opacity : .asymmetric(
                        insertion: .modifier(active: ArtworkSwap(progress: 0), identity: ArtworkSwap(progress: 1)),
                        removal: .modifier(active: ArtworkSwap(progress: 0, leaving: true), identity: ArtworkSwap(progress: 1, leaving: true))))
            } else {
                Image(systemName: "music.note")
                    .font(.system(size: size * 0.42, weight: .medium))
                    .foregroundStyle(.white.opacity(IslandOpacity.tertiary))
            }
        }
        .frame(width: size, height: size)
        .clipShape(shape)
        .overlay(shape.strokeBorder(.white.opacity(IslandOpacity.artworkHairline), lineWidth: 0.5))
        .animation(.easeInOut(duration: 0.45), value: image.map(ObjectIdentifier.init))
        .accessibilityHidden(true)
    }
}

/// Cover swap: the new art sharpens from a blur and settles from slightly
/// large; the old one blurs and dissolves.
private struct ArtworkSwap: ViewModifier {
    let progress: Double
    var leaving = false

    func body(content: Content) -> some View {
        content
            .opacity(progress)
            .blur(radius: (1 - progress) * (leaving ? 6 : 10))
            .scaleEffect(leaving ? 1 - (1 - progress) * 0.06 : 1 + (1 - progress) * 0.12)
    }
}

// MARK: - Compact row

/// Left wing | notch gap | right wing, at notch height.
struct IslandCompactRow<Leading: View, Trailing: View>: View {
    let wingWidth: CGFloat
    let notchSize: CGSize
    @ViewBuilder let leading: Leading
    @ViewBuilder let trailing: Trailing

    var body: some View {
        HStack(spacing: 0) {
            leading.frame(width: wingWidth)
            Color.clear.frame(width: notchSize.width)
            trailing.frame(width: wingWidth)
        }
        .frame(height: notchSize.height)
    }
}

// MARK: - Level

struct IslandLevelBar: View {
    let level: Double

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(IslandOpacity.trackHover))
                Capsule().fill(.white)
                    .frame(width: max(0, min(1, level)) * proxy.size.width)
            }
        }
        .animation(IslandMotion.value, value: level)
    }
}

// MARK: - Playing indicator

/// Three bars. While playing they bounce with repeating Core Animation
/// animations run by the render server: no SwiftUI re-render and no app
/// CPU per frame. Paused: static low bars.
struct IslandPlaybackIndicator: NSViewRepresentable {
    let isPlaying: Bool
    /// Bar colour (white, or the artwork accent).
    var tint: NSColor = .white

    func makeNSView(context: Context) -> BarsView { BarsView() }

    func updateNSView(_ view: BarsView, context: Context) {
        view.isPlaying = isPlaying
        view.tint = tint
    }

    final class BarsView: NSView {
        private static let count = 5
        private let bars = (0..<BarsView.count).map { _ in CALayer() }
        var isPlaying = false {
            didSet { if isPlaying != oldValue { updateAnimations() } }
        }
        var tint: NSColor = .white {
            didSet {
                guard tint != oldValue else { return }
                for bar in bars {
                    bar.backgroundColor = tint.withAlphaComponent(0.95).cgColor
                    bar.shadowColor = tint.cgColor
                }
            }
        }

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            for bar in bars {
                bar.backgroundColor = NSColor.white.withAlphaComponent(0.95).cgColor
                bar.cornerRadius = 1.25
                bar.shadowColor = NSColor.white.cgColor
                bar.shadowOpacity = 0.45
                bar.shadowRadius = 2.5
                bar.shadowOffset = .zero
                layer?.addSublayer(bar)
            }
            setAccessibilityElement(false)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            let width: CGFloat = 2.6, spacing: CGFloat = 1.8
            let total = width * CGFloat(Self.count) + spacing * CGFloat(Self.count - 1)
            for (index, bar) in bars.enumerated() {
                bar.bounds = CGRect(x: 0, y: 0, width: width, height: bounds.height)
                bar.position = CGPoint(x: (bounds.width - total) / 2 + width / 2 + CGFloat(index) * (width + spacing),
                                       y: bounds.midY)
            }
            CATransaction.commit()
            updateAnimations()
        }

        private func updateAnimations() {
            for (index, bar) in bars.enumerated() {
                bar.removeAllAnimations()
                bar.transform = CATransform3DMakeScale(1, 0.34, 1)
                guard isPlaying else { continue }
                // Irregular, non-repeating-looking motion: each bar walks its
                // own path of heights at its own pace (centre bars taller).
                let paths: [[Double]] = [
                    [0.3, 0.55, 0.35, 0.7, 0.4, 0.3],
                    [0.5, 0.85, 0.45, 0.65, 0.9, 0.5],
                    [0.7, 1.0, 0.6, 0.95, 0.55, 0.7],
                    [0.45, 0.75, 0.95, 0.5, 0.8, 0.45],
                    [0.25, 0.45, 0.3, 0.6, 0.35, 0.25],
                ]
                let animation = CAKeyframeAnimation(keyPath: "transform.scale.y")
                animation.values = paths[index % paths.count]
                animation.duration = [1.9, 1.6, 1.35, 1.75, 2.1][index % 5]
                animation.calculationMode = .cubic
                animation.repeatCount = .infinity
                animation.timeOffset = Double(index) * 0.23
                bar.add(animation, forKey: "bounce")
            }
        }
    }
}

// MARK: - Battery

/// Small battery outline with a proportional fill (monochrome; tinted fill
/// only for semantic states such as charging / low).
struct IslandBatteryGlyph: View {
    let level: Double
    var fill: Color = .white

    var body: some View {
        let body = StatusMetrics.batteryWidth - 1.5
        let inner = body - 4
        HStack(spacing: 1) {
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                    .strokeBorder(.white.opacity(0.5), lineWidth: 1)
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(fill)
                    .frame(width: max(1.5, inner * max(0, min(1, level))), height: StatusMetrics.batteryHeight - 4)
                    .offset(x: 2)
            }
            .frame(width: body, height: StatusMetrics.batteryHeight)
            Capsule().fill(.white.opacity(0.5)).frame(width: 1.5, height: 4)
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Scroll

extension EnvironmentValues {
    /// Set by the DEBUG offscreen renderer: `ImageRenderer` can't draw
    /// scroll-view content, so `IslandScroll` lays out statically.
    @Entry var islandStaticLayout = false
}

/// Scroll container for island panels (static when rendered offscreen).
struct IslandScroll<Content: View>: View {
    var axis: Axis.Set = .vertical
    @ViewBuilder let content: Content
    @Environment(\.islandStaticLayout) private var isStatic

    var body: some View {
        if isStatic {
            content.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).clipped()
        } else {
            ScrollView(axis, showsIndicators: false) { content }
        }
    }
}
