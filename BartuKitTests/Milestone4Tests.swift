import AppKit
import Foundation
import Testing
import UniformTypeIdentifiers
@testable import BartuKit

private func tempFolder() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("m4-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func makeFile(_ name: String, in folder: URL, data: Data = Data("x".utf8)) throws -> URL {
    let url = folder.appendingPathComponent(name)
    try data.write(to: url)
    return url
}

private func pngData(width: Int = 8, height: Int = 8) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    return rep.representation(using: .png, properties: [:])!
}

@MainActor
private func store(_ defaults: UserDefaults, retention: ShelfRetention = .untilQuit, now: Date = Date(), generated: URL? = nil) throws -> ShelfStore {
    let store = ShelfStore(defaults: defaults, generatedDirectory: try generated ?? tempFolder())
    store.retention = { retention }
    store.now = { now }
    return store
}

@MainActor
@Suite("Shelf")
struct ShelfTests {
    let defaults = UserDefaults(suiteName: "m4-\(UUID().uuidString)")!

    @Test func addsReferencesNotCopies() throws {
        let folder = try tempFolder()
        let file = try makeFile("a.txt", in: folder)
        let shelf = try store(defaults)
        #expect(shelf.add([file]) == 1)
        #expect(shelf.items.first?.resolvedURL()?.standardizedFileURL == file.standardizedFileURL)
        // No copy anywhere: the only file is the original.
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["a.txt"])
    }

    @Test func bookmarkFollowsRename() throws {
        let folder = try tempFolder()
        let file = try makeFile("before.txt", in: folder)
        let shelf = try store(defaults)
        shelf.add([file])
        let renamed = folder.appendingPathComponent("after.txt")
        try FileManager.default.moveItem(at: file, to: renamed)
        #expect(shelf.items.first?.resolvedURL()?.lastPathComponent == "after.txt")
    }

    @Test func duplicatesMoveToFrontAndGoneFilesArePruned() throws {
        let folder = try tempFolder()
        let a = try makeFile("a.txt", in: folder), b = try makeFile("b.txt", in: folder)
        let shelf = try store(defaults)
        shelf.add([a, b])
        shelf.add([a])
        #expect(shelf.items.map(\.name) == ["a.txt", "b.txt"])
        try FileManager.default.removeItem(at: b)
        shelf.prune()
        #expect(shelf.items.map(\.name) == ["a.txt"])
    }

    @Test func retentionExpiresAndPersistsOnlyWhenTimed() throws {
        let folder = try tempFolder()
        let file = try makeFile("a.txt", in: folder)
        let start = Date(timeIntervalSinceReferenceDate: 0)
        var now = start
        let shelf = try store(defaults, retention: .oneHour)
        shelf.now = { now }
        shelf.add([file])
        #expect(defaults.data(forKey: "shelfItems") != nil)

        let restored = try store(defaults, retention: .oneHour, now: start.addingTimeInterval(60))
        restored.restore()
        #expect(restored.items.count == 1)

        now = start.addingTimeInterval(3601)
        shelf.prune()
        #expect(shelf.items.isEmpty)

        let memoryOnly = try store(defaults, retention: .untilQuit)
        memoryOnly.add([file])
        #expect(defaults.data(forKey: "shelfItems") == nil)
    }

    @Test func selectionClickCommandShift() throws {
        let folder = try tempFolder()
        let urls = try (0..<4).map { try makeFile("\($0).txt", in: folder) }
        let shelf = try store(defaults)
        shelf.add(urls) // items: 3, 2, 1, 0
        let ids = shelf.items.map(\.id)
        shelf.select(ids[0], extend: false, range: false)
        #expect(shelf.selection == [ids[0]])
        shelf.select(ids[2], extend: true, range: false)
        #expect(shelf.selection == [ids[0], ids[2]])
        shelf.select(ids[3], extend: false, range: true)
        #expect(shelf.selection == Set(ids))
        shelf.select(ids[1], extend: false, range: false)
        #expect(shelf.selection == [ids[1]])
    }

    @Test func removingGeneratedFileDeletesOnlyOurCopy() throws {
        let generated = try tempFolder()
        let original = try makeFile("orig.txt", in: try tempFolder())
        let converted = try makeFile("conv.png", in: generated)
        let shelf = try store(defaults, generated: generated)
        shelf.add([original])
        shelf.add([converted], generated: true)
        shelf.clear()
        #expect(FileManager.default.fileExists(atPath: original.path))
        #expect(!FileManager.default.fileExists(atPath: converted.path))
    }
}

