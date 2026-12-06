import AppKit
import Foundation
import Testing
@testable import BartuKit

/// A striped test image (so pixelation visibly changes pixels).
private func stripes(width: Int = 200, height: Int = 120) -> CGImage {
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    for x in 0..<width {
        context.setFillColor(x.isMultiple(of: 2) ? NSColor.white.cgColor : NSColor.black.cgColor)
        context.fill(CGRect(x: x, y: 0, width: 1, height: height))
    }
    return context.makeImage()!
}

private func pixel(_ image: CGImage, _ x: Int, _ y: Int) -> [UInt8] {
    let rep = NSBitmapImageRep(cgImage: image)
    let color = rep.colorAt(x: x, y: y)!.usingColorSpace(.sRGB)!
    return [color.redComponent, color.greenComponent, color.blueComponent].map { UInt8(($0 * 255).rounded()) }
}

@MainActor
@Suite("Annotation")
struct AnnotationTests {
    @Test func drawUndoRedo() {
        let document = AnnotationDocument(image: stripes())
        document.tool = .rectangle
        document.begin(at: CGPoint(x: 10, y: 10))
        document.extend(to: CGPoint(x: 80, y: 60))
        document.end()
        #expect(document.marks.count == 1)
        #expect(document.marks[0].rect == CGRect(x: 10, y: 10, width: 70, height: 50))
        document.undo()
        #expect(document.marks.isEmpty && document.canRedo)
        document.redo()
        #expect(document.marks.count == 1 && !document.canRedo)
    }

    @Test func tapsDrawNothingAndNewMarksClearRedo() {
        let document = AnnotationDocument(image: stripes())
        document.tool = .arrow
        document.begin(at: CGPoint(x: 5, y: 5))
        document.end()
        #expect(document.marks.isEmpty)
        document.tool = .pen
        document.begin(at: .zero)
        document.extend(to: CGPoint(x: 5, y: 5))
        document.extend(to: CGPoint(x: 9, y: 2))
        document.end()
        #expect(document.marks[0].points.count == 4)
        document.undo()
        document.tool = .rectangle
        document.begin(at: .zero)
        document.extend(to: CGPoint(x: 40, y: 40))
        document.end()
        #expect(!document.canRedo)
    }

    @Test func redactAlwaysBlackAndPixelates() throws {
        let document = AnnotationDocument(image: stripes())
        document.tool = .redact
        document.color = .yellow
        document.begin(at: CGPoint(x: 20, y: 20))
        document.extend(to: CGPoint(x: 120, y: 100))
        document.end()
        #expect(document.marks[0].color == .black)
        let output = try #require(AnnotationRenderer.render(document.image, marks: document.marks))
        #expect(output.width == 200 && output.height == 120)
        // Inside: stripes averaged away; outside: untouched.
        let inside = [pixel(output, 60, 60), pixel(output, 61, 60)]
        #expect(inside[0] == inside[1])
        #expect(pixel(output, 150, 60) != pixel(output, 151, 60))
    }

    @Test func arrowHeadPointsBackFromTheTip() {
        let head = AnnotationRenderer.arrowHead(from: .zero, to: CGPoint(x: 100, y: 0), size: 10)
        #expect(head.left.x < 100 && head.right.x < 100)
        #expect(head.left.y == -head.right.y)
    }

    @Test func strokesScaleWithTheImage() {
        #expect(AnnotationDocument(image: stripes(width: 3000, height: 2000)).baseWidth > AnnotationDocument(image: stripes()).baseWidth)
    }
}

@Suite("Capture modes")
struct CaptureModeTests {
    @Test func arguments() {
        let url = URL(fileURLWithPath: "/tmp/x.png")
        #expect(CaptureService.arguments(for: .area, to: url) == ["-i", "-x", "/tmp/x.png"])
        #expect(CaptureService.arguments(for: .window, to: url) == ["-i", "-x", "-W", "/tmp/x.png"])
        #expect(CaptureService.arguments(for: .fullScreen, to: url) == ["-x", "-m", "/tmp/x.png"])
    }

    @MainActor @Test func rememberedForAgainAndAnnotate() async {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("cap-\(UUID().uuidString)")
        let service = CaptureService(directory: directory)
        #expect(service.lastMode == nil)
        service.runCapture = { arguments, completion in
            FileManager.default.createFile(atPath: arguments.last!, contents: Data([0]))
            completion(true)
        }
        await withCheckedContinuation { continuation in
            service.screenshot(.fullScreen) { _ in continuation.resume() }
        }
        #expect(service.lastMode == .fullScreen)
        #expect(service.lastScreenshot != nil)
    }
}
