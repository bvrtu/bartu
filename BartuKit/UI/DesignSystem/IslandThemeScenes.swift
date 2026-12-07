import SwiftUI

// Living layers of the themes. Each draws in a Canvas on a timeline, only
// while the island is open; with Reduce Motion they hold a still frame.
// All original artwork: no game's textures, sprites or logos.

// MARK: - Pixel

/// Low-res plasma quantized to a small palette, with sparkles.
struct PixelPlasma: View {
    static let cell: CGFloat = 6

    var body: some View {
        ThemeCanvas(fps: 12) { context, size, time in
            let palette = IslandThemePalette.pixel
            let columns = Int(size.width / Self.cell) + 1, rows = Int(size.height / Self.cell) + 1
            for row in 0..<rows {
                for column in 0..<columns {
                    let (index, level) = AsciiField.plasma(column: column, row: row, time: time * 0.8, count: palette.count)
                    guard level > 0.3 else { continue }
                    context.opacity = 0.16 + level * 0.22
                    context.fill(Path(CGRect(x: CGFloat(column) * Self.cell, y: CGFloat(row) * Self.cell,
                                             width: Self.cell, height: Self.cell)), with: .color(palette[index]))
                }
            }
            // Sparkles: a few cells blink to white, plus-shaped.
            let tick = Int(time * 6)
            context.opacity = 0.9
            for i in 0..<5 {
                let x = Int(themeNoise(i, tick / 3) * Double(columns)), y = Int(themeNoise(i, tick / 3, 7) * Double(rows))
                guard (tick + i) % 3 != 0 else { continue }
                for (dx, dy) in [(0, 0), (1, 0), (-1, 0), (0, 1), (0, -1)] {
                    context.opacity = dx == 0 && dy == 0 ? 0.95 : 0.45
                    context.fill(Path(CGRect(x: CGFloat(x + dx) * Self.cell / 2, y: CGFloat(y + dy) * Self.cell / 2,
                                             width: Self.cell / 2, height: Self.cell / 2)), with: .color(.white))
                }
            }
        }
    }
}

// MARK: - Blocks

/// Textured blocks: dim stone in the back, a row of grassy ground at the
/// bottom, and a glint travelling from block to block.
struct BlockField: View {
    static let block: CGFloat = 16
    static let texel: CGFloat = 4

    var body: some View {
        ThemeCanvas(fps: 8) { context, size, time in
            let columns = Int(size.width / Self.block) + 1, rows = Int(size.height / Self.block) + 1
            let groundRow = rows - 1
            for row in 0..<rows {
                for column in 0..<columns {
                    let origin = CGPoint(x: CGFloat(column) * Self.block, y: size.height - CGFloat(rows - row) * Self.block)
                    if row == groundRow {
                        Self.drawGround(&context, origin: origin, column: column)
                    } else {
                        // Sparse, dim stone so the content stays legible.
                        guard themeNoise(column, row, 3) > 0.45 else { continue }
                        context.opacity = 0.16 + 0.1 * Double(row) / Double(rows)
                        Self.drawStone(&context, origin: origin, column: column, row: row)
                    }
                }
            }
            // Glint: one block lights up, moving every half second.
            let step = Int(time * 2)
            let gx = Int(themeNoise(step, 1) * Double(columns)), gy = groundRow
            let glint = CGRect(x: CGFloat(gx) * Self.block, y: size.height - Self.block, width: Self.block, height: Self.block)
            context.opacity = 0.35 * (1 - (time * 2).truncatingRemainder(dividingBy: 1))
            context.fill(Path(glint.insetBy(dx: 2, dy: 2)), with: .color(.white))
            _ = gy
        }
    }

