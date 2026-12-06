import AppKit
import Vision

/// Screenshots and OCR as a separate service (not part of notification
/// capture). Selection UI is the system's own `screencapture -i`, so
/// Screen Recording permission is requested by macOS the first time a
/// capture is made — never before.
@MainActor
final class CaptureService {
    /// `element` is EXPERIMENTAL: a UI element picked via Accessibility.
    enum Mode: Equatable { case area, window, fullScreen, element }

    /// For "Capture Again" (the last mode the user chose).
    private(set) var lastMode: Mode?
    /// The last screenshot taken (for "Annotate").
    private(set) var lastScreenshot: URL?

    /// Where screenshots go (the shelf's cache folder).
    let directory: URL
    /// Runs `screencapture`; replaced in tests.
    var runCapture: (_ arguments: [String], _ completion: @escaping @Sendable (Bool) -> Void) -> Void = CaptureService.screencapture
    /// Picks an element's frame (global, top-left); replaced in tests.
    var pickElement: (@escaping @MainActor (CGRect?) -> Void) -> Void = { ElementPicker.pick(completion: $0) }

    init(directory: URL) {
        self.directory = directory
    }

    /// Interactive screenshot into a file; nil if cancelled.
    func screenshot(_ mode: Mode, completion: @escaping @MainActor (URL?) -> Void) {
        if mode == .element {
            pickElement { [weak self] rect in
                guard let self, let rect else { return completion(nil) }
                self.run(mode, arguments: { Self.arguments(forRect: rect, to: $0) }, completion: completion)
            }
            return
        }
        run(mode, arguments: { Self.arguments(for: mode, to: $0) }, completion: completion)
    }

    private func run(_ mode: Mode, arguments: (URL) -> [String], completion: @escaping @MainActor (URL?) -> Void) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let stamp = Self.stampFormatter.string(from: Date())
        let url = ShelfConverter.uniqueURL(in: directory, name: "Screenshot \(stamp)", ext: "png")
        runCapture(arguments(url)) { [weak self] _ in
            Task { @MainActor [weak self] in
                let taken = FileManager.default.fileExists(atPath: url.path) ? url : nil
                if taken != nil {
                    self?.lastMode = mode
                    self?.lastScreenshot = taken
                }
                completion(taken)
            }
        }
    }

    /// `screencapture` arguments: `-i` interactive (area; `-W` window),
    /// `-m` the main display for full screen; `-x` no sound.
    nonisolated static func arguments(for mode: Mode, to url: URL) -> [String] {
        switch mode {
        case .area: ["-i", "-x", url.path]
        case .window: ["-i", "-x", "-W", url.path]
        case .fullScreen: ["-x", "-m", url.path]
        case .element: ["-x", url.path] // never used: needs a rect
        }
    }

    /// A fixed rect (global points, top-left origin), no selection UI.
    nonisolated static func arguments(forRect rect: CGRect, to url: URL) -> [String] {
        let r = rect.integral
        return ["-x", "-R\(Int(r.minX)),\(Int(r.minY)),\(Int(r.width)),\(Int(r.height))", url.path]
    }

    /// Select an area, recognize its text on-device; the image is deleted.
    func recognizeTextInArea(completion: @escaping @MainActor (String?) -> Void) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("nn-ocr-\(UUID().uuidString).png")
        runCapture(["-i", "-x", url.path]) { _ in
            let text: String? = FileManager.default.fileExists(atPath: url.path) ? Self.recognizeText(at: url) : nil
            try? FileManager.default.removeItem(at: url)
            Task { @MainActor in completion(text) }
        }
    }

    /// Vision text recognition (on-device, accurate, automatic language).
    nonisolated static func recognizeText(at url: URL) -> String? {
        guard let image = NSImage(contentsOf: url)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        return recognizeText(in: image)
    }

    nonisolated static func recognizeText(in image: CGImage) -> String? {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        let handler = VNImageRequestHandler(cgImage: image)
        guard (try? handler.perform([request])) != nil else { return nil }
        let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
        let text = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    nonisolated static func screencapture(_ arguments: [String], completion: @escaping @Sendable (Bool) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            process.arguments = arguments
            do {
                try process.run()
                process.waitUntilExit()
                completion(process.terminationStatus == 0)
            } catch {
                completion(false)
            }
        }
    }

    private static let stampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return formatter
    }()
}
