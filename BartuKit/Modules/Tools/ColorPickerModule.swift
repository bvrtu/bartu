import AppKit
import Observation

/// A picked color in the formats people paste: HEX, RGB, HSL.
struct PickedColor: Equatable, Codable, Sendable, Identifiable {
    let red: Double
    let green: Double
    let blue: Double
    var id: String { hex }

    init(red: Double, green: Double, blue: Double) {
        self.red = max(0, min(1, red))
        self.green = max(0, min(1, green))
        self.blue = max(0, min(1, blue))
    }

    init?(_ color: NSColor) {
        guard let srgb = color.usingColorSpace(.sRGB) else { return nil }
        self.init(red: Double(srgb.redComponent), green: Double(srgb.greenComponent), blue: Double(srgb.blueComponent))
    }

    private var bytes: (Int, Int, Int) {
        (Int((red * 255).rounded()), Int((green * 255).rounded()), Int((blue * 255).rounded()))
    }

    var hex: String {
        let (r, g, b) = bytes
        return String(format: "#%02X%02X%02X", r, g, b)
    }

    var rgb: String {
        let (r, g, b) = bytes
        return "rgb(\(r), \(g), \(b))"
    }

    var hsl: String {
        let (h, s, l) = hslComponents
        return "hsl(\(Int(h.rounded())), \(Int((s * 100).rounded()))%, \(Int((l * 100).rounded()))%)"
    }

    /// Hue in degrees, saturation / lightness 0…1.
    var hslComponents: (Double, Double, Double) {
        let maxValue = max(red, green, blue), minValue = min(red, green, blue)
        let lightness = (maxValue + minValue) / 2
        let delta = maxValue - minValue
        guard delta > 0.000_001 else { return (0, 0, lightness) }
        let saturation = delta / (1 - abs(2 * lightness - 1))
        var hue: Double
        switch maxValue {
        case red: hue = ((green - blue) / delta).truncatingRemainder(dividingBy: 6)
        case green: hue = (blue - red) / delta + 2
        default: hue = (red - green) / delta + 4
        }
        hue *= 60
        if hue < 0 { hue += 360 }
        return (hue, saturation, lightness)
    }

    enum Format: String, CaseIterable, Sendable { case hex, rgb, hsl }

    func string(_ format: Format) -> String {
        switch format {
        case .hex: hex
        case .rgb: rgb
        case .hsl: hsl
        }
    }
}

/// Screen color picker via `NSColorSampler` — the system loupe. It needs
/// no Screen Recording permission (macOS itself shows and samples), and
/// runs only while the user is picking.
@MainActor
@Observable
final class ColorPickerModule {
    private(set) var history: [PickedColor] = []
    private(set) var isPicking = false
    private(set) var lastCopied: String?

    @ObservationIgnored var pasteboard: NSPasteboard = .general
    @ObservationIgnored var copyFormat: () -> PickedColor.Format = { .hex }
    @ObservationIgnored private var sampler: NSColorSampler?
    static let historyLimit = 8

    /// Starts the system loupe; the picked color is copied immediately.
    func pick(before: (() -> Void)? = nil) {
        guard !isPicking else { return }
        before?()
        isPicking = true
        let sampler = NSColorSampler()
        self.sampler = sampler
        sampler.show { [weak self] color in
            Task { @MainActor in
                guard let self else { return }
                self.isPicking = false
                self.sampler = nil
                guard let color, let picked = PickedColor(color) else { return }
                self.add(picked)
                self.copy(picked, self.copyFormat())
            }
        }
    }

    func add(_ color: PickedColor) {
        history.removeAll { $0 == color }
        history.insert(color, at: 0)
        if history.count > Self.historyLimit { history.removeLast(history.count - Self.historyLimit) }
    }

    func copy(_ color: PickedColor, _ format: PickedColor.Format) {
        let text = color.string(format)
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        lastCopied = text
    }
}