    static func drawStone(_ context: inout GraphicsContext, origin: CGPoint, column: Int, row: Int) {
        let n = Int(block / texel)
        for ty in 0..<n {
            for tx in 0..<n {
                let shade = 0.32 + themeNoise(column * n + tx, row * n + ty, 11) * 0.22
                let rect = CGRect(x: origin.x + CGFloat(tx) * texel, y: origin.y + CGFloat(ty) * texel, width: texel, height: texel)
                context.fill(Path(rect), with: .color(Color(white: shade)))
            }
        }
        // Bevel: lighter top-left, darker bottom-right.
        context.fill(Path(CGRect(x: origin.x, y: origin.y, width: block, height: 1)), with: .color(.white.opacity(0.35)))
        context.fill(Path(CGRect(x: origin.x, y: origin.y + block - 1, width: block, height: 1)), with: .color(.black.opacity(0.5)))
    }

    static func drawGround(_ context: inout GraphicsContext, origin: CGPoint, column: Int) {
        let n = Int(block / texel)
        context.opacity = 0.85
        for ty in 0..<n {
            for tx in 0..<n {
                let r = themeNoise(column * n + tx, ty, 5)
                let grassDepth = ty == 0 || (ty == 1 && r > 0.45)
                let color = grassDepth
                    ? Color(red: 0.25 + r * 0.12, green: 0.62 + r * 0.15, blue: 0.22)
                    : Color(red: 0.45 + r * 0.12, green: 0.3 + r * 0.08, blue: 0.18 + r * 0.05)
                context.fill(Path(CGRect(x: origin.x + CGFloat(tx) * texel, y: origin.y + CGFloat(ty) * texel,
                                         width: texel, height: texel)), with: .color(color))
            }
        }
    }
}

// MARK: - Cartoon

/// Halftone dots growing towards one corner, drifting slowly.
struct Halftone: View {
    var body: some View {
        ThemeCanvas(fps: 15) { context, size, time in
            let spacing: CGFloat = 9
            let drift = CGFloat((time * 6).truncatingRemainder(dividingBy: Double(spacing)))
            let color = Color(red: 1.0, green: 0.42, blue: 0.3)
            var y: CGFloat = -spacing
            var row = 0
            while y < size.height + spacing {
                var x: CGFloat = (row.isMultiple(of: 2) ? 0 : spacing / 2) - spacing + drift
                while x < size.width + spacing {
                    let t = (x / max(size.width, 1)) * 0.7 + (y / max(size.height, 1)) * 0.3
                    let radius = max(0, (t - 0.35) * 5.5)
                    if radius > 0.3 {
                        context.opacity = 0.32
                        context.fill(Path(ellipseIn: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2)),
                                     with: .color(color))
                    }
                    x += spacing
                }
                y += spacing * 0.866
                row += 1
            }
        }
    }
}

// MARK: - Retro CRT

/// Amber glow, scanlines, vignette and a refresh band rolling down.
struct RetroCRT: View {
    var body: some View {
        ZStack {
            RadialGradient(colors: [IslandThemePalette.amber.opacity(0.1), .clear], center: .center, startRadius: 0, endRadius: 300)
            ThemeCanvas(fps: 24) { context, size, time in
                let period = 4.0
                let y = CGFloat((time / period).truncatingRemainder(dividingBy: 1)) * (size.height + 60) - 30
                context.opacity = 0.07
                context.fill(Path(CGRect(x: 0, y: y, width: size.width, height: 30)), with: .color(.white))
                // Faint flicker.
                context.opacity = 0.02 + 0.02 * themeNoise(Int(time * 24), 0)
                context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.white))
            }
            Scanlines()
            RadialGradient(colors: [.clear, .black.opacity(0.55)], center: .center, startRadius: 80, endRadius: 360)
        }
    }
}

// MARK: - Synthwave

