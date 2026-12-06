import AppKit
import ApplicationServices

/// Screenshots, text from screen, translation, dictation and their global
/// shortcuts: user-invoked actions whose results land on the shelf, the
/// pasteboard or a text card under the notch.
@MainActor
final class ProductivityCoordinator {
    let capture: CaptureService
    let translation = TranslationService()
    let dictation = DictationService(engine: OnDeviceSpeechEngine())

    private let settings: AppSettings
    private let activities: ActivityEngine
    private let coordinator: IslandCoordinator
    private let shelf: ShelfStore
    private let dashboard: DashboardServices
    private let showStatus: (ActivityModuleCoordinator.StatusItem) -> Void
    private var hotKeys: [GlobalHotKey] = []

    init(settings: AppSettings, activities: ActivityEngine, coordinator: IslandCoordinator, shelf: ShelfStore,
         dashboard: DashboardServices, showStatus: @escaping (ActivityModuleCoordinator.StatusItem) -> Void) {
        self.settings = settings
        self.activities = activities
        self.coordinator = coordinator
        self.shelf = shelf
        self.dashboard = dashboard
        self.showStatus = showStatus
        capture = CaptureService(directory: shelf.generatedDirectory)
    }

    /// Connects the dashboard buttons and dictation callbacks.
    func connect() {
        dashboard.dictation = dictation
        dashboard.captureArea = { [weak self] in self?.captureScreenshot(.area) }
        dashboard.captureWindow = { [weak self] in self?.captureScreenshot(.window) }
        dashboard.captureFullScreen = { [weak self] in self?.captureScreenshot(.fullScreen) }
        dashboard.captureElement = { [weak self] in self?.captureScreenshot(.element) }
        dashboard.annotate = { [weak self] url in self?.annotate(url) }
        dashboard.recognizeText = { [weak self] in self?.recognizeText() }
        dashboard.toggleDictation = { [weak self] in self?.toggleDictation() }
        dictation.onUpdate = { [weak self] result in
            guard let self else { return }
            if let result {
                self.showText(result, duration: result.isLive ? nil : (result.kind == .message ? 5 : 10))
            } else {
                self.activities.end("text")
            }
        }
        dictation.onFinished = { [weak self] text in
            guard let self else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            if self.settings.dictationPastesText, AXIsProcessTrusted() {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { DashboardServices.postCommandV() }
            }
        }
    }

    /// A user-invoked text card below the notch.
    func showText(_ result: TextResult, duration: TimeInterval?) {
        activities.submit(id: "text", priority: .urgent, presentation: .peek, content: .textResult(result), duration: duration)
    }

    /// Screenshot (system selection UI) onto the shelf.
    func captureScreenshot(_ mode: CaptureService.Mode) {
        coordinator.closeDashboard()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            self?.capture.screenshot(mode) { url in
                guard let self, let url else { return }
                self.shelf.add([url], generated: true)
                self.updateCaptureActions()
                self.showStatus(("capture", .deviceConnection, 3, StatusContent(
                    kind: .shelf, symbol: "camera.viewfinder", title: "Screenshot on the Shelf", subtitle: url.lastPathComponent,
                    accessibilityLabel: "Screenshot saved to the shelf")))
            }
        }
    }

    /// "Again" / "Annotate" appear once there is something to repeat.
    private func updateCaptureActions() {
        dashboard.captureAgain = capture.lastMode.map { mode in { [weak self] in self?.captureScreenshot(mode) } }
        dashboard.annotateLast = capture.lastScreenshot.map { url in { [weak self] in self?.annotate(url) } }
    }

    /// Opens the annotation window; "Save to Shelf" adds the result.
    func annotate(_ url: URL) {
        coordinator.closeDashboard()
        let directory = shelf.generatedDirectory
        AnnotationWindowController.show(url) { [weak self] data, name in
            guard let self else { return }
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let output = ShelfConverter.uniqueURL(in: directory, name: name, ext: "png")
            guard (try? data.write(to: output, options: .atomic)) != nil else { return }
            self.shelf.add([output], generated: true)
            self.showStatus(("capture", .deviceConnection, 3, StatusContent(
                kind: .shelf, symbol: "pencil.tip.crop.circle", title: "Annotated copy on the Shelf", subtitle: output.lastPathComponent,
                accessibilityLabel: "Annotated screenshot saved to the shelf")))
        }
    }

    /// Select an area; its text is recognized on-device and copied.
    func recognizeText() {
        coordinator.closeDashboard()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            self?.capture.recognizeTextInArea { text in
                guard let self, let text else { return }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                let words = text.split(whereSeparator: \.isWhitespace).count
                self.showText(TextResult(kind: .ocr, title: "Text copied · \(words) word\(words == 1 ? "" : "s")", text: text), duration: 10)
            }
        }
    }

    func translateSelection() {
        let selected = TranslationService.selectedText()
        Task { @MainActor in
            switch await translation.translateSelection(selected) {
            case .success(let result): showText(result, duration: 14)
            case .failure(let failure): showText(TranslationService.message(for: failure), duration: 5)
            }
        }
    }

    func toggleDictation() {
        Task { await dictation.toggle() }
    }

    /// ⌃⌥⌘T / D / O, only while the setting is on.
    func updateHotKeys() {
        hotKeys.forEach { $0.unregister() }
        hotKeys = []
        guard settings.productivityShortcutsEnabled else { return }
        let modifiers = 0x1000 | 0x0800 | 0x0100 // control | option | command
        let keys: [(Int, UInt32, @MainActor () -> Void)] = [
            (17, 2, { [weak self] in self?.translateSelection() }),   // T
            (2, 3, { [weak self] in self?.toggleDictation() }),       // D
            (31, 4, { [weak self] in self?.recognizeText() }),        // O
        ]
        for (key, id, action) in keys {
            if let hotKey = GlobalHotKey(keyCode: key, modifiers: modifiers, id: id, action: action) {
                hotKeys.append(hotKey)
            }
        }
    }
}
