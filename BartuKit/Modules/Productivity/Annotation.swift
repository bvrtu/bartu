import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import Observation

/// One annotation, in image pixel coordinates (origin top-left).
struct AnnotationMark: Equatable, Sendable, Identifiable {
    enum Tool: String, CaseIterable, Sendable, Identifiable {
        case pen, highlighter, arrow, rectangle, text, step, blur, redact
        var id: String { rawValue }
        var symbol: String {
            switch self {
            case .pen: "pencil.tip"
            case .highlighter: "highlighter"
            case .arrow: "arrow.up.right"
            case .rectangle: "rectangle"
            case .text: "textformat"
            case .step: "1.circle"
            case .blur: "drop.halffull"
            case .redact: "square.grid.3x3.fill"
            }
        }
        var title: String {
            switch self {
            case .pen: "Pen"
            case .highlighter: "Highlighter"
            case .arrow: "Arrow"
            case .rectangle: "Rectangle"
            case .text: "Text"
            case .step: "Numbered step"
            case .blur: "Blur"
            case .redact: "Redact (pixelate)"
            }
        }
        /// Drawn from the drag's start to end (vs. a free path).
        var isShape: Bool { self == .arrow || self == .rectangle || self == .redact || self == .blur }
        /// Placed with a single click.
        var isPoint: Bool { self == .text || self == .step }
        /// Works on the pixels underneath; the color doesn't apply.
        var ignoresColor: Bool { self == .redact || self == .blur }
    }

    let id = UUID()
    var tool: Tool
    var color: AnnotationColor
    var points: [CGPoint]
    /// Stroke width in image pixels.
    var width: CGFloat
    /// `.text`: the label.
    var text: String? = nil
    /// `.step`: 1, 2, 3…
    var number: Int? = nil

    var rect: CGRect {
        guard let first = points.first, let last = points.last else { return .zero }
        return CGRect(x: min(first.x, last.x), y: min(first.y, last.y), width: abs(last.x - first.x), height: abs(last.y - first.y))
    }

    static func == (lhs: AnnotationMark, rhs: AnnotationMark) -> Bool {
        lhs.id == rhs.id && lhs.points == rhs.points && lhs.text == rhs.text
    }

    /// Text size / step badge diameter, from the stroke width.
    var fontSize: CGFloat { max(14, width * 5.5) }
    var badgeDiameter: CGFloat { max(22, width * 8) }
}

enum AnnotationColor: String, CaseIterable, Sendable, Identifiable {
    case red, yellow, green, blue, white, black
    var id: String { rawValue }
    var nsColor: NSColor {
        switch self {
        case .red: NSColor(red: 1, green: 0.23, blue: 0.19, alpha: 1)
        case .yellow: NSColor(red: 1, green: 0.8, blue: 0, alpha: 1)
        case .green: NSColor(red: 0.2, green: 0.78, blue: 0.35, alpha: 1)
        case .blue: NSColor(red: 0.04, green: 0.52, blue: 1, alpha: 1)
        case .white: .white
        case .black: .black
        }
    }
}

/// The editable document: marks plus undo / redo.
@MainActor
@Observable
final class AnnotationDocument {
    let image: CGImage
    let sourceURL: URL?
    private(set) var marks: [AnnotationMark] = []
    private(set) var redoStack: [AnnotationMark] = []
    var tool: AnnotationMark.Tool = .arrow
    var color: AnnotationColor = .red
    /// The mark being drawn.
    private(set) var draft: AnnotationMark?
    /// Where a text label is being typed (the editor shows a field there).
    private(set) var pendingTextPoint: CGPoint?
    /// Background and padding applied on export.
    var frame = ExportFrame()

    init(image: CGImage, sourceURL: URL? = nil) {
        self.image = image
        self.sourceURL = sourceURL
    }

