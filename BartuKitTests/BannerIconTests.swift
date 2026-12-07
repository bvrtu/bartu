import AppKit
import Testing
@testable import BartuKit

@Suite("Banner icons")
struct BannerIconTests {
    /// A 2x capture of the icon slot: banner grey, plus a shape.
    func capture(_ draw: (CGContext, CGRect) -> Void) -> BannerIconAnalysis.Pixels {
        let ctx = CGContext(data: nil, width: 76, height: 76, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.31, green: 0.32, blue: 0.33, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 76, height: 76))
        draw(ctx, CGRect(x: 6, y: 6, width: 64, height: 64))
        return BannerIconAnalysis.Pixels(ctx.makeImage()!)!
    }

    @Test func roundedSquareIsAnAppIcon() {
        let pixels = capture { ctx, r in
            ctx.addPath(NSBezierPath(roundedRect: r, xRadius: 14.4, yRadius: 14.4).cgPath)
            ctx.setFillColor(CGColor(red: 0.1, green: 0.5, blue: 0.9, alpha: 1)); ctx.fillPath()
        }
        #expect(BannerIconAnalysis.verdict(for: pixels) == .appIcon)
    }

    @Test func avatarCircleIsRejected() {
        let pixels = capture { ctx, r in
            ctx.setFillColor(CGColor(red: 0.9, green: 0.6, blue: 0.3, alpha: 1)); ctx.fillEllipse(in: r)
        }
        #expect(BannerIconAnalysis.verdict(for: pixels) == .notAnAppIcon)
    }

    @Test func emptySlotIsNotSettled() {
        #expect(BannerIconAnalysis.verdict(for: capture { _, _ in }) == .notSettled)
    }

    @Test func matchNeedsAClearWinner() {
        let a = [Double](repeating: 0.2, count: 12), b = [Double](repeating: 0.8, count: 12)
        #expect(BannerIconAnalysis.bestMatch(for: a, among: [(id: 1, fingerprint: b), (id: 2, fingerprint: a)]) == 2)
        #expect(BannerIconAnalysis.bestMatch(for: a, among: [(id: 1, fingerprint: a), (id: 2, fingerprint: a)]) == nil)
        #expect(BannerIconAnalysis.bestMatch(for: a, among: [(id: 1, fingerprint: b)]) == nil)
    }

    @Test func captureRectIsWholePoints() {
        let rect = BannerIconAnalysis.captureRect(forBanner: CGRect(x: 1152, y: 49, width: 344, height: 106.5))
        #expect(rect == CGRect(x: 1162, y: 83, width: 38, height: 38))
    }
}