@Suite("Shelf conversions")
struct ShelfConversionTests {
    @Test func onlyApplicableAndSupportedConversions() throws {
        let folder = try tempFolder()
        let png = try makeFile("a.png", in: folder, data: pngData())
        let txt = try makeFile("b.txt", in: folder)
        let writable: Set<String> = [UTType.png.identifier, UTType.jpeg.identifier]
        let forPNG = ShelfConverter.available(for: [png], writable: writable)
        #expect(forPNG.contains(.jpeg))
        #expect(!forPNG.contains(.png)) // already PNG
        #expect(!forPNG.contains(.heic)) // not writable in this fake build
        #expect(forPNG.contains(.imagesToPDF))
        #expect(ShelfConverter.available(for: [png, txt], writable: writable).isEmpty)
        #expect(ShelfConverter.available(for: [], writable: writable).isEmpty)
    }

    @Test func realConversionsWriteNewFilesOnly() throws {
        let folder = try tempFolder(), output = try tempFolder()
        let png = try makeFile("photo.png", in: folder, data: pngData())
        let jpegs = try ShelfConverter.convert([png], with: .jpeg, into: output)
        #expect(jpegs.map(\.lastPathComponent) == ["photo.jpeg"])
        #expect(ShelfConverter.type(of: jpegs[0]) == .jpeg)
        let pdfs = try ShelfConverter.convert([png, png], with: .imagesToPDF, into: output)
        #expect(pdfs.first?.pathExtension == "pdf")
        let pages = try ShelfConverter.convert(pdfs, with: .pdfToPNG, into: output)
        #expect(pages.count == 2)
        #expect(FileManager.default.fileExists(atPath: png.path)) // original untouched
        // Name collisions get a suffix instead of overwriting.
        let again = try ShelfConverter.convert([png], with: .jpeg, into: output)
        #expect(again.first?.lastPathComponent == "photo 2.jpeg")
    }
}

@Suite("Clipboard reader")
struct ClipboardReaderTests {
    let now = Date(timeIntervalSinceReferenceDate: 0)

    @Test func skipsConcealedAndTransient() {
        for type in ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType", "com.agilebits.onepassword"] {
            #expect(ClipboardReader.item(types: ["public.utf8-plain-text", type], fileURLs: [], string: "hunter2",
                                         imageData: { nil }, source: nil, at: now) == nil)
        }
    }

    @Test func classifiesFilesLinksTextImages() {
        let file = ClipboardReader.item(types: [], fileURLs: [URL(fileURLWithPath: "/tmp/a.pdf")], string: "a.pdf",
                                        imageData: { nil }, source: nil, at: now)
        #expect(file?.kind == .file)
        #expect(file?.preview == "a.pdf")
        #expect(ClipboardReader.item(types: [], fileURLs: [], string: "https://apple.com/mac", imageData: { nil }, source: nil, at: now)?.kind == .link)
        #expect(ClipboardReader.item(types: [], fileURLs: [], string: "see https://apple.com", imageData: { nil }, source: nil, at: now)?.kind == .text)
        #expect(ClipboardReader.item(types: [], fileURLs: [], string: nil, imageData: { Data([1, 2]) }, source: nil, at: now)?.kind == .image)
        #expect(ClipboardReader.item(types: [], fileURLs: [], string: "   ", imageData: { nil }, source: nil, at: now) == nil)
        let huge = Data(count: ClipboardReader.maxImageBytes + 1)
        #expect(ClipboardReader.item(types: [], fileURLs: [], string: nil, imageData: { huge }, source: nil, at: now) == nil)
    }
}

