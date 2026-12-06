import SwiftUI

// Level, battery and ring gauges: the island's "instrument" language.
// Thick, rounded, softly lit fills on black — one object that moves when
// its value moves (spring fill, brief glow), never decoration that loops.

enum GaugeMetrics {
    /// Compact HUD capsule (volume / brightness).
    static let levelWidth: CGFloat = 46
    static let levelHeight: CGFloat = 6
    /// Battery glyph in a wing.
    static let batteryWidth: CGFloat = 25
    static let batteryHeight: CGFloat = 12
    /// Ring gauges (earbuds, case).
    static let ring: CGFloat = 28
    static let ringLine: CGFloat = 3.2
    /// Battery level at or below which a gauge turns red.
    static let lowThreshold: Double = 0.2
}

extension IslandMotion {
    /// A level following its value: quick, with a hint of give.
    static var levelFill: Animation {
        SystemAccessibility.current.reduceMotion ? .easeOut(duration: 0.12) : .spring(response: 0.3, dampingFraction: 0.74)
    }
    /// A notification's app icon landing in the island.
    static var iconLand: Animation {
        SystemAccessibility.current.reduceMotion ? .easeOut(duration: 0.12) : .spring(response: 0.42, dampingFraction: 0.6).delay(0.05)
    }
    /// Rings sweeping to their value when a device appears.
    static var gaugeReveal: Animation {
        SystemAccessibility.current.reduceMotion ? .easeOut(duration: 0.15) : .spring(response: 0.7, dampingFraction: 0.82)
    }
}

/// Semantic colour of a battery level: red when low, else the given tint.
enum GaugeTint {
    static func battery(_ level: Double, normal: Color = .white) -> Color {
        level <= GaugeMetrics.lowThreshold ? IslandTint.color(.red) : normal
    }
}

// MARK: - Capsule level

/// Thick capsule level with a lit fill. The fill springs to new values and
/// glows briefly while it moves, so a key press reads as physical.
struct IslandLevelCapsule: View {
    let level: Double
    var tint: Color = .white
    /// Muted / unavailable: the fill steps back.
    var isDimmed = false

    @State private var glow = false

