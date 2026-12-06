import AppKit
import Foundation
import Testing
import Translation
@testable import BartuKit

@Suite("OCR")
struct OCRTests {
    private func image(_ text: String) -> CGImage {
        let image = NSImage(size: NSSize(width: 640, height: 140), flipped: false) { rect in
            NSColor.white.setFill()
            rect.fill()
            (text as NSString).draw(at: NSPoint(x: 20, y: 40), withAttributes: [.font: NSFont.systemFont(ofSize: 34), .foregroundColor: NSColor.black])
            return true
        }
        return image.cgImage(forProposedRect: nil, context: nil, hints: nil)!
    }

    @Test func recognizesRenderedTextOnDevice() {
        let text = CaptureService.recognizeText(in: image("Invoice 2026 total 1250"))
        #expect(text?.contains("Invoice") == true)
        #expect(text?.contains("1250") == true)
    }

    @Test func blankImageHasNoText() {
        #expect(CaptureService.recognizeText(in: image("")) == nil)
    }
}

@MainActor
@Suite("Capture service")
struct CaptureServiceTests {
    @Test func screenshotLandsInDirectoryOrNilWhenCancelled() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("m8-\(UUID().uuidString)")
        let service = CaptureService(directory: folder)
        var arguments: [String] = []
        service.runCapture = { args, completion in
            arguments = args
            // Simulates the user selecting an area (writes the file).
            try? Data("png".utf8).write(to: URL(fileURLWithPath: args.last!))
            completion(true)
        }
        let url: URL? = await withCheckedContinuation { continuation in
            service.screenshot(.window) { continuation.resume(returning: $0) }
        }
        #expect(url?.deletingLastPathComponent().standardizedFileURL == folder.standardizedFileURL)
        #expect(arguments.contains("-i") && arguments.contains("-W"))

        service.runCapture = { _, completion in completion(false) } // Esc: no file
        let cancelled: URL? = await withCheckedContinuation { continuation in
            service.screenshot(.area) { continuation.resume(returning: $0) }
        }
        #expect(cancelled == nil)
    }
}

@MainActor
@Suite("Translation")
struct TranslationTests {
    @Test func targetPicksPreferredOrEnglish() {
        let turkish = Locale.Language(identifier: "tr")
        #expect(TranslationService.targetLanguage(for: Locale.Language(identifier: "en"), preferred: turkish).languageCode == "tr")
        #expect(TranslationService.targetLanguage(for: turkish, preferred: turkish).languageCode == "en")
        #expect(TranslationService.targetLanguage(for: Locale.Language(identifier: "en"), preferred: Locale.Language(identifier: "en")).languageCode == "es")
    }

    @Test func detectsLanguage() {
        #expect(TranslationService.detectLanguage("The meeting moved to tomorrow morning at ten.")?.languageCode == "en")
        #expect(TranslationService.detectLanguage("Toplantı yarın sabah ona alındı.")?.languageCode == "tr")
    }

    @Test func flowWithFakeTranslator() async {
        let service = TranslationService()
        service.target = { Locale.Language(identifier: "tr") }
        service.translate = { text, source, target in "[\(source.languageCode?.identifier ?? "?")→\(target.languageCode?.identifier ?? "?")] \(text)" }
        guard case .success(let result) = await service.translateSelection("Good morning, everyone") else {
            Issue.record("expected success"); return
        }
        #expect(result.text == "[en→tr] Good morning, everyone")
        #expect(result.detail == "Good morning, everyone")
        #expect(await service.translateSelection(nil) == .failure(.noSelection))
        #expect(TranslationService.message(for: .languageNotInstalled("English → Turkish")).text.contains("Translation Languages"))
    }

    @Test func realOnDeviceTranslationWhenInstalled() async throws {
        guard #available(macOS 26.0, *) else { return }
        let en = Locale.Language(identifier: "en"), tr = Locale.Language(identifier: "tr")
        guard await LanguageAvailability().status(from: en, to: tr) == .installed else { return } // not installed: skip
        let text = try await TranslationService.appleTranslate("Good morning", source: en, target: tr)
        #expect(text.lowercased().contains("günaydın"))
    }
}

