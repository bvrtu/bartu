import AppKit
import SwiftUI

/// Media presentation settings the island views read.
struct MediaDisplayOptions: Equatable, Sendable {
    var skipButtons = false
    var appearance: ArtworkAppearance = .pureBlack
    var visualizer: VisualizerStyle = .off
}

/// Real audio levels beside the notch: five bars, or a smooth wave.
struct IslandLevelsView: View {
    let levels: [Float]
    let style: VisualizerStyle
    var tint: Color = .white

    @Environment(\.islandStaticLayout) private var isStatic

    /// Bars mirror around the middle (bass in the centre, treble at both
    /// edges): five bars from bass, mids and highs, symmetric like one shape.
    static func mirrored(_ levels: [Float]) -> [Float] {
        guard levels.count >= 3 else { return levels }
        let third = levels.count / 3
        func mean(_ range: Range<Int>) -> Float {
            let slice = levels[range]
            return slice.reduce(0, +) / Float(max(1, slice.count))
        }
        let bass = mean(0..<max(1, third)), mids = mean(third..<max(third + 1, 2 * third)), highs = mean(2 * third..<levels.count)
        return [highs, mids, bass, mids, highs]
    }

    var body: some View {
        Group {
            switch style {
            case .bars, .off: bars
            case .wave: wave
            }
        }
        .accessibilityHidden(true)
    }

    private var bars: some View {
        Canvas { context, size in
            let bars = Self.mirrored(levels)
            let count = max(1, bars.count)
            let gap: CGFloat = 1.6
            let width = (size.width - gap * CGFloat(count - 1)) / CGFloat(count)
            context.addFilter(.shadow(color: tint.opacity(0.6), radius: 2.5))
            for (slot, value) in bars.enumerated() {
                let level = CGFloat(value)
                let height = max(width, level * size.height)
                let rect = CGRect(x: CGFloat(slot) * (width + gap), y: (size.height - height) / 2, width: width, height: height)
                // Louder bars are brighter; tips fade slightly.
                let shading = GraphicsContext.Shading.linearGradient(
                    Gradient(colors: [tint.opacity(0.55 + 0.3 * level), tint, tint.opacity(0.55 + 0.3 * level)]),
                    startPoint: CGPoint(x: rect.midX, y: rect.minY), endPoint: CGPoint(x: rect.midX, y: rect.maxY))
                context.fill(Path(roundedRect: rect, cornerRadius: width / 2), with: shading)
            }
        }
        .animation(.spring(response: 0.12, dampingFraction: 0.72), value: levels)
    }

    /// Three layered waves (bass, mids, treble) whose height follows the
    /// music, tapering to nothing at both ends.
    private var wave: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: isStatic)) { timeline in
            let phase = isStatic ? 0 : timeline.date.timeIntervalSinceReferenceDate
            Canvas { context, size in
                let third = max(1, levels.count / 3)
                func energy(_ range: Range<Int>) -> CGFloat {
                    let slice = levels[min(range.lowerBound, levels.count)..<min(range.upperBound, levels.count)]
                    return slice.isEmpty ? 0 : CGFloat(slice.reduce(0, +) / Float(slice.count))
                }
                let layers: [(amp: CGFloat, freq: Double, speed: Double, opacity: Double, width: CGFloat)] = [
                    (energy(0..<third), 1.1, 2.6, 0.35, 1.4),
                    (energy(third..<2 * third), 1.7, -3.4, 0.55, 1.4),
                    (energy(2 * third..<levels.count), 2.3, 4.2, 1.0, 1.8),
                ]
                context.addFilter(.shadow(color: tint.opacity(0.6), radius: 2.5))
                let mid = size.height / 2
                for layer in layers {
                    var path = Path()
                    let steps = 28
                    for step in 0...steps {
                        let x = CGFloat(step) / CGFloat(steps)
                        let envelope = sin(.pi * x) // tapered ends
                        let y = mid + sin(2 * .pi * (layer.freq * Double(x)) + phase * layer.speed)
                            * Double(envelope * max(0.08, layer.amp) * mid * 0.95)
                        let point = CGPoint(x: x * size.width, y: y)
                        step == 0 ? path.move(to: point) : path.addLine(to: point)
                    }
                    context.stroke(path, with: .color(tint.opacity(layer.opacity)),
                                   style: StrokeStyle(lineWidth: layer.width, lineCap: .round, lineJoin: .round))
                }
            }
        }
        .animation(.easeOut(duration: 0.1), value: levels)
    }
}

extension EnvironmentValues {
    @Entry var islandMediaOptions = MediaDisplayOptions()
}

/// Small toggle on the media source line (shuffle, repeat).
struct MediaAuxButton: View {
    let symbol: String
    let isActive: Bool
    var tint: Color = .white
    let label: String
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: IslandControlSize.auxGlyph, weight: .semibold))
                .contentTransition(.symbolEffect(.replace))
                .foregroundStyle(isActive ? tint.opacity(IslandOpacity.primary) : .white.opacity(isHovered ? IslandOpacity.secondary : IslandOpacity.tertiary))
                .overlay(alignment: .bottom) {
                    // Differentiate Without Color: "on" is also a mark, not only a tint.
                    if isActive, SystemAccessibility.current.differentiateWithoutColor {
                        Circle().fill(tint).frame(width: 3, height: 3).offset(y: 5)
                    }
                }
                .frame(width: IslandControlSize.auxHitTarget, height: IslandControlSize.auxHitTarget)
                .background(Circle().fill(.white.opacity(isHovered ? IslandOpacity.controlHoverFill : 0)))
                // Visual 20 pt, target 28 pt.
                .contentShape(Circle().inset(by: -IslandControlSize.auxHitSlop))
        }
        .buttonStyle(IslandPressStyle())
        .islandHover { isHovered = $0 }
        .animation(IslandMotion.control, value: isHovered)
        .animation(IslandMotion.control, value: isActive)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }
}

/// Output-device picker: shown only when there is more than one output.
/// The list is read when the island opens and when the menu opens — never
/// polled. A native menu keeps the island open while it is up.
struct AudioOutputPicker: View {
    var onMenu: (Bool) -> Void = { _ in }

    @State private var outputs: [AudioOutput] = []

    private var current: AudioOutput? { outputs.first(where: \.isDefault) }

    var body: some View {
        ZStack {
            if outputs.count > 1 {
                MediaAuxButton(symbol: current?.symbol ?? "hifispeaker", isActive: false,
                               label: "Audio output: \(current?.name ?? "unknown")") { showMenu() }
            }
        }
        .onAppear { outputs = AudioOutputs.list() }
    }

    private func showMenu() {
        outputs = AudioOutputs.list()
        let menu = NSMenu()
        menu.autoenablesItems = false
        let header = NSMenuItem(title: String(localized: "Output"), action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        var targets: [MenuAction] = []
        for output in outputs {
            let target = MenuAction { AudioOutputs.setDefaultOutput(output.id) }
            targets.append(target)
            let item = NSMenuItem(title: output.name, action: #selector(MenuAction.run), keyEquivalent: "")
            item.target = target
            item.state = output.isDefault ? .on : .off
            item.image = NSImage(systemSymbolName: output.symbol, accessibilityDescription: nil)
            menu.addItem(item)
        }
        onMenu(true)
        // Synchronous: returns when the menu closes.
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
        withExtendedLifetime(targets) {}
        onMenu(false)
        outputs = AudioOutputs.list()
    }
}

/// Closure target for native menu items.
final class MenuAction: NSObject {
    private let handler: () -> Void
    init(_ handler: @escaping () -> Void) { self.handler = handler }
    @objc func run() { handler() }
}
