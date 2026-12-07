import AppKit
import CoreGraphics

/// Reads the app icon out of a Notification Center banner's own pixels.
///
/// The banner draws the sending app's icon at a fixed spot (macOS 26–27:
/// a 32 pt square, 13 pt from the banner's leading edge, vertically
/// centred). Whatever app sent the notification — iPhone, Mac, an app no
/// lookup knows — that square is the truth, so it is the universal source.
///
/// Only that square (plus a thin margin of banner background) is ever
/// captured; texts, senders and the rest of the screen are not. Pure logic
/// here, so shape checks and matching are testable without the screen.
enum BannerIconAnalysis {
    /// Icon square inside the banner (points).
    static let iconSize: CGFloat = 32
    static let leadingInset: CGFloat = 13
    /// Banner background captured around the icon, for the shape check.
    static let margin: CGFloat = 3

    /// Capture rect for a banner frame, in the same (top-left, global)
    /// coordinates as Accessibility frames.
    static func captureRect(forBanner frame: CGRect) -> CGRect {
        // Whole points, so the capture is an exact square of pixels.
        CGRect(x: (frame.minX + leadingInset - margin).rounded(),
               y: (frame.midY - iconSize / 2 - margin).rounded(),
               width: iconSize + 2 * margin,
               height: iconSize + 2 * margin)
    }

    /// RGBA8 pixels of an image (premultiplied, sRGB).
    struct Pixels: Equatable {
        let width: Int
        let height: Int
        let data: [UInt8]

        init(width: Int, height: Int, data: [UInt8]) {
            self.width = width
            self.height = height
            self.data = data
        }

        init?(_ image: CGImage) {
            let width = image.width, height = image.height
            guard width > 0, height > 0 else { return nil }
            var data = [UInt8](repeating: 0, count: width * height * 4)
            let drawn: Bool = data.withUnsafeMutableBytes { buffer in
                guard let context = CGContext(
                    data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                    bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                ) else { return false }
                context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
                return true
            }
            guard drawn else { return nil }
            self.init(width: width, height: height, data: data)
        }

        /// RGB at a pixel (top-left origin), clamped to the image.
        func rgb(_ x: Int, _ y: Int) -> (Double, Double, Double) {
            let cx = min(max(x, 0), width - 1), cy = min(max(y, 0), height - 1)
            let i = (cy * width + cx) * 4
            return (Double(data[i]), Double(data[i + 1]), Double(data[i + 2]))
        }

        /// Mean RGB of a rectangle given in fractions of the image.
        func mean(_ rect: CGRect) -> (Double, Double, Double) {
            let x0 = Int((rect.minX * CGFloat(width)).rounded(.down))
            let y0 = Int((rect.minY * CGFloat(height)).rounded(.down))
            let x1 = max(x0 + 1, Int((rect.maxX * CGFloat(width)).rounded(.up)))
            let y1 = max(y0 + 1, Int((rect.maxY * CGFloat(height)).rounded(.up)))
            var r = 0.0, g = 0.0, b = 0.0, n = 0.0
            for y in y0..<y1 {
                for x in x0..<x1 {
                    let p = rgb(x, y)
                    r += p.0; g += p.1; b += p.2; n += 1
                }
            }
            return (r / n, g / n, b / n)
        }
    }

    static func difference(_ a: (Double, Double, Double), _ b: (Double, Double, Double)) -> Double {
        abs(a.0 - b.0) + abs(a.1 - b.1) + abs(a.2 - b.2)
    }

    enum Verdict: Equatable {
        /// A rounded-square app icon sits exactly in the icon slot.
        case appIcon
        /// The slot shows banner background, a moving banner or other screen
        /// content (the margin isn't plain background).
        case notSettled
        /// Something round (a sender's photo in a communication notification)
        /// or nothing distinguishable: not the app's icon, never used.
        case notAnAppIcon
    }

