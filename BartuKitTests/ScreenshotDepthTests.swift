import AppKit
import Foundation
import Testing
@testable import BartuKit

private func stripes(width: Int = 200, height: Int = 120) -> CGImage {
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    for x in 0..<width {
        context.setFillColor(x.isMultiple(of: 2) ? NSColor.white.cgColor : NSColor.black.cgColor)
        context.fill(CGRect(x: x, y: 0, width: 1, height: height))
    }
    return context.makeImage()!
}

private func red(_ image: CGImage, _ x: Int, _ y: Int) -> Int {
    let color = NSBitmapImageRep(cgImage: image).colorAt(x: x, y: y)!.usingColorSpace(.sRGB)!
    return Int((color.redComponent * 255).rounded())
}

@MainActor
@Suite("Screenshot depth")
struct ScreenshotDepthTests {
    @Test func stepsNumberThemselvesAndSurviveUndo() {
        let document = AnnotationDocument(image: stripes())
        document.tool = .step
        document.begin(at: CGPoint(x: 20, y: 20)); document.end()
        document.begin(at: CGPoint(x: 60, y: 20)); document.end()
        #expect(document.marks.compactMap(\.number) == [1, 2])
        document.undo()
        document.begin(at: CGPoint(x: 90, y: 20)); document.end()
        #expect(document.marks.compactMap(\.number) == [1, 2])
        #expect(!document.canRedo)
    }

    @Test func textIsPlacedOnlyWhenTyped() {
        let document = AnnotationDocument(image: stripes())
        document.tool = .text
        document.begin(at: CGPoint(x: 10, y: 10))
        document.end()
        #expect(document.pendingTextPoint == CGPoint(x: 10, y: 10))
        #expect(document.marks.isEmpty)
        document.placeText("   ")
        #expect(document.marks.isEmpty && document.pendingTextPoint == nil)
        document.begin(at: CGPoint(x: 10, y: 10))
        document.placeText(" Click here ")
        #expect(document.marks.first?.text == "Click here")
    }

    @Test func textAndStepsRenderPixels() throws {
        let plain = CGContext(data: nil, width: 200, height: 120, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        plain.setFillColor(NSColor.white.cgColor)
        plain.fill(CGRect(x: 0, y: 0, width: 200, height: 120))
        let image = plain.makeImage()!
        let step = AnnotationMark(tool: .step, color: .blue, points: [CGPoint(x: 50, y: 50)], width: 4, number: 1)
        let output = try #require(AnnotationRenderer.render(image, marks: [step]))
        #expect(red(output, 50 - 8, 50) < 100) // blue badge fill (off the digit)
        #expect(red(output, 150, 100) == 255)
    }

    @Test func blurSoftensOnlyInside() throws {
        let document = AnnotationDocument(image: stripes())
        document.tool = .blur
        document.color = .red
        document.begin(at: CGPoint(x: 20, y: 20))
        document.extend(to: CGPoint(x: 120, y: 100))
        document.end()
        #expect(document.marks[0].color == .black) // color doesn't apply
        let output = try #require(AnnotationRenderer.render(document.image, marks: document.marks))
        let inside = abs(red(output, 60, 60) - red(output, 61, 60))
        #expect(inside < 60) // stripes smeared
        #expect(abs(red(output, 150, 60) - red(output, 151, 60)) == 255)
    }

    @Test func frameAddsPaddingAndKeepsImageWithoutBackground() throws {
        let image = stripes()
        let none = try #require(AnnotationRenderer.framed(image, frame: ExportFrame()))
        #expect(none.width == 200 && none.height == 120)
        let frame = ExportFrame(background: .ocean, padding: .medium)
        let inset = Int(frame.inset(for: CGSize(width: 200, height: 120)))
        #expect(inset == 16) // minimum
        let framed = try #require(AnnotationRenderer.framed(image, frame: frame))
        #expect(framed.width == 200 + 2 * inset && framed.height == 120 + 2 * inset)
        let large = ExportFrame(background: .dark, padding: .large).inset(for: CGSize(width: 2000, height: 1000))
        #expect(large == 260)
    }

    @Test func elementChoiceWalksUpFromTinyHits() {
        let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let chain = [CGRect(x: 100, y: 100, width: 12, height: 12),   // an icon
                     CGRect(x: 90, y: 95, width: 120, height: 28),   // its button
                     CGRect(x: 0, y: 30, width: 800, height: 600)]   // window
        #expect(ElementPicker.choose(chain: chain, screen: screen) == CGRect(x: 90, y: 95, width: 120, height: 28))
        // Clipped to the screen.
        let offscreen = [CGRect(x: 1400, y: 900, width: 300, height: 300)]
        #expect(ElementPicker.choose(chain: offscreen, screen: screen) == CGRect(x: 1400, y: 900, width: 112, height: 82))
        #expect(ElementPicker.choose(chain: [], screen: screen) == nil)
        // Nothing big enough: the outermost.
        let tiny = [CGRect(x: 1, y: 1, width: 5, height: 5), CGRect(x: 0, y: 0, width: 10, height: 10)]
        #expect(ElementPicker.choose(chain: tiny, screen: screen) == CGRect(x: 0, y: 0, width: 10, height: 10))
    }

    @Test func coordinatesAndArguments() {
        let cocoa = ElementPicker.cocoaRect(CGRect(x: 10, y: 20, width: 100, height: 50), primaryHeight: 982)
        #expect(cocoa == CGRect(x: 10, y: 912, width: 100, height: 50))
        let url = URL(fileURLWithPath: "/tmp/x.png")
        #expect(CaptureService.arguments(forRect: CGRect(x: 10.4, y: 20.6, width: 99.2, height: 40), to: url)
                == ["-x", "-R10,20,100,41", "/tmp/x.png"])
    }

    @Test func elementModePicksThenCapturesTheRect() async {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("elem-\(UUID().uuidString)")
        let service = CaptureService(directory: directory)
        nonisolated(unsafe) var received: [String] = []
        service.pickElement = { completion in completion(CGRect(x: 5, y: 6, width: 70, height: 30)) }
        service.runCapture = { arguments, completion in
            received = arguments
            completion(false)
        }
        await withCheckedContinuation { continuation in
            service.screenshot(.element) { _ in continuation.resume() }
        }
        #expect(received.prefix(2) == ["-x", "-R5,6,70,30"])

        service.pickElement = { completion in completion(nil) } // Esc
        received = []
        await withCheckedContinuation { continuation in
            service.screenshot(.element) { url in
                #expect(url == nil)
                continuation.resume()
            }
        }
        #expect(received.isEmpty)
    }
}