/// A striped sun sinking behind a perspective grid that rolls forward.
struct SynthwaveScene: View {
    var body: some View {
        ThemeCanvas(fps: 30) { context, size, time in
            let horizon = size.height * 0.52
            // Sky.
            context.fill(Path(CGRect(x: 0, y: 0, width: size.width, height: horizon)),
                         with: .linearGradient(Gradient(colors: [.clear, Color(red: 0.45, green: 0.05, blue: 0.45).opacity(0.55)]),
                                               startPoint: .zero, endPoint: CGPoint(x: 0, y: horizon)))
            // Sun: a disc with horizontal gaps that widen towards the bottom.
            let radius = min(size.height * 0.42, 70)
            let center = CGPoint(x: size.width * 0.78, y: horizon)
            var sun = context
            sun.clip(to: Path(CGRect(x: 0, y: 0, width: size.width, height: horizon)))
            var gaps = Path()
            for i in 0..<6 {
                let gy = horizon - CGFloat(i) * radius * 0.16 - 3
                gaps.addRect(CGRect(x: center.x - radius, y: gy - CGFloat(6 - i) * 0.6, width: radius * 2, height: CGFloat(6 - i) * 0.9))
            }
            sun.clip(to: gaps, options: .inverse)
            sun.opacity = 0.9
            sun.fill(Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)),
                     with: .linearGradient(Gradient(colors: [Color(red: 1, green: 0.85, blue: 0.3), IslandThemePalette.hotPink]),
                                           startPoint: CGPoint(x: 0, y: center.y - radius), endPoint: CGPoint(x: 0, y: center.y)))
            // Ground.
            context.fill(Path(CGRect(x: 0, y: horizon, width: size.width, height: size.height - horizon)),
                         with: .color(Color(red: 0.08, green: 0.0, blue: 0.14).opacity(0.85)))
            var grid = Path()
            let vanishing = CGPoint(x: size.width / 2, y: horizon)
            for i in -14...14 {
                let x = size.width / 2 + CGFloat(i) * size.width / 9
                grid.move(to: vanishing)
                grid.addLine(to: CGPoint(x: x, y: size.height + 40))
            }
            let phase = (time * 0.6).truncatingRemainder(dividingBy: 1)
            for i in 0..<10 {
                let t = (Double(i) + phase) / 10
                let y = horizon + CGFloat(pow(t, 2.2)) * (size.height - horizon + 10)
                grid.move(to: CGPoint(x: 0, y: y))
                grid.addLine(to: CGPoint(x: size.width, y: y))
            }
            var lines = context
            lines.clip(to: Path(CGRect(x: 0, y: horizon, width: size.width, height: size.height - horizon)))
            lines.opacity = 0.55
            lines.stroke(grid, with: .color(IslandThemePalette.hotPink), lineWidth: 1)
            context.opacity = 0.9
            context.fill(Path(CGRect(x: 0, y: horizon - 0.5, width: size.width, height: 1.5)), with: .color(IslandThemePalette.cyan))
        }
    }
}

// MARK: - Cyberpunk

/// Corner brackets, scrolling hex, a hazard stripe and short glitch bursts.
struct CyberpunkHUD: View {
    static let hex = Array("0123456789ABCDEF")

