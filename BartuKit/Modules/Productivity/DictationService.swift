import AVFoundation
import Observation
import Speech

/// Speech engine behind a protocol (a fake in tests; the microphone is never
/// touched by tests).
@MainActor
protocol SpeechEngine: AnyObject {
    /// Asks for microphone + speech permission (first use only).
    func requestPermission() async -> Bool
    /// Starts listening; `onText(text, isFinal)` on the main actor.
    func start(onText: @escaping @MainActor (String, Bool) -> Void) throws
    func stop()
}

/// Explicit, on-device dictation: a shortcut or button starts it, the same
/// again stops it. The microphone is active only while "Listening" shows in
/// the notch. No cloud transcription (`requiresOnDeviceRecognition`).
@MainActor
@Observable
final class DictationService {
    enum State: Equatable { case idle, requesting, listening, denied, unavailable }

    private(set) var state: State = .idle
    private(set) var text = ""
    @ObservationIgnored let engine: SpeechEngine
    /// Live text / final result for the notch.
    @ObservationIgnored var onUpdate: ((TextResult?) -> Void)?
    /// Final text (copied, and pasted into the frontmost app).
    @ObservationIgnored var onFinished: ((String) -> Void)?
    @ObservationIgnored private(set) var lastStoppedAt: Date?

    init(engine: SpeechEngine) {
        self.engine = engine
    }

    var isActive: Bool { state == .listening || state == .requesting }

    /// Our own microphone use (the privacy notice is suppressed for it).
    func ownsMicrophoneUse(at date: Date) -> Bool {
        isActive || lastStoppedAt.map { date.timeIntervalSince($0) < 3 } ?? false
    }

    func toggle() async {
        if isActive { finish() } else { await start() }
    }

    func start() async {
        guard !isActive else { return }
        state = .requesting
        guard await engine.requestPermission() else {
            state = .denied
            onUpdate?(TextResult(kind: .message, title: "Dictation",
                                 text: "Microphone or speech recognition access is off. Allow it in System Settings › Privacy & Security."))
            return
        }
        text = ""
        do {
            try engine.start { [weak self] text, isFinal in
                guard let self, self.state == .listening else { return }
                self.text = text
                if isFinal {
                    self.finish()
                } else {
                    self.onUpdate?(TextResult(kind: .dictation, title: "Listening…", text: text, detail: "On-device · ⌃⌥⌘D to stop", isLive: true))
                }
            }
            state = .listening
            onUpdate?(TextResult(kind: .dictation, title: "Listening…", text: "", detail: "On-device · ⌃⌥⌘D to stop", isLive: true))
        } catch {
            state = .unavailable
            onUpdate?(TextResult(kind: .message, title: "Dictation", text: "On-device dictation isn't available for this language."))
        }
    }

    /// Stops the microphone immediately and delivers the text.
    func finish() {
        guard state == .listening || state == .requesting else { return }
        engine.stop()
        lastStoppedAt = Date()
        state = .idle
        let final = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if final.isEmpty {
            onUpdate?(nil)
        } else {
            onUpdate?(TextResult(kind: .dictation, title: "Dictated · copied", text: final))
            onFinished?(final)
        }
    }
}

/// SFSpeechRecognizer + AVAudioEngine, on-device only.
@MainActor
final class OnDeviceSpeechEngine: SpeechEngine {
    private var audioEngine: AVAudioEngine?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?

    enum EngineError: Error { case unavailable }

    func requestPermission() async -> Bool {
        guard await Self.speechAuthorization() else { return false }
        return await AVCaptureDevice.requestAccess(for: .audio)
    }

    // The callbacks below run on TCC / audio / Speech queues. They must be
    // created outside the main actor: a closure formed inside a @MainActor
    // method is main-actor isolated, and Swift 6 traps when it's called
    // elsewhere (this crashed on the first permission request).

    nonisolated private static func speechAuthorization() async -> Bool {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in continuation.resume(returning: status == .authorized) }
        }
    }

    nonisolated private static func installTap(on input: AVAudioInputNode, format: AVAudioFormat,
                                               feeding request: SFSpeechAudioBufferRecognitionRequest) {
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            request.append(buffer)
        }
    }

    nonisolated private static func recognize(_ recognizer: SFSpeechRecognizer, request: SFSpeechAudioBufferRecognitionRequest,
                                              onText: @escaping @MainActor (String, Bool) -> Void) -> SFSpeechRecognitionTask {
        recognizer.recognitionTask(with: request) { result, error in
            let text = result?.bestTranscription.formattedString
            let isFinal = result?.isFinal ?? (error != nil)
            Task { @MainActor in
                if let text { onText(text, isFinal) } else if isFinal { onText("", true) }
            }
        }
    }

    func start(onText: @escaping @MainActor (String, Bool) -> Void) throws {
        let locale = Locale(identifier: Locale.preferredLanguages.first ?? "en-US")
        guard let recognizer = SFSpeechRecognizer(locale: locale) ?? SFSpeechRecognizer(),
              recognizer.isAvailable, recognizer.supportsOnDeviceRecognition else { throw EngineError.unavailable }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true // never cloud
        request.shouldReportPartialResults = true
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        Self.installTap(on: input, format: format, feeding: request)
        engine.prepare()
        try engine.start()
        task = Self.recognize(recognizer, request: request, onText: onText)
        self.audioEngine = engine
        self.request = request
    }

    func stop() {
        audioEngine?.inputNode.removeTap(onBus: 0)
        audioEngine?.stop()
        request?.endAudio()
        task?.finish()
        audioEngine = nil
        request = nil
        task = nil
    }
}
