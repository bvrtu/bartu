import SwiftUI

/// The island's overall look (Settings › Appearance › Theme). Independent
/// of the surface (`IslandAppearance`): a theme sets the type, the colour
/// of the content and a living layer drawn inside the open island.
enum IslandTheme: String, CaseIterable, Identifiable, Sendable {
    case standard, ascii, terminal, neon

    var id: String { rawValue }

    var title: String {
        switch self {
        case .standard: "Standard"
        case .ascii: "ASCII"
        case .terminal: "Terminal"
        case .neon: "Neon"
        }
    }

    var detail: String {
        switch self {
        case .standard: "Clean system type on black."
        case .ascii: "Monospaced type over a slowly moving field of ASCII characters."
        case .terminal: "Green phosphor, scanlines and falling characters, like an old terminal."
        case .neon: "A glowing edge of colour that slowly travels around the island."
        }
    }

    /// Everything in monospaced type.
    var isMonospaced: Bool { self == .ascii || self == .terminal }

    /// Phosphor colour content is tinted with (nil: untinted).
    var tint: Color? { self == .terminal ? IslandThemePalette.phosphor : nil }

    /// The theme in effect while the island draws (read by the typography).
    nonisolated(unsafe) static var current: IslandTheme = .standard
}

enum IslandThemePalette {
    static let phosphor = Color(red: 0.42, green: 1.0, blue: 0.55)
    static let neon: [Color] = [
        Color(red: 1.0, green: 0.25, blue: 0.75), Color(red: 0.45, green: 0.35, blue: 1.0),
        Color(red: 0.2, green: 0.85, blue: 1.0), Color(red: 0.45, green: 1.0, blue: 0.6),
        Color(red: 1.0, green: 0.25, blue: 0.75),
    ]
}

/// Content styling for a theme (type design and tint).
struct IslandThemeContent: ViewModifier {
    let theme: IslandTheme

    func body(content: Content) -> some View {
        let styled = content.fontDesign(theme.isMonospaced ? .monospaced : .default)
        if let tint = theme.tint {
            styled.colorMultiply(tint)
        } else {
            styled
        }
    }
}

/// The living layer inside the open island, behind the content.
struct IslandThemeLayer<S: Shape>: View {
    let theme: IslandTheme
    let shape: S
    /// Height kept clear at the top (the notch).
    let topInset: CGFloat

    var body: some View {
        switch theme {
        case .standard:
            EmptyView()
        case .ascii:
            AsciiField(style: .plasma, color: .white, peakOpacity: 0.24)
                .mask(fadeMask)
                .padding(.top, topInset)
                .clipShape(shape)
        case .terminal:
            ZStack {
                AsciiField(style: .rain, color: IslandThemePalette.phosphor, peakOpacity: 0.3)
                Scanlines()
                RadialGradient(colors: [IslandThemePalette.phosphor.opacity(0.08), .clear],
                               center: .center, startRadius: 0, endRadius: 320)
            }
            .mask(fadeMask)
            .padding(.top, topInset)
            .clipShape(shape)
        case .neon:
            NeonEdge(shape: shape)
        }
    }

    private var fadeMask: some View {
        LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.35),
                               .init(color: .black, location: 1)],
                       startPoint: .top, endPoint: .bottom)
    }
}

// MARK: - ASCII field

/// A grid of characters animated in time. Plasma: a sum of slow waves
/// mapped onto a brightness ramp. Rain: falling columns with bright heads.
struct AsciiField: View {
    enum Style { case plasma, rain }

    let style: Style
    let color: Color
    let peakOpacity: Double