    private var clamped: Double { max(0, min(1, level)) }

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let height = proxy.size.height
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(.white.opacity(0.16))
                Capsule()
                    .fill(LinearGradient(colors: [tint.opacity(isDimmed ? 0.35 : 0.78), tint.opacity(isDimmed ? 0.35 : 1)],
                                         startPoint: .leading, endPoint: .trailing))
                    .frame(width: clamped > 0 ? max(height, clamped * width) : 0)
                    .shadow(color: tint.opacity(isDimmed ? 0 : (glow ? 0.75 : 0.35)), radius: glow ? 5 : 3)
            }
        }
        .animation(IslandMotion.levelFill, value: clamped)
        .animation(IslandMotion.levelFill, value: isDimmed)
        .onChange(of: clamped) { _, _ in
            withAnimation(.easeOut(duration: 0.08)) { glow = true }
            withAnimation(.easeOut(duration: 0.5).delay(0.12)) { glow = false }
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Battery

/// Battery glyph: rounded body, lit gradient fill, terminal nub. Charging
/// adds a soft glow in the fill colour.
struct IslandBatteryIcon: View {
    let level: Double
    var tint: Color = .white
    var isCharging = false
    var width: CGFloat = GaugeMetrics.batteryWidth
    var height: CGFloat = GaugeMetrics.batteryHeight

    @Environment(\.islandStaticLayout) private var isStatic
    @State private var sweep: CGFloat = -1

    var body: some View {
        let inset: CGFloat = 2
        let inner = width - 2 * inset
        let fill = max(0, min(1, level))
        HStack(spacing: 1.2) {
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: height * 0.32, style: .continuous)
                    .strokeBorder(.white.opacity(0.38), lineWidth: 1.1)
                RoundedRectangle(cornerRadius: height * 0.2, style: .continuous)
                    .fill(LinearGradient(colors: [tint.opacity(0.85), tint], startPoint: .top, endPoint: .bottom))
                    .frame(width: max(2, inner * fill), height: height - 2 * inset)
                    .overlay {
                        // Charging: a light sweep running through the fill.
                        if isCharging, !isStatic {
                            GeometryReader { proxy in
                                LinearGradient(colors: [.clear, .white.opacity(0.75), .clear],
                                               startPoint: .leading, endPoint: .trailing)
                                    .frame(width: proxy.size.width * 0.6)
                                    .offset(x: sweep * proxy.size.width)
                            }
                            .mask(RoundedRectangle(cornerRadius: height * 0.2, style: .continuous))
                            .allowsHitTesting(false)
                        }
                    }
                    .offset(x: inset)
                    .shadow(color: tint.opacity(isCharging ? 0.7 : 0), radius: 4)
            }
            .frame(width: width, height: height)
            UnevenRoundedRectangle(topLeadingRadius: 0, bottomLeadingRadius: 0, bottomTrailingRadius: 1.5,
                                   topTrailingRadius: 1.5, style: .continuous)
                .fill(.white.opacity(0.38))
                .frame(width: 1.8, height: height * 0.38)
        }
        .animation(IslandMotion.levelFill, value: fill)
        .onAppear {
            guard isCharging, !isStatic, !SystemAccessibility.current.reduceMotion else { return }
            withAnimation(.easeInOut(duration: 1.3).delay(0.25).repeatForever(autoreverses: false)) { sweep = 1.2 }
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Ring

/// Circular battery gauge: a thick arc with a round cap, the percentage
/// inside, a short label under it. Sweeps in from empty when it appears.
struct IslandRingGauge: View {
    let level: Double
    let label: String
    var size: CGFloat = GaugeMetrics.ring

    @Environment(\.islandStaticLayout) private var isStatic
    @State private var shown: Double = 0

    private var value: Double { max(0, min(1, level)) }
    private var tint: Color { value <= GaugeMetrics.lowThreshold ? IslandTint.color(.red) : IslandTint.color(.green) }

    var body: some View {
        VStack(spacing: 3) {
            ZStack {
                Circle()
                    .stroke(.white.opacity(0.13), lineWidth: GaugeMetrics.ringLine)
                Circle()
                    .trim(from: 0, to: isStatic ? value : shown)
                    .stroke(tint, style: StrokeStyle(lineWidth: GaugeMetrics.ringLine, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .shadow(color: tint.opacity(0.45), radius: 3)
                Text(StatusFormat.percentNumber(value))
                    .font(.system(size: size * 0.31, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(.white.opacity(IslandOpacity.primary))
                    .contentTransition(.numericText())
            }
            .frame(width: size, height: size)
            if !label.isEmpty {
                Text(label)
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.white.opacity(IslandOpacity.tertiary))
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .onAppear {
            guard !isStatic else { return }
            withAnimation(IslandMotion.gaugeReveal.delay(0.08)) { shown = value }
        }
        .onChange(of: value) { _, new in withAnimation(IslandMotion.levelFill) { shown = new } }
        .accessibilityHidden(true)
    }
}

extension AnyTransition {
    /// Activity content arriving / leaving: blur ↔ sharp with a slight
    /// scale from the notch. Plain fade with Reduce Motion.
    static var islandContent: AnyTransition {
        if SystemAccessibility.current.reduceMotion { return .opacity }
        return .asymmetric(
            insertion: .modifier(active: IslandContentEffect(progress: 0), identity: IslandContentEffect(progress: 1))
                .animation(IslandMotion.contentIn),
            removal: .opacity.animation(IslandMotion.contentOut)
        )
    }
}

private struct IslandContentEffect: ViewModifier {
    let progress: Double
    func body(content: Content) -> some View {
        content
            .opacity(progress)
            .blur(radius: (1 - progress) * 8)
            .scaleEffect(0.94 + 0.06 * progress, anchor: .top)
    }
}

// MARK: - Countdown

/// Hairline under a notification that drains until it closes itself. Stops
/// (disappears) while the pointer holds the notification.
struct IslandCountdownLine: View {
    let window: ClosedRange<Date>
    var tint: Color = .white
    @State private var remaining: Double = 1

    var body: some View {
        GeometryReader { proxy in
            Capsule()
                .fill(tint.opacity(0.55))
                .frame(width: proxy.size.width * remaining)
                .frame(maxWidth: .infinity)
                .shadow(color: tint.opacity(0.5), radius: 2)
        }
        .id(window.upperBound)
        .onAppear(perform: run)
        .onChange(of: window) { _, _ in run() }
        .accessibilityHidden(true)
    }

    private func run() {
        let total = max(0.01, window.upperBound.timeIntervalSince(window.lowerBound))
        let left = max(0, window.upperBound.timeIntervalSinceNow)
        remaining = min(1, left / total)
        withAnimation(.linear(duration: left)) { remaining = 0 }
    }
}

// MARK: - Marquee

/// One line that fits as-is, or — when longer than its space — rests, glides
/// to its end, rests, and comes back. Edges fade instead of cutting.
/// Offscreen renders and Reduce Motion: plain truncation.
struct IslandMarqueeText: View {
    let text: String
    let font: Font
    var color: Color = .white
    /// Points per second.
    var speed: CGFloat = 28

    @Environment(\.islandStaticLayout) private var isStatic
    @State private var textWidth: CGFloat = 0
    @State private var offset: CGFloat = 0

    var body: some View {
        GeometryReader { proxy in
            let overflow = textWidth - proxy.size.width
            let scrolls = overflow > 2 && !isStatic && !SystemAccessibility.current.reduceMotion
            ZStack(alignment: .leading) {
                if scrolls {
                    label.fixedSize()
                        .offset(x: offset)
                        .task(id: text + "\(Int(proxy.size.width))") { await run(overflow: overflow) }
                } else {
                    label.lineLimit(1).truncationMode(.tail)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .leading)
            .mask(
                LinearGradient(stops: [.init(color: scrolls && offset < 0 ? .clear : .black, location: 0),
                                       .init(color: .black, location: scrolls ? 0.06 : 0),
                                       .init(color: .black, location: scrolls ? 0.94 : 1),
                                       .init(color: scrolls && offset > -overflow ? .clear : .black, location: 1)],
                               startPoint: .leading, endPoint: .trailing)
            )
            .clipped()
        }
        .frame(height: lineHeight)
        .background(label.fixedSize().hidden().onGeometryChange(for: CGFloat.self) { $0.size.width } action: { textWidth = $0 })
        .accessibilityLabel(text)
    }

    private var lineHeight: CGFloat? { nil }

    private var label: some View {
        Text(text).font(font).foregroundStyle(color)
    }

    private func run(overflow: CGFloat) async {
        offset = 0
        let travel = Double(overflow + 8) / Double(speed)
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(2.2))
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: travel)) { offset = -(overflow + 8) }
            try? await Task.sleep(for: .seconds(travel + 1.6))
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.6)) { offset = 0 }
            try? await Task.sleep(for: .seconds(0.6))
        }
    }
}

// MARK: - Card

/// Static card surface for dashboard panels: lit from above (lighter top,
/// a top-lit hairline), optionally washed with a semantic colour.
struct IslandCard: View {
    var radius: CGFloat = 14
    var tint: Color? = nil

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        ZStack {
            shape.fill(LinearGradient(colors: [.white.opacity(0.085), .white.opacity(0.045)], startPoint: .top, endPoint: .bottom))
            if let tint {
                shape.fill(RadialGradient(colors: [tint.opacity(0.22), tint.opacity(0.05), .clear],
                                          center: .topLeading, startRadius: 2, endRadius: 220))
            }
            shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.11), .white.opacity(0.015)],
                                              startPoint: .top, endPoint: .bottom), lineWidth: 0.7)
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Lit capsule