    var size: CGSize { CGSize(width: image.width, height: image.height) }
    var canUndo: Bool { !marks.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    /// Stroke width scaled to the image, so marks read the same on any
    /// screenshot size.
    var baseWidth: CGFloat { max(3, min(size.width, size.height) / 180) }

    func begin(at point: CGPoint) {
        switch tool {
        case .step:
            append(AnnotationMark(tool: .step, color: color, points: [point], width: baseWidth, number: nextStepNumber))
        case .text:
            pendingTextPoint = point
        default:
            let width = tool == .highlighter ? baseWidth * 5 : baseWidth
            draft = AnnotationMark(tool: tool, color: tool.ignoresColor ? .black : color, points: [point, point], width: width)
        }
    }

    /// Steps count up from the highest number still on the image.
    var nextStepNumber: Int { (marks.compactMap(\.number).max() ?? 0) + 1 }

    /// Commits the label typed at `pendingTextPoint` (empty = nothing).
    func placeText(_ text: String) {
        defer { pendingTextPoint = nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let point = pendingTextPoint, !trimmed.isEmpty else { return }
        append(AnnotationMark(tool: .text, color: color, points: [point], width: baseWidth, text: trimmed))
    }

    func cancelText() {
        pendingTextPoint = nil
    }

    private func append(_ mark: AnnotationMark) {
        marks.append(mark)
        redoStack = []
    }

    func extend(to point: CGPoint) {
        guard var draft else { return }
        if draft.tool.isShape { draft.points[draft.points.count - 1] = point } else { draft.points.append(point) }
        self.draft = draft
    }

    func end() {
        defer { draft = nil }
        guard let draft else { return }
        // Ignore taps that drew nothing.
        if draft.tool.isShape, draft.rect.width < 4, draft.rect.height < 4 { return }
        append(draft)
    }

    func undo() {
        guard let last = marks.popLast() else { return }
        redoStack.append(last)
    }

    func redo() {
        guard let mark = redoStack.popLast() else { return }
        marks.append(mark)
    }
}

/// Draws marks onto the image (export and the on-screen preview share it).
enum AnnotationRenderer {
    static func render(_ image: CGImage, marks: [AnnotationMark]) -> CGImage? {
        let width = image.width, height = image.height
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        context.draw(image, in: bounds)
        // Marks use a top-left origin.
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        for mark in marks {
            draw(mark, in: context, source: image)
        }
        return context.makeImage()
    }

    static func draw(_ mark: AnnotationMark, in context: CGContext, source: CGImage) {
        context.saveGState()
        defer { context.restoreGState() }
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.setStrokeColor(mark.color.nsColor.cgColor)
        context.setLineWidth(mark.width)
        switch mark.tool {
        case .pen, .highlighter:
            if mark.tool == .highlighter {
                context.setStrokeColor(mark.color.nsColor.withAlphaComponent(0.4).cgColor)
                context.setBlendMode(.multiply)
                context.setLineCap(.butt)
            }
            context.addLines(between: mark.points)
            context.strokePath()
        case .rectangle:
            context.stroke(mark.rect, width: mark.width)
        case .arrow:
            guard let start = mark.points.first, let end = mark.points.last else { return }
            let head = arrowHead(from: start, to: end, size: mark.width * 4.5)
            context.move(to: start)
            context.addLine(to: CGPoint(x: (head.left.x + head.right.x) / 2, y: (head.left.y + head.right.y) / 2))
            context.strokePath()
            context.setFillColor(mark.color.nsColor.cgColor)
            context.move(to: end)
            context.addLine(to: head.left)
            context.addLine(to: head.right)
            context.closePath()
            context.fillPath()
        case .redact:
            // Pixelate the area from the original pixels: unreadable, and
            // honest about being redacted.
            let rect = mark.rect.integral
            guard rect.width >= 1, rect.height >= 1,
                  let pixelated = pixelate(source, rect: rect) else { return }
            context.saveGState()
            context.translateBy(x: rect.minX, y: rect.maxY)
            context.scaleBy(x: 1, y: -1)
            context.draw(pixelated, in: CGRect(origin: .zero, size: rect.size))
            context.restoreGState()
        case .blur:
            let rect = mark.rect.integral
            guard rect.width >= 1, rect.height >= 1, let blurred = blur(source, rect: rect) else { return }
            context.saveGState()
            context.translateBy(x: rect.minX, y: rect.maxY)
            context.scaleBy(x: 1, y: -1)
            context.draw(blurred, in: CGRect(origin: .zero, size: rect.size))
            context.restoreGState()
        case .text:
            guard let text = mark.text, let origin = mark.points.first else { return }
            drawText(text, at: origin, mark: mark, in: context)
        case .step:
            guard let number = mark.number, let center = mark.points.first else { return }
            drawStep(number, at: center, mark: mark, in: context)
        }
    }

    /// A label with a thin contrasting outline so it reads on any background.
    /// `context` has a top-left origin.
    static func drawText(_ text: String, at origin: CGPoint, mark: AnnotationMark, in context: CGContext) {
        let font = NSFont.systemFont(ofSize: mark.fontSize, weight: .semibold)
        let outline = mark.color == .black || mark.color == .blue ? NSColor.white : NSColor.black
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        let attributed = NSAttributedString(string: text, attributes: [
            .font: font, .foregroundColor: mark.color.nsColor,
            .strokeColor: outline.withAlphaComponent(0.8), .strokeWidth: -2.5,
        ])
        attributed.draw(at: origin)
        NSGraphicsContext.restoreGraphicsState()
    }

    /// A filled badge with the step number, centered on the click.
    static func drawStep(_ number: Int, at center: CGPoint, mark: AnnotationMark, in context: CGContext) {
        let diameter = mark.badgeDiameter
        let circle = CGRect(x: center.x - diameter / 2, y: center.y - diameter / 2, width: diameter, height: diameter)
        context.setFillColor(mark.color.nsColor.cgColor)
        context.fillEllipse(in: circle)
        context.setStrokeColor(NSColor.white.withAlphaComponent(0.9).cgColor)
        context.setLineWidth(max(1.5, diameter / 14))
        context.strokeEllipse(in: circle.insetBy(dx: diameter / 28, dy: diameter / 28))
        let light = mark.color == .white || mark.color == .yellow
        let font = NSFont.monospacedDigitSystemFont(ofSize: diameter * 0.55, weight: .bold)
        let label = NSAttributedString(string: "\(number)", attributes: [.font: font, .foregroundColor: light ? NSColor.black : NSColor.white])
        let size = label.size()
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        label.draw(at: CGPoint(x: center.x - size.width / 2, y: center.y - size.height / 2))
        NSGraphicsContext.restoreGraphicsState()
    }

    /// `rect` is top-left based, in image pixels. Strong enough that text
    /// underneath can't be read; use Redact for anything sensitive.
    static func blur(_ image: CGImage, rect: CGRect) -> CGImage? {
        let flipped = CGRect(x: rect.minX, y: CGFloat(image.height) - rect.maxY, width: rect.width, height: rect.height)
        let filter = CIFilter.gaussianBlur()
        filter.inputImage = CIImage(cgImage: image).cropped(to: flipped).clampedToExtent()
        filter.radius = Float(max(8, min(rect.width, rect.height) / 6))
        guard let output = filter.outputImage?.cropped(to: flipped) else { return nil }
        return CIContext(options: [.useSoftwareRenderer: false]).createCGImage(output, from: flipped)
    }

    /// The two base corners of an arrow head pointing at `end`.
    static func arrowHead(from start: CGPoint, to end: CGPoint, size: CGFloat) -> (left: CGPoint, right: CGPoint) {
        let angle = atan2(end.y - start.y, end.x - start.x)
        let spread = CGFloat.pi / 7
        return (CGPoint(x: end.x - size * cos(angle - spread), y: end.y - size * sin(angle - spread)),
                CGPoint(x: end.x - size * cos(angle + spread), y: end.y - size * sin(angle + spread)))
    }

    /// `rect` is top-left based, in image pixels.
    static func pixelate(_ image: CGImage, rect: CGRect) -> CGImage? {
        let flipped = CGRect(x: rect.minX, y: CGFloat(image.height) - rect.maxY, width: rect.width, height: rect.height)
        let input = CIImage(cgImage: image).cropped(to: flipped)
        let filter = CIFilter.pixellate()
        filter.inputImage = input.clampedToExtent()
        filter.scale = Float(max(12, min(rect.width, rect.height) / 6))
        filter.center = CGPoint(x: flipped.minX, y: flipped.minY)
        guard let output = filter.outputImage?.cropped(to: flipped) else { return nil }
        return CIContext(options: [.useSoftwareRenderer: false]).createCGImage(output, from: flipped)
    }

    static func pngData(_ image: CGImage) -> Data? {
        NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }
}

// MARK: - Export frame

/// Optional background and padding around an exported screenshot.
struct ExportFrame: Equatable, Sendable {
    enum Background: String, CaseIterable, Identifiable, Sendable {
        case none, light, dark, ocean, sunset
        var id: String { rawValue }
        var title: String {
            switch self {
            case .none: "None"
            case .light: "Light"
            case .dark: "Dark"
            case .ocean: "Ocean"
            case .sunset: "Sunset"
            }
        }

        /// Top-left and bottom-right colors (equal for solid backgrounds).
        var colors: (CGColor, CGColor) {
            func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: 1) }
            switch self {
            case .none: return (rgb(0, 0, 0), rgb(0, 0, 0))
            case .light: return (rgb(0.95, 0.95, 0.96), rgb(0.89, 0.9, 0.92))
            case .dark: return (rgb(0.16, 0.16, 0.18), rgb(0.08, 0.08, 0.09))
            case .ocean: return (rgb(0.24, 0.44, 0.96), rgb(0.42, 0.84, 0.93))
            case .sunset: return (rgb(1, 0.58, 0.36), rgb(0.84, 0.3, 0.6))
            }
        }
    }

