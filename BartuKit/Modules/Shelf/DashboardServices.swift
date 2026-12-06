import AppKit
import ApplicationServices
import Observation
import QuickLookThumbnailing

/// Actions behind the dashboard (shelf + clipboard), shared by the views.
@MainActor
@Observable
final class DashboardServices {
    let shelf: ShelfStore
    let clipboard: ClipboardStore
    var timers: TimerStore?
    var calendar: CalendarModule?
    var weather: WeatherModule?
    var stats: StatsModule?
    var colors: ColorPickerModule?
    var mirror: MirrorController?
    @ObservationIgnored var calendarEnabled: () -> Bool = { false }
    @ObservationIgnored var weatherEnabled: () -> Bool = { false }
    @ObservationIgnored var openSettings: () -> Void = {}
    /// Screenshot / OCR / dictation actions (Tools tab).
    @ObservationIgnored var captureArea: () -> Void = {}
    @ObservationIgnored var captureWindow: () -> Void = {}
    @ObservationIgnored var captureFullScreen: () -> Void = {}
    /// EXPERIMENTAL: a UI element under the pointer (Accessibility).
    @ObservationIgnored var captureElement: () -> Void = {}
    /// Repeats the last capture mode (nil = nothing to repeat).
    @ObservationIgnored var captureAgain: (() -> Void)?
    /// Opens the last screenshot for annotation (nil = none yet).
    @ObservationIgnored var annotateLast: (() -> Void)?
    /// Opens an image for annotation.
    @ObservationIgnored var annotate: (URL) -> Void = { _ in }
    @ObservationIgnored var recognizeText: () -> Void = {}
    @ObservationIgnored var toggleDictation: () -> Void = {}
    var dictation: DictationService?
    var extensions: ExtensionHub?
    var nowPlaying: NowPlayingModule?
    @ObservationIgnored var power: () -> PowerState? = { nil }
    /// Home modules, in order (Settings › Home).
    /// Synced lyrics for the playing track (opt-in).
    var lyrics: LyricsModule?
    /// Real audio levels (opt-in visualizer).
    var visualizer: AudioVisualizer?
    var homeModules: [HomeModule] = HomeModule.defaults
    /// Last conversion error, shown briefly in the shelf.
    private(set) var message: String?
    private(set) var isConverting = false

    @ObservationIgnored var close: () -> Void = {}
    /// Makes the island key (without activating the app) so Space / ⌘Y work.
    @ObservationIgnored var requestKeyFocus: () -> Void = {}
    @ObservationIgnored private var messageWork: Task<Void, Never>?

    init(shelf: ShelfStore, clipboard: ClipboardStore) {
        self.shelf = shelf
        self.clipboard = clipboard
    }

    // MARK: Shelf

    /// QuickLook thumbnails, generated once per item on demand.
    private(set) var thumbnails: [UUID: NSImage] = [:]
    @ObservationIgnored private var requested: Set<UUID> = []

    func thumbnail(for item: ShelfItem) -> NSImage? {
        if let image = thumbnails[item.id] { return image }
        guard !requested.contains(item.id), let url = item.resolvedURL() else { return nil }
        requested.insert(item.id)
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: DashboardMetrics.fileIcon, height: DashboardMetrics.fileIcon),
                                                   scale: scale, representationTypes: .thumbnail)
        let id = item.id
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { [weak self] representation, _ in
            guard let image = representation?.nsImage else { return }
            Task { @MainActor [weak self] in self?.thumbnails[id] = image }
        }
        return nil
    }

    /// Selection, or everything when nothing is selected.
    var actionURLs: [URL] {
        let ids = shelf.selection.isEmpty ? Set(shelf.items.map(\.id)) : shelf.selection
        return shelf.urls(for: ids)
    }

    func open(_ item: ShelfItem) {
        guard let url = item.resolvedURL() else {
            shelf.prune()
            return
        }
        NSWorkspace.shared.open(url)
    }

    func revealInFinder(_ item: ShelfItem) {
        guard let url = item.resolvedURL() else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    var canAirDrop: Bool {
        NSSharingService(named: .sendViaAirDrop)?.canPerform(withItems: actionURLs) ?? false
    }

    /// The AirDrop sheet needs an active app; we activate only for it.
    func airDrop() {
        let urls = actionURLs
        guard !urls.isEmpty, let service = NSSharingService(named: .sendViaAirDrop), service.canPerform(withItems: urls) else { return }
        close()
        NSApp.activate()
        service.perform(withItems: urls)
    }

    var conversions: [ShelfConversion] { ShelfConverter.available(for: actionURLs) }

    func convert(_ conversion: ShelfConversion) {
        let urls = actionURLs
        let directory = shelf.generatedDirectory
        isConverting = true
        Task.detached(priority: .userInitiated) {
            let result = Result { try ShelfConverter.convert(urls, with: conversion, into: directory) }
            await MainActor.run {
                self.isConverting = false
                switch result {
                case .success(let outputs):
                    self.shelf.add(outputs, generated: true)
                    self.shelf.selection = Set(self.shelf.items.prefix(outputs.count).map(\.id))
                case .failure(let error):
                    self.show(error.localizedDescription)
                }
            }
        }
    }

    private func show(_ text: String) {
        message = text
        messageWork?.cancel()
        messageWork = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled else { return }
            self?.message = nil
        }
    }

    // MARK: Quick Look & file actions

    /// Space on the shelf: the selection, or the clicked item.
    func quickLook(_ urls: [URL]) {
        QuickLookController.shared.show(urls, makeKey: requestKeyFocus)
    }

    func quickLookSelection() {
        quickLook(shelf.selection.isEmpty ? [] : actionURLs)
    }

    /// Shelf items in the context menu's scope: the selection if the item
    /// is part of it, else just the item.
    func scope(for item: ShelfItem) -> [URL] {
        if shelf.selection.contains(item.id) { return shelf.urls(for: shelf.selection) }
        return item.resolvedURL().map { [$0] } ?? []
    }

    func share(_ urls: [URL]) {
        FileActions.showShareMenu(for: urls) { [weak self] in self?.close() }
    }

    /// Clipboard entry → shelf.
    func addToShelf(_ item: ClipboardItem) {
        if !shelf.add(item) { show("Couldn't add that to the shelf.") }
    }

    // MARK: Clipboard

    /// One-click paste: back onto the pasteboard, close, then ⌘V into the
    /// app that was frontmost. Without Accessibility trust it only copies.
    func paste(_ item: ClipboardItem) {
        clipboard.copyToPasteboard(item)
        close()
        guard AXIsProcessTrusted() else { return }
        // The panel resigns key first; the frontmost app never lost focus.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            Self.postCommandV()
        }
    }

    func copy(_ item: ClipboardItem) {
        clipboard.copyToPasteboard(item)
    }

    nonisolated static func postCommandV() {
        let source = CGEventSource(stateID: .combinedSessionState)
        let v: CGKeyCode = 9
        let down = CGEvent(keyboardEventSource: source, virtualKey: v, keyDown: true)
        let up = CGEvent(keyboardEventSource: source, virtualKey: v, keyDown: false)
        down?.flags = .maskCommand
        up?.flags = .maskCommand
        down?.post(tap: .cgSessionEventTap)
        up?.post(tap: .cgSessionEventTap)
    }
}