extension View {
    /// Capsule button surface lit from above (lighter top, top-lit hairline).
    func islandLitCapsule(_ level: Double = 0.1) -> some View {
        background(Capsule().fill(LinearGradient(colors: [.white.opacity(level * 1.4), .white.opacity(level * 0.7)],
                                                 startPoint: .top, endPoint: .bottom)))
            .overlay(Capsule().strokeBorder(LinearGradient(colors: [.white.opacity(level * 1.2), .clear],
                                                           startPoint: .top, endPoint: .bottom), lineWidth: 0.7))
    }
}

// MARK: - Arrival pulse

/// The island's "knock" when a notification lands: a quick swell from
/// the bezel and settle, with a flash of the app's colour on the rim.
struct IslandArrivalPulse: ViewModifier {
    let trigger: UUID?
    let tint: Color
    @Environment(\.islandStaticLayout) private var isStatic
    /// Only a new arrival knocks; going back to nil (dismissal) does not.
    @State private var landed: UUID?

    struct Value { var scale: CGFloat = 1; var glow: Double = 0 }

    func body(content: Content) -> some View {
        if isStatic || SystemAccessibility.current.reduceMotion {
            content
        } else {
            content
                .onChange(of: trigger) { _, new in if let new { landed = new } }
                .keyframeAnimator(initialValue: Value(), trigger: landed) { view, value in
                view
                    .scaleEffect(x: 1 + (value.scale - 1) * 0.55, y: value.scale, anchor: .top)
                    .shadow(color: tint.opacity(0.55 * value.glow), radius: 14 * value.glow, y: 4)
            } keyframes: { _ in
                KeyframeTrack(\.scale) {
                    SpringKeyframe(1.05, duration: 0.14, spring: .snappy)
                    SpringKeyframe(0.99, duration: 0.18, spring: .snappy)
                    SpringKeyframe(1, duration: 0.3, spring: .smooth)
                }
                KeyframeTrack(\.glow) {
                    LinearKeyframe(1, duration: 0.12)
                    CubicKeyframe(0, duration: 0.9)
                }
            }
        }
    }
}