@MainActor
@Suite("Clipboard history")
struct ClipboardHistoryTests {
    private func makeStore() throws -> (ClipboardStore, NSPasteboard, URL) {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("m4-test-\(UUID().uuidString)"))
        let file = try tempFolder().appendingPathComponent("history.json")
        return (ClipboardStore(pasteboard: pasteboard, fileURL: file), pasteboard, file)
    }

    private func text(_ value: String, pinned: Bool = false, age: TimeInterval = 0) -> ClipboardItem {
        ClipboardItem(id: UUID(), kind: .text, text: value, imageData: nil,
                      capturedAt: Date(timeIntervalSinceReferenceDate: 1000 - age), sourceBundleIdentifier: nil, isPinned: pinned)
    }

    @Test func capturesChangesButNotWhatWasThereBefore() throws {
        let (store, pasteboard, _) = try makeStore()
        pasteboard.clearContents()
        pasteboard.setString("before", forType: .string)
        let fresh = ClipboardStore(pasteboard: pasteboard, fileURL: try tempFolder().appendingPathComponent("h.json"))
        fresh.poll()
        #expect(fresh.items.isEmpty)
        pasteboard.clearContents()
        pasteboard.setString("hello", forType: .string)
        fresh.poll()
        #expect(fresh.items.map(\.text) == ["hello"])
        _ = store
    }

    @Test func concealedItemsAreNeverStored() throws {
        let (store, pasteboard, _) = try makeStore()
        pasteboard.clearContents()
        pasteboard.declareTypes([.string, NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")], owner: nil)
        pasteboard.setString("secret-password", forType: .string)
        store.poll()
        #expect(store.items.isEmpty)
    }

    @Test func dedupPinsAndLimit() throws {
        let (store, _, _) = try makeStore()
        store.insert(text("a"))
        store.insert(text("b"))
        store.insert(text("a"))
        #expect(store.items.map(\.text) == ["a", "b"])
        store.togglePin(store.items[1].id) // pin "b"
        for index in 0..<(ClipboardStore.maxUnpinned + 5) { store.insert(text("x\(index)")) }
        #expect(store.items.contains { $0.text == "b" && $0.isPinned })
        #expect(store.items.filter { !$0.isPinned }.count == ClipboardStore.maxUnpinned)
        store.clear()
        #expect(store.items.map(\.text) == ["b"])
    }

    @Test func searchFilterAndPinnedFirst() throws {
        let (store, _, _) = try makeStore()
        store.insert(text("Old pinned note", pinned: true, age: 500))
        store.insert(text("fresh text", age: 1))
        store.insert(ClipboardItem(id: UUID(), kind: .link, text: "https://apple.com", imageData: nil,
                                   capturedAt: Date(timeIntervalSinceReferenceDate: 999), sourceBundleIdentifier: nil))
        #expect(store.visibleItems.first?.text == "Old pinned note")
        store.filter = .link
        #expect(store.visibleItems.map(\.text) == ["https://apple.com"])
        store.filter = nil
        store.query = "FRESH"
        #expect(store.visibleItems.map(\.text) == ["fresh text"])
    }

    @Test func pastingBackIsNotRecapturedAsNew() throws {
        let (store, pasteboard, _) = try makeStore()
        store.insert(text("a"))
        store.insert(text("b"))
        store.copyToPasteboard(store.items.first { $0.text == "a" }!)
        #expect(pasteboard.string(forType: .string) == "a")
        store.poll()
        #expect(store.items.map(\.text) == ["a", "b"])
    }

    @Test func persistenceIsOptIn() throws {
        let (store, _, file) = try makeStore()
        store.insert(text("memory only"))
        #expect(!FileManager.default.fileExists(atPath: file.path))
        store.persists = { true }
        store.persistenceChanged()
        #expect(FileManager.default.fileExists(atPath: file.path))
        let reloaded = ClipboardStore(pasteboard: NSPasteboard(name: NSPasteboard.Name("m4-\(UUID().uuidString)")), fileURL: file)
        reloaded.persists = { true }
        reloaded.start()
        reloaded.stop()
        #expect(reloaded.items.map(\.text) == ["memory only"])
        store.persists = { false }
        store.persistenceChanged()
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func ageFormatting() {
        let now = Date(timeIntervalSinceReferenceDate: 100_000)
        #expect(ClipboardRow.age(of: now.addingTimeInterval(-10), now: now) == "now")
        #expect(ClipboardRow.age(of: now.addingTimeInterval(-300), now: now) == "5m")
        #expect(ClipboardRow.age(of: now.addingTimeInterval(-7200), now: now) == "2h")
        #expect(ClipboardRow.age(of: now.addingTimeInterval(-200_000), now: now) == "2d")
    }
}

@MainActor
@Suite("Dashboard interaction")
struct DashboardInteractionTests {
    private func make() -> (IslandCoordinator, ActivityEngine, ManualScheduler) {
        let scheduler = ManualScheduler()
        let engine = ActivityEngine(scheduler: scheduler)
        let coordinator = IslandCoordinator(engine: engine, scheduler: scheduler, animator: ImmediateIslandAnimator())
        coordinator.needsPanel = { true }
        return (coordinator, engine, scheduler)
    }

    @Test func dragOpensShelfAndLeavingWithoutDropCloses() {
        let (coordinator, engine, scheduler) = make()
        coordinator.dragEntered()
        #expect(coordinator.dashboard == .shelf)
        #expect(coordinator.isDropTargeted)
        #expect(engine.displayed?.content == .dashboard(.shelf))
        coordinator.dragExited()
        scheduler.advance(by: IslandTiming.hoverExitGrace + 0.01)
        #expect(coordinator.dashboard == nil)
    }

    @Test func dropKeepsShelfOpenWhilePointerInside() {
        let (coordinator, _, scheduler) = make()
        scheduler.advance(by: 0)
        coordinator.dragEntered()
        coordinator.hoverChanged(true)
        coordinator.dropCompleted()
        scheduler.advance(by: 3)
        #expect(coordinator.dashboard == .shelf)
        #expect(!coordinator.isDropTargeted)
    }

    @Test func keyboardDashboardIgnoresPointerExitAndTogglesWithShortcut() {
        let (coordinator, _, scheduler) = make()
        var changes: [(DashboardTab?, Bool)] = []
        coordinator.dashboardChanged = { changes.append(($0, $1)) }
        coordinator.toggleDashboard(.clipboard, keyFocus: true)
        #expect(coordinator.wantsKeyFocus)
        coordinator.hoverChanged(true)
        coordinator.hoverChanged(false)
        scheduler.advance(by: 5)
        #expect(coordinator.dashboard == .clipboard)
        coordinator.toggleDashboard(.clipboard, keyFocus: true)
        #expect(coordinator.dashboard == nil)
        #expect(changes.map(\.0) == [.clipboard, nil])
    }

    @Test func clickOpenedDashboardClosesAfterPointerLeaves() {
        let (coordinator, _, scheduler) = make()
        coordinator.openDashboard(.shelf)
        coordinator.hoverChanged(true)
        coordinator.hoverChanged(false)
        scheduler.advance(by: IslandTiming.expandedExitGrace + 0.01)
        #expect(coordinator.dashboard == nil)
    }

    @Test func collapseClosesDashboardAndDashboardOutranksNotifications() {
        let (coordinator, engine, _) = make()
        coordinator.openDashboard(.clipboard, keyFocus: true)
        coordinator.notificationWillShow()
        #expect(engine.displayed?.content == .dashboard(.clipboard))
        coordinator.collapse()
        #expect(coordinator.dashboard == nil)
        #expect(coordinator.notificationActive)
    }

    @Test func shelfIndicatorTapOpensShelf() {
        let (coordinator, engine, scheduler) = make()
        engine.submit(id: "shelf", priority: .ambient, presentation: .compact,
                      content: .status(StatusContent(kind: .shelf, symbol: "tray.full.fill", value: "2", accessibilityLabel: "")))
        scheduler.advance(by: IslandTiming.openDelay)
        coordinator.tapped()
        #expect(coordinator.dashboard == .shelf)
    }

    @Test func notificationsWaitWhileDashboardIsOpen() {
        let scheduler = ManualScheduler()
        let controller = NotchPresentationController(scheduler: scheduler, animator: ImmediateIslandAnimator(), timing: .immediate)
        var dashboardOpen = true
        controller.canPresent = { !dashboardOpen }
        controller.enqueue(CapturedNotification(appName: "Mail", bundleIdentifier: nil, title: "A", subtitle: nil, body: "b",
                                                appIcon: nil, source: .macApplication))
        #expect(!controller.isVisible)
        #expect(controller.queuedCount == 1)
        dashboardOpen = false
        controller.resumeIfPending()
        #expect(controller.isVisible)
        #expect(controller.current?.title == "A")
    }

    @Test func dashboardFitsPanel() {
        let geometry = NotchGeometry(kind: .physical, screenFrame: CGRect(x: 0, y: 0, width: 1512, height: 982),
                                     visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 944),
                                     notchRect: CGRect(x: 663, y: 950, width: 185, height: 32), backingScaleFactor: 2, displayID: nil)
        let panel = IslandLayoutCalculator.panelSize(for: geometry)
        for tab in DashboardTab.allCases {
            let size = ActivityLayout.dashboard(tab, notch: geometry.notchRect.size, context: .maximum).size
            #expect(size.width <= panel.width && size.height <= panel.height)
        }
    }

    @Test func dropZoneSurroundsNotch() {
        let geometry = NotchGeometry(kind: .physical, screenFrame: CGRect(x: 0, y: 0, width: 1512, height: 982),
                                     visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 944),
                                     notchRect: CGRect(x: 663, y: 950, width: 185, height: 32), backingScaleFactor: 2, displayID: nil)
        let zone = FileDragWatcher.zone(for: geometry)
        #expect(zone.contains(CGPoint(x: 756, y: 970)))
        #expect(zone.contains(CGPoint(x: 560, y: 900)))
        #expect(!zone.contains(CGPoint(x: 756, y: 500)))
    }
}