    var body: some View {
        ThemeCanvas(fps: 20) { context, size, time in
            let yellow = IslandThemePalette.hazard, cyan = IslandThemePalette.cyan
            // Scrolling hex columns on the right.
            let font = Font.system(size: 8, weight: .medium, design: .monospaced)
            let glyphs = Self.hex.map { context.resolve(Text(String($0)).font(font).foregroundColor(cyan)) }
            let columnX = stride(from: size.width - 70, to: size.width - 12, by: 9)
            for (c, x) in columnX.enumerated() {
                let offset = CGFloat((time * (8 + Double(c) * 2)).truncatingRemainder(dividingBy: 10))
                var y = -10 + offset
                var r = 0
                while y < size.height {
                    context.opacity = 0.14
                    context.draw(glyphs[Int(themeNoise(c, r + Int(time * 2)) * 16) % 16], at: CGPoint(x: x, y: y))
                    y += 10
                    r += 1
                }
            }
            // Hazard stripe along the bottom-left.
            var stripe = context
            stripe.clip(to: Path(CGRect(x: 18, y: size.height - 7, width: 90, height: 4)))
            stripe.opacity = 0.8
            stripe.fill(Path(CGRect(x: 18, y: size.height - 7, width: 90, height: 4)), with: .color(yellow))
            var x: CGFloat = 10
            var bars = Path()
            while x < 120 {
                bars.move(to: CGPoint(x: x, y: size.height - 2))
                bars.addLine(to: CGPoint(x: x + 5, y: size.height - 8))
                x += 7
            }
            stripe.stroke(bars, with: .color(.black), lineWidth: 2.5)
            // Corner brackets at the lower corners.
            var brackets = Path()
            let inset: CGFloat = 20, arm: CGFloat = 12, bottom = size.height - 14
            brackets.move(to: CGPoint(x: size.width - inset - arm, y: bottom))
            brackets.addLine(to: CGPoint(x: size.width - inset, y: bottom))
            brackets.addLine(to: CGPoint(x: size.width - inset, y: bottom - arm))
            context.opacity = 0.9
            context.stroke(brackets, with: .color(yellow), lineWidth: 1.5)
            // Glitch: a burst of offset bars for a fraction of a second.
            let cycle = time.truncatingRemainder(dividingBy: 3.2)
            if cycle < 0.18 {
                let tick = Int(time * 30)
                for i in 0..<4 {
                    let y = CGFloat(themeNoise(i, tick)) * size.height
                    let w = CGFloat(40 + themeNoise(i, tick, 2) * 160)
                    let gx = CGFloat(themeNoise(i, tick, 4)) * (size.width - w)
                    context.opacity = 0.35
                    context.fill(Path(CGRect(x: gx, y: y, width: w, height: 2 + CGFloat(themeNoise(i, tick, 6)) * 4)),
                                 with: .color(i.isMultiple(of: 2) ? cyan : IslandThemePalette.hotPink))
                }
            }
        }
    }
}

// MARK: - Aurora

/// Soft, blurred ribbons of light drifting sideways.
struct AuroraRibbons: View {
    var body: some View {
        ThemeCanvas(fps: 20) { context, size, time in
            let colors: [Color] = [Color(red: 0.2, green: 1.0, blue: 0.6), Color(red: 0.25, green: 0.7, blue: 1.0),
                                   Color(red: 0.7, green: 0.35, blue: 1.0)]
            context.addFilter(.blur(radius: 16))
            for (i, color) in colors.enumerated() {
                var path = Path()
                let base = size.height * (0.35 + CGFloat(i) * 0.18)
                let phase = time * (0.35 + Double(i) * 0.12) + Double(i) * 2
                path.move(to: CGPoint(x: -20, y: base))
                var x: CGFloat = -20
                while x <= size.width + 20 {
                    let y = base + CGFloat(sin(Double(x) / 70 + phase) * 14 + sin(Double(x) / 31 - phase * 1.3) * 6)
                    path.addLine(to: CGPoint(x: x, y: y))
                    x += 8
                }
                context.opacity = 0.42
                context.stroke(path, with: .color(color), lineWidth: 18)
            }
        }
    }
}

// MARK: - Starfield

/// Stars flying out from the middle, leaving short streaks.
struct Starfield: View {
    static let count = 90

    var body: some View {
        ThemeCanvas(fps: 30) { context, size, time in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let reach = max(size.width, size.height) * 0.75
            for i in 0..<Self.count {
                let angle = themeNoise(i, 1) * 2 * .pi
                let speed = 0.12 + themeNoise(i, 2) * 0.25
                let t = (time * speed + themeNoise(i, 3)).truncatingRemainder(dividingBy: 1)
                let depth = pow(t, 2.2)
                let distance = CGFloat(depth) * reach
                let tail = CGFloat(max(0, pow(max(0, t - 0.05), 2.2))) * reach
                let dx = CGFloat(cos(angle)), dy = CGFloat(sin(angle)) * 0.55
                var streak = Path()
                streak.move(to: CGPoint(x: center.x + dx * tail, y: center.y + dy * tail))
                streak.addLine(to: CGPoint(x: center.x + dx * distance, y: center.y + dy * distance))
                context.opacity = min(1, t * 1.6) * 0.45
                let tint = themeNoise(i, 4) > 0.8 ? Color(red: 0.6, green: 0.8, blue: 1) : .white
                context.stroke(streak, with: .color(tint), lineWidth: 0.6 + CGFloat(t) * 1.4)
            }
        }
    }
}