// MARK: - Energy sweep

/// One pass of light across a surface: "power is flowing in".
struct IslandEnergySweep: View {
    let tint: Color
    var delay: Double = 0.15
    @Environment(\.islandStaticLayout) private var isStatic
    @State private var progress: CGFloat = -0.3

    var body: some View {
        GeometryReader { proxy in
            if !isStatic && !SystemAccessibility.current.reduceMotion {
                LinearGradient(colors: [.clear, tint.opacity(0.55), .white.opacity(0.5), tint.opacity(0.55), .clear],
                               startPoint: .leading, endPoint: .trailing)
                    .frame(width: proxy.size.width * 0.32)
                    .blur(radius: 6)
                    .offset(x: proxy.size.width * progress)
                    .opacity(progress >= 1.1 ? 0 : 1)
                    .onAppear {
                        withAnimation(.easeInOut(duration: 0.95).delay(delay)) { progress = 1.15 }
                    }
            }
        }
        .blendMode(.plusLighter)
        .allowsHitTesting(false)
    }
}

// MARK: - Stagger

extension View {
    /// Cards arrive one after another (opacity + a short rise), not at once.
    func islandStagger(_ index: Int, step: Double = 0.045) -> some View {
        modifier(IslandStagger(index: index, step: step))
    }
}

private struct IslandStagger: ViewModifier {
    let index: Int
    let step: Double
    @Environment(\.islandStaticLayout) private var isStatic
    @State private var shown = false

    func body(content: Content) -> some View {
        let visible = shown || isStatic || SystemAccessibility.current.reduceMotion
        content
            .opacity(visible ? 1 : 0)
            .offset(y: visible ? 0 : 8)
            .scaleEffect(visible ? 1 : 0.97)
            .onAppear {
                withAnimation(.spring(response: 0.42, dampingFraction: 0.8).delay(0.06 + Double(index) * step)) { shown = true }
            }
    }
}
