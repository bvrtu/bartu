import AppKit
import CryptoKit

/// One RGB color, components 0…1.
struct PaletteColor: Equatable, Hashable, Sendable {
    let red: Double
    let green: Double
    let blue: Double

    /// WCAG relative luminance.
    var luminance: Double {
        func channel(_ value: Double) -> Double {
            value <= 0.03928 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel(red) + 0.7152 * channel(green) + 0.0722 * channel(blue)
    }

    /// WCAG contrast ratio against another color.
    func contrast(with other: PaletteColor) -> Double {
        let (a, b) = (luminance, other.luminance)
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    var hsb: (hue: Double, saturation: Double, brightness: Double) {
        let maximum = max(red, green, blue), minimum = min(red, green, blue)
        let delta = maximum - minimum
        var hue = 0.0
        if delta > 0 {
            if maximum == red { hue = ((green - blue) / delta).truncatingRemainder(dividingBy: 6) }
            else if maximum == green { hue = (blue - red) / delta + 2 }
            else { hue = (red - green) / delta + 4 }
            hue /= 6
            if hue < 0 { hue += 1 }
        }
        return (hue, maximum == 0 ? 0 : delta / maximum, maximum)
    }

    init(red: Double, green: Double, blue: Double) {
        self.red = red; self.green = green; self.blue = blue
    }

    init(hue: Double, saturation: Double, brightness: Double) {
        let color = NSColor(deviceHue: hue, saturation: saturation, brightness: brightness, alpha: 1)
        self.init(red: color.redComponent, green: color.greenComponent, blue: color.blueComponent)
    }

    static let black = PaletteColor(red: 0, green: 0, blue: 0)
    var nsColor: NSColor { NSColor(deviceRed: red, green: green, blue: blue, alpha: 1) }
}

/// Picks an accessible accent from artwork:
///
/// palette (quantized buckets) → discard near-black / near-white →
/// score by share × saturation × mid-luminance → brighten until it reaches
/// 4.5 : 1 against the black island → accent.
///
/// The accent is used only for small elements (progress, visualizer,
/// tertiary emphasis, optional glow) — never to color the notch shell.
enum ArtworkPalette {
    /// WCAG AA for normal text against black.
    static let minimumContrast = 4.5

    /// Quantized palette of `pixels` (RGBA bytes), most common first.
    static func palette(rgba pixels: [UInt8], levels: Int = 16) -> [(color: PaletteColor, share: Double)] {
        var counts: [Int: Int] = [:]
        var total = 0
        let step = 256 / levels
        var index = 0
        while index + 3 < pixels.count {
            if pixels[index + 3] > 16 {
                let key = (Int(pixels[index]) / step) << 16 | (Int(pixels[index + 1]) / step) << 8 | (Int(pixels[index + 2]) / step)
                counts[key, default: 0] += 1
                total += 1
            }
            index += 4
        }
        guard total > 0 else { return [] }
        let center = Double(step) / 2
        return counts.map { key, count in
            let color = PaletteColor(red: (Double(key >> 16 & 0xFF) * Double(step) + center) / 255,
                                     green: (Double(key >> 8 & 0xFF) * Double(step) + center) / 255,
                                     blue: (Double(key & 0xFF) * Double(step) + center) / 255)
            return (color, Double(count) / Double(total))
        }
        .sorted { $0.share > $1.share }
    }

    /// The accent for a palette, or nil if the artwork has no usable color
    /// (then the UI stays white — no invented hue).
    static func accent(from palette: [(color: PaletteColor, share: Double)]) -> PaletteColor? {
        let candidates = palette.filter { entry in
            let (_, saturation, brightness) = entry.color.hsb
            let nearBlack = brightness < 0.14
            let nearWhite = brightness > 0.92 && saturation < 0.12
            let gray = saturation < 0.18
            return !nearBlack && !nearWhite && !gray && entry.share >= 0.01
        }
        guard let best = candidates.max(by: { score($0) < score($1) }) else { return nil }
        return accessible(best.color)
    }

    private static func score(_ entry: (color: PaletteColor, share: Double)) -> Double {
        let (_, saturation, brightness) = entry.color.hsb
        // Prefer vivid, mid-bright colors that cover a real part of the art.
        let luminanceFit = 1 - abs(brightness - 0.7)
        return sqrt(entry.share) * (0.4 + saturation) * luminanceFit
    }

    /// Brightens (and tames saturation) until the color reads on black.
    static func accessible(_ color: PaletteColor) -> PaletteColor {
        var (hue, saturation, brightness) = color.hsb
        saturation = min(saturation, 0.75)
        var candidate = PaletteColor(hue: hue, saturation: saturation, brightness: brightness)
        var steps = 0
        while candidate.contrast(with: .black) < minimumContrast, steps < 40 {
            brightness = min(1, brightness + 0.03)
            if brightness >= 1 { saturation = max(0, saturation - 0.04) }
            candidate = PaletteColor(hue: hue, saturation: saturation, brightness: brightness)
            steps += 1
        }
        return candidate
    }

    // MARK: - Images

    private nonisolated(unsafe) static var cache: [Data: PaletteColor?] = [:]
    private static let cacheLock = NSLock()

    /// The accent of an image, cached by the hash of its pixels.
    static func accent(of image: NSImage) -> NSColor? {
        guard let pixels = pixels(of: image, side: 32) else { return nil }
        let key = Data(SHA256.hash(data: Data(pixels)))
        cacheLock.lock()
        if let cached = cache[key] {
            cacheLock.unlock()
            return cached?.nsColor
        }
        cacheLock.unlock()
        let accent = self.accent(from: palette(rgba: pixels))
        cacheLock.lock()
        if cache.count > 64 { cache.removeAll() }
        cache[key] = accent
        cacheLock.unlock()
        return accent?.nsColor
    }

    /// RGBA bytes of the image drawn at `side × side`.
    static func pixels(of image: NSImage, side: Int) -> [UInt8]? {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        guard let context = CGContext(data: &pixels, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .medium
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: side, height: side))
        return pixels
    }
}