    enum Padding: String, CaseIterable, Identifiable, Sendable {
        case small, medium, large
        var id: String { rawValue }
        var title: String { rawValue.capitalized }
        /// Of the image's longer side.
        var fraction: CGFloat {
            switch self {
            case .small: 0.04
            case .medium: 0.08
            case .large: 0.13
            }
        }
    }

    var background: Background = .none
    var padding: Padding = .medium

    var isActive: Bool { background != .none }

    /// Padding in pixels for an image of `size`.
    func inset(for size: CGSize) -> CGFloat {
        guard isActive else { return 0 }
        return max(16, (max(size.width, size.height) * padding.fraction).rounded())
    }
}

extension AnnotationRenderer {
    /// The image on the chosen background with padding, rounded corners and
    /// a soft shadow. Returns the image unchanged without a background.
    static func framed(_ image: CGImage, frame: ExportFrame) -> CGImage? {
        guard frame.isActive else { return image }
        let inset = frame.inset(for: CGSize(width: image.width, height: image.height))
        let width = image.width + Int(inset) * 2, height = image.height + Int(inset) * 2
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        let (start, end) = frame.background.colors
        if let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [start, end] as CFArray, locations: [0, 1]) {
            context.drawLinearGradient(gradient, start: CGPoint(x: 0, y: CGFloat(height)), end: CGPoint(x: CGFloat(width), y: 0), options: [])
        }
        let imageRect = bounds.insetBy(dx: inset, dy: inset)
        let radius = min(inset * 0.4, 24)
        let path = CGPath(roundedRect: imageRect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -inset * 0.12), blur: inset * 0.5,
                          color: CGColor(gray: 0, alpha: frame.background == .light ? 0.25 : 0.45))
        context.addPath(path)
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fillPath()
        context.restoreGState()
        context.saveGState()
        context.addPath(path)
        context.clip()
        context.draw(image, in: imageRect)
        context.restoreGState()
        return context.makeImage()
    }
}
