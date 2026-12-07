// Renders the app icon (1024×1024 PNG) with CoreGraphics and Core Image.
// Usage: swift scripts/generate-icon.swift <output.png>
//
// The mark is a geometric "B" whose lower counter is the island: a glossy
// black capsule with a green status light, on a midnight-blue field.
import AppKit
import CoreGraphics
import CoreImage

let S = 1024
let output = CommandLine.arguments.dropFirst().first ?? "AppIcon-1024.png"
let body = CGRect(x: 100, y: 100, width: 824, height: 824)   // macOS icon grid
let cornerRadius: CGFloat = 185
let space = CGColorSpace(name: CGColorSpace.displayP3)!
let ciContext = CIContext(options: [.workingColorSpace: space])

func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: space, components: [r, g, b, a])!
}
func rounded(_ r: CGRect, _ radius: CGFloat) -> CGPath {
    CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil)
}
func gradient(_ colors: [CGColor], _ locations: [CGFloat]? = nil) -> CGGradient {
    CGGradient(colorsSpace: space, colors: colors as CFArray, locations: locations)!
}
func makeContext() -> CGContext {
    CGContext(data: nil, width: S, height: S, bitsPerComponent: 8, bytesPerRow: 0, space: space,
              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
}
let full = CGRect(x: 0, y: 0, width: S, height: S)

func blurred(_ draw: (CGContext) -> Void, sigma: Double) -> CGImage {
    let layer = makeContext(); draw(layer)
    let image = CIImage(cgImage: layer.makeImage()!).clampedToExtent().applyingGaussianBlur(sigma: sigma).cropped(to: full)
    return ciContext.createCGImage(image, from: full, format: .RGBA8, colorSpace: space)!
}

/// Fine film grain, deterministic so the icon is reproducible.
func grain(_ amount: CGFloat) -> CGImage {
    let layer = makeContext()
    var seed: UInt64 = 0x9E3779B97F4A7C15
    func next() -> UInt64 { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return seed >> 33 }
    for _ in 0..<90_000 {
        let x = CGFloat(next() % UInt64(S)), y = CGFloat(next() % UInt64(S))
        layer.setFillColor(color(1, 1, 1, amount * CGFloat(next() % 1000) / 1000))
        layer.fill(CGRect(x: x, y: y, width: 1.5, height: 1.5))
    }
    return layer.makeImage()!
}

/// D shape: rounded left corners, fully round right side.
func dShape(_ r: CGRect, corner: CGFloat) -> CGPath {
    let p = CGMutablePath(), h = r.height / 2
    p.move(to: CGPoint(x: r.minX + corner, y: r.minY))
    p.addLine(to: CGPoint(x: r.maxX - h, y: r.minY))
    p.addArc(center: CGPoint(x: r.maxX - h, y: r.midY), radius: h, startAngle: -.pi / 2, endAngle: .pi / 2, clockwise: false)
    p.addLine(to: CGPoint(x: r.minX + corner, y: r.maxY))
    p.addArc(tangent1End: CGPoint(x: r.minX, y: r.maxY), tangent2End: CGPoint(x: r.minX, y: r.minY), radius: corner)
    p.addArc(tangent1End: CGPoint(x: r.minX, y: r.minY), tangent2End: CGPoint(x: r.maxX, y: r.minY), radius: corner)
    p.closeSubpath()
    return p
}

/// Glossy black capsule: dark gradient, specular band, hairline rim.
func island(_ x: CGContext, _ r: CGRect) {
    let radius = r.height / 2
    x.saveGState(); x.addPath(rounded(r.insetBy(dx: -4, dy: -4), radius + 4))
    x.setFillColor(color(0, 0, 0, 0.18)); x.fillPath(); x.restoreGState()
    x.saveGState(); x.addPath(rounded(r, radius)); x.clip()
    x.drawLinearGradient(gradient([color(0.16, 0.16, 0.18), color(0.02, 0.02, 0.03), color(0, 0, 0)], [0, 0.45, 1]),
                         start: CGPoint(x: 0, y: r.maxY), end: CGPoint(x: 0, y: r.minY), options: [])
    let band = CGRect(x: r.minX + radius * 0.5, y: r.maxY - r.height * 0.34, width: r.width - radius, height: r.height * 0.2)
    x.addPath(rounded(band, band.height / 2)); x.clip()
    x.drawLinearGradient(gradient([color(1, 1, 1, 0.28), color(1, 1, 1, 0)]),
                         start: CGPoint(x: 0, y: band.maxY), end: CGPoint(x: 0, y: band.minY), options: [])
    x.restoreGState()
    x.addPath(rounded(r.insetBy(dx: 1.5, dy: 1.5), radius - 1.5))
    x.setStrokeColor(color(1, 1, 1, 0.18)); x.setLineWidth(3); x.strokePath()
}

let x = makeContext()

// Body and its drop shadow.
x.saveGState()
x.setShadow(offset: CGSize(width: 0, height: -12), blur: 30, color: color(0, 0, 0, 0.32))
x.addPath(rounded(body, cornerRadius)); x.setFillColor(color(0, 0, 0)); x.fillPath()
x.restoreGState()

x.saveGState()
x.addPath(rounded(body, cornerRadius)); x.clip()

// Midnight field with blue and teal light.
x.setFillColor(color(0.02, 0.03, 0.06)); x.fill(body)
x.draw(blurred({ b in
    b.setFillColor(color(0.25, 0.35, 1, 0.9)); b.fillEllipse(in: CGRect(x: 80, y: 520, width: 560, height: 460))
    b.setFillColor(color(0, 0.75, 0.85, 0.6)); b.fillEllipse(in: CGRect(x: 520, y: 80, width: 480, height: 420))
}, sigma: 120), in: full)

// The B.
let left: CGFloat = 316
let upper = CGRect(x: left, y: 526, width: 340, height: 270)
let lower = CGRect(x: left, y: 228, width: 392, height: 318)
let letter = CGMutablePath()
letter.addPath(dShape(upper, corner: 46))
letter.addPath(dShape(lower, corner: 46))
letter.addRect(CGRect(x: left, y: lower.minY + 46, width: 160, height: upper.maxY - lower.minY - 92))
x.saveGState()
x.setShadow(offset: CGSize(width: 0, height: -22), blur: 48, color: color(0, 0, 0.1, 0.6))
x.addPath(letter); x.setFillColor(color(1, 1, 1)); x.fillPath()
x.restoreGState()
x.saveGState(); x.addPath(letter); x.clip()
x.drawLinearGradient(gradient([color(1, 1, 1), color(0.86, 0.9, 0.96)]),
                     start: CGPoint(x: 0, y: upper.maxY), end: CGPoint(x: 0, y: lower.minY), options: [])
x.drawLinearGradient(gradient([color(1, 1, 1, 0.55), color(1, 1, 1, 0)]),
                     start: CGPoint(x: 0, y: upper.maxY), end: CGPoint(x: 0, y: upper.maxY - 26), options: [])
x.restoreGState()

// The lower counter is the island, with its status light.
let capsule = CGRect(x: left + 112, y: 334, width: 196, height: 106)
island(x, capsule)
x.saveGState()
x.setShadow(offset: .zero, blur: 18, color: color(0.2, 1, 0.5, 0.9))
x.setFillColor(color(0.22, 0.92, 0.5))
x.fillEllipse(in: CGRect(x: capsule.maxX - 74, y: capsule.midY - 19, width: 38, height: 38))
x.restoreGState()

// Grain and a soft top sheen.
x.setBlendMode(.overlay); x.draw(grain(0.05), in: full); x.setBlendMode(.normal)
x.drawLinearGradient(gradient([color(1, 1, 1, 0.10), color(1, 1, 1, 0)]),
                     start: CGPoint(x: 0, y: body.maxY), end: CGPoint(x: 0, y: 640), options: [])
x.restoreGState()

// Hairline rim.
x.addPath(rounded(body.insetBy(dx: 1, dy: 1), cornerRadius - 1))
x.setStrokeColor(color(1, 1, 1, 0.16)); x.setLineWidth(2); x.strokePath()

let png = NSBitmapImageRep(cgImage: x.makeImage()!).representation(using: .png, properties: [:])!
try png.write(to: URL(fileURLWithPath: output))
print("Wrote \(output)")