    /// Checks a capture of `captureRect`: plain banner background in the
    /// margin, and an app-icon shape in the slot. A circle (a person's
    /// avatar) is rejected: its corners are background, an app icon's
    /// rounded-square corners aren't.
    static func verdict(for pixels: Pixels) -> Verdict {
        let scale = Double(pixels.width) / Double(iconSize + 2 * margin)
        guard scale > 0, pixels.height == pixels.width else { return .notSettled }
        // Background: the margin ring, sampled at its middle.
        let m = Double(margin) * scale / 2
        let far = Double(pixels.width) - 1 - m
        var ring: [(Double, Double, Double)] = []
        for step in 0...8 {
            let t = m + (far - m) * Double(step) / 8
            ring += [pixels.rgb(Int(t), Int(m)), pixels.rgb(Int(t), Int(far)),
                     pixels.rgb(Int(m), Int(t)), pixels.rgb(Int(far), Int(t))]
        }
        let background = (ring.map(\.0).reduce(0, +) / Double(ring.count),
                          ring.map(\.1).reduce(0, +) / Double(ring.count),
                          ring.map(\.2).reduce(0, +) / Double(ring.count))
        // Banner background is plain (blurred material): anything busy is
        // something else moving through the slot.
        let spread = ring.map { difference($0, background) }.max() ?? 0
        guard spread < 36 else { return .notSettled }

        // Inside the icon square, 3.5 pt in from each corner along the
        // diagonal: inside a rounded square, outside a circle.
        let inset = (Double(margin) + 3.5) * scale
        let corners = [(inset, inset), (far + m - inset, inset), (inset, far + m - inset), (far + m - inset, far + m - inset)]
        let cornerHits = corners.filter { point in
            difference(pixels.rgb(Int(point.0), Int(point.1)), background) > 30
        }.count
        // The middle of the slot must not be background either.
        let c = Double(pixels.width) / 2
        let middle = [(c, c), (c - 6 * scale, c), (c + 6 * scale, c), (c, c - 6 * scale), (c, c + 6 * scale)]
        let middleHits = middle.filter { difference(pixels.rgb(Int($0.0), Int($0.1)), background) > 30 }.count
        guard middleHits >= 2 || cornerHits >= 3 else { return .notSettled }
        return cornerHits >= 3 ? .appIcon : .notAnAppIcon
    }

    /// The icon square of a capture, with the standard continuous corner
    /// (banner background in the corners becomes transparent).
    static func icon(from capture: CGImage) -> NSImage? {
        let scale = CGFloat(capture.width) / (iconSize + 2 * margin)
        let crop = CGRect(x: margin * scale, y: margin * scale, width: iconSize * scale, height: iconSize * scale).integral
        guard let square = capture.cropping(to: crop) else { return nil }
        let side = square.width
        guard let context = CGContext(
            data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: side, height: side)
        // A hair inside the edge, so no banner background shows at the rim.
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: CGFloat(side) * 0.01, dy: CGFloat(side) * 0.01),
                                 xRadius: CGFloat(side) * 0.225, yRadius: CGFloat(side) * 0.225)
        context.addPath(shape.cgPath)
        context.clip()
        context.draw(square, in: bounds)
        guard let masked = context.makeImage() else { return nil }
        return NSImage(cgImage: masked, size: NSSize(width: iconSize, height: iconSize))
    }

    // MARK: - Visual fingerprint

    /// Side of the colour grid compared between icons.
    static let fingerprintSide = 12

    /// A small colour grid of the icon's middle (70%): rounded corners,
    /// badges at the rim and resampling don't matter, the artwork does.
    static func fingerprint(of image: CGImage) -> [Double]? {
        guard let pixels = Pixels(image) else { return nil }
        return fingerprint(of: pixels, region: CGRect(x: 0.15, y: 0.15, width: 0.7, height: 0.7))
    }

    static func fingerprint(of pixels: Pixels, region: CGRect) -> [Double] {
        let n = fingerprintSide
        var values: [Double] = []
        values.reserveCapacity(n * n * 3)
        for row in 0..<n {
            for column in 0..<n {
                let cell = CGRect(x: region.minX + region.width * CGFloat(column) / CGFloat(n),
                                  y: region.minY + region.height * CGFloat(row) / CGFloat(n),
                                  width: region.width / CGFloat(n), height: region.height / CGFloat(n))
                let rgb = pixels.mean(cell)
                values += [rgb.0 / 255, rgb.1 / 255, rgb.2 / 255]
            }
        }
        return values
    }

    /// Mean absolute difference, 0 (same) … 1.
    static func distance(_ a: [Double], _ b: [Double]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return 1 }
        return zip(a, b).map { abs($0 - $1) }.reduce(0, +) / Double(a.count)
    }

    /// Two icons are the same artwork.
    static let sameIconThreshold = 0.085
    /// Captures of a settled banner are (near) identical.
    static let stableCaptureThreshold = 0.02

    /// The candidate whose artwork is the captured icon, if one clearly is:
    /// close enough, and clearly closer than the runner-up.
    static func bestMatch<ID>(for captured: [Double], among candidates: [(id: ID, fingerprint: [Double])]) -> ID? {
        let ranked = candidates.map { ($0.id, distance(captured, $0.fingerprint)) }.sorted { $0.1 < $1.1 }
        guard let best = ranked.first, best.1 <= sameIconThreshold else { return nil }
        if ranked.count > 1, ranked[1].1 < max(best.1 * 1.6, best.1 + 0.03) { return nil }
        return best.0
    }
}