@MainActor
final class FakeSpeechEngine: SpeechEngine {
    var granted = true
    var failsToStart = false
    private(set) var isRunning = false
    private var onText: (@MainActor (String, Bool) -> Void)?

    func requestPermission() async -> Bool { granted }
    func start(onText: @escaping @MainActor (String, Bool) -> Void) throws {
        if failsToStart { throw OnDeviceSpeechEngine.EngineError.unavailable }
        self.onText = onText
        isRunning = true
    }
    func stop() { isRunning = false }
    func say(_ text: String, final: Bool = false) { onText?(text, final) }
}

@MainActor
@Suite("Dictation")
struct DictationTests {
    @Test func explicitStartLiveTextStopDelivers() async {
        let engine = FakeSpeechEngine()
        let dictation = DictationService(engine: engine)
        var updates: [TextResult?] = []
        var finished: [String] = []
        dictation.onUpdate = { updates.append($0) }
        dictation.onFinished = { finished.append($0) }
        #expect(!engine.isRunning) // nothing until asked
        await dictation.toggle()
        #expect(engine.isRunning)
        #expect(dictation.state == .listening)
        engine.say("merhaba")
        #expect(updates.last??.isLive == true)
        #expect(updates.last??.text == "merhaba")
        await dictation.toggle()
        #expect(!engine.isRunning) // microphone off immediately
        #expect(finished == ["merhaba"])
        #expect(updates.last??.isLive == false)
    }

    @Test func finalResultStopsByItself() async {
        let engine = FakeSpeechEngine()
        let dictation = DictationService(engine: engine)
        var finished: [String] = []
        dictation.onFinished = { finished.append($0) }
        await dictation.start()
        engine.say("done here", final: true)
        #expect(finished == ["done here"])
        #expect(!engine.isRunning)
    }

    @Test func deniedAndUnavailable() async {
        let engine = FakeSpeechEngine()
        engine.granted = false
        let dictation = DictationService(engine: engine)
        await dictation.start()
        #expect(dictation.state == .denied)
        #expect(!engine.isRunning)
        engine.granted = true
        engine.failsToStart = true
        await dictation.start()
        #expect(dictation.state == .unavailable)
    }

    @Test func silenceProducesNothing() async {
        let engine = FakeSpeechEngine()
        let dictation = DictationService(engine: engine)
        var updates: [TextResult?] = []
        dictation.onUpdate = { updates.append($0) }
        var finished = 0
        dictation.onFinished = { _ in finished += 1 }
        await dictation.start()
        dictation.finish()
        #expect(finished == 0)
        #expect(updates.last! == nil) // card removed
        #expect(dictation.ownsMicrophoneUse(at: Date()))
    }
}

@MainActor
@Suite("Text card")
struct TextCardTests {
    @Test func heightFollowsTextAndCaps() {
        let short = TextResultMetrics.heightBelowNotch(for: TextResult(kind: .ocr, title: "t", text: "Hi"))
        let long = TextResultMetrics.heightBelowNotch(for: TextResult(kind: .ocr, title: "t", text: String(repeating: "word ", count: 400)))
        let capped = TextResultMetrics.heightBelowNotch(for: TextResult(kind: .ocr, title: "t", text: String(repeating: "word ", count: 4000)))
        #expect(short < long)
        #expect(long == capped) // max lines
        let geometry = NotchGeometry(kind: .physical, screenFrame: CGRect(x: 0, y: 0, width: 1512, height: 982),
                                     visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 944),
                                     notchRect: CGRect(x: 663, y: 950, width: 185, height: 32), backingScaleFactor: 2, displayID: nil)
        let activity = IslandActivity(id: "t", priority: .urgent, presentation: .peek,
                                      content: .textResult(TextResult(kind: .translation, title: "t", text: String(repeating: "word ", count: 400), detail: "d")),
                                      expiresAt: nil, updatedAt: Date())
        let layout = ActivityLayout.layout(for: activity, interaction: .compact, geometry: geometry)!
        #expect(layout.style == .textCard)
        #expect(layout.size.height <= IslandLayoutCalculator.panelSize(for: geometry).height)
    }
}