    nonisolated static let ramp = Array(" .·:-=+*%#@")
    nonisolated static let rainGlyphs = Array("01ｱｲｳｴｵｶｷｸｹｺ<>/\\|=+*#")
    static let cell = CGSize(width: 8, height: 13)

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 18, paused: reduceMotion)) { timeline in
            Canvas(rendersAsynchronously: true) { context, size in
                let time = reduceMotion ? 0 : timeline.date.timeIntervalSinceReferenceDate
                draw(in: &context, size: size, time: time)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func draw(in context: inout GraphicsContext, size: CGSize, time: TimeInterval) {
        let columns = Int(size.width / Self.cell.width) + 1
        let rows = Int(size.height / Self.cell.height) + 1
        let glyphs = style == .plasma ? Self.ramp : Self.rainGlyphs
        let resolved = glyphs.map {
            context.resolve(Text(String($0)).font(.system(size: 10.5, weight: .medium, design: .monospaced)).foregroundColor(color))
        }
        for row in 0..<rows {
            for column in 0..<columns {
                let (index, level) = style == .plasma
                    ? Self.plasma(column: column, row: row, time: time, count: glyphs.count)
                    : Self.rain(column: column, row: row, rows: rows, time: time, count: glyphs.count)
                guard level > 0.02, index > 0 || style == .rain else { continue }
                context.opacity = level * peakOpacity
                let point = CGPoint(x: (CGFloat(column) + 0.5) * Self.cell.width, y: (CGFloat(row) + 0.5) * Self.cell.height)
                context.draw(resolved[index], at: point)
            }
        }
    }

    /// Glyph index and brightness (0…1) of a plasma cell.
    nonisolated static func plasma(column: Int, row: Int, time: TimeInterval, count: Int) -> (Int, Double) {
        let x = Double(column), y = Double(row) * 1.6, t = time * 0.6
        var v = sin(x * 0.16 + t)
        v += sin((y * 0.21) - t * 1.3)
        v += sin((x * 0.11 + y * 0.13) + t * 0.7)
        v += sin(sqrt((x - 40) * (x - 40) + (y - 20) * (y - 20)) * 0.18 - t * 1.1)
        let level = (v + 4) / 8 // 0…1
        let shaped = pow(level, 1.15)
        return (min(count - 1, Int(shaped * Double(count))), shaped)
    }

    /// Glyph index and brightness of a rain cell: each column falls at its
    /// own speed; the head is bright, the trail fades.
    nonisolated static func rain(column: Int, row: Int, rows: Int, time: TimeInterval, count: Int) -> (Int, Double) {
        let seed = Double((column * 7919) % 997) / 997
        let speed = 6 + seed * 10
        let span = Double(rows + 14)
        let head = (time * speed + seed * span).truncatingRemainder(dividingBy: span)
        let distance = head - Double(row)
        guard distance >= 0, distance < 12 else { return (0, 0) }
        let level = distance < 1 ? 1 : pow(1 - distance / 12, 1.8) * 0.7
        let glyph = (column * 31 + row * 17 + Int(time * 8 + seed * 50)) % count
        return (glyph, level)
    }
}

/// Fine horizontal lines, like a CRT.
private struct Scanlines: View {
    var body: some View {
        Canvas { context, size in
            var y: CGFloat = 0
            while y < size.height {
                context.fill(Path(CGRect(x: 0, y: y, width: size.width, height: 1)), with: .color(.black.opacity(0.28)))
                y += 3
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - Neon

/// A slowly rotating gradient stroke on the island's edge, with glow.
private struct NeonEdge<S: Shape>: View {
    let shape: S
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { timeline in
            let angle = reduceMotion ? 0 : (timeline.date.timeIntervalSinceReferenceDate * 40).truncatingRemainder(dividingBy: 360)
            let gradient = AngularGradient(colors: IslandThemePalette.neon, center: .center, angle: .degrees(angle))
            ZStack {
                shape.stroke(gradient, lineWidth: 2).blur(radius: 6).opacity(0.9)
                shape.stroke(gradient, lineWidth: 1.2)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - Decoding text

/// Text that, in monospaced themes, resolves out of random characters
/// left to right when it appears (same length throughout, so the layout
/// never moves). Plain text otherwise, and with Reduce Motion.
struct IslandDecodingText: View {
    let text: String
    var duration: TimeInterval = 0.55

    @State private var start = Date()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    nonisolated static let noise = Array("!<>-_\\/[]{}=+*^?#%@01")

    var body: some View {
        if IslandTheme.current.isMonospaced, !reduceMotion {
            TimelineView(.animation(minimumInterval: 1.0 / 30)) { timeline in
                let progress = min(1, timeline.date.timeIntervalSince(start) / duration)
                Text(Self.frame(text, progress: progress, seed: Int(timeline.date.timeIntervalSinceReferenceDate * 30)))
            }
            .onChange(of: text) { start = Date() }
            .accessibilityLabel(text)
        } else {
            Text(text)
        }
    }

    /// The text with everything right of the reveal point scrambled
    /// (spaces and line breaks kept).
    nonisolated static func frame(_ text: String, progress: Double, seed: Int) -> String {
        guard progress < 1 else { return text }
        let characters = Array(text)
        let revealed = Int(Double(characters.count) * progress)
        return String(characters.enumerated().map { index, character in
            if index < revealed || character.isWhitespace || character.isNewline { return character }
            return noise[abs(index &* 31 &+ seed &* 7) % noise.count]
        })
    }
}
