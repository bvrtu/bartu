import AppKit
import Foundation
import Testing
@testable import BartuKit

@MainActor
private func tempShelf() -> ShelfStore {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("shelf-\(UUID().uuidString)")
    return ShelfStore(defaults: UserDefaults(suiteName: "shelf-\(UUID().uuidString)")!, generatedDirectory: directory)
}

@MainActor
private func tempClipboard() -> ClipboardStore {
    ClipboardStore(pasteboard: NSPasteboard(name: .init("test-\(UUID().uuidString)")),
                   fileURL: FileManager.default.temporaryDirectory.appendingPathComponent("clip-\(UUID().uuidString).json"))
}

private func clip(_ kind: ClipboardItem.Kind, _ text: String?, data: Data? = nil) -> ClipboardItem {
    ClipboardItem(id: UUID(), kind: kind, text: text, imageData: data, capturedAt: Date(), sourceBundleIdentifier: nil)
}

@Suite("Shelf clippings")
struct ShelfClippingTests {
    @Test func safeFileNames() {
        #expect(ShelfClippings.fileName(for: "Notes: a/b\nsecond", fallback: "Text", ext: "txt") == "Notes a b.txt")
        #expect(ShelfClippings.fileName(for: "   ", fallback: "Text", ext: "txt") == "Text.txt")
        #expect(ShelfClippings.fileName(for: String(repeating: "x", count: 99), fallback: "T", ext: "txt").count == 44)
    }

    @MainActor @Test func textLinkAndImageBecomeGeneratedFiles() throws {
        let shelf = tempShelf()
        #expect(shelf.addText("Hello shelf"))
        #expect(shelf.addLink(URL(string: "https://example.com/page")!))
        let png = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            .representation(using: .png, properties: [:])!
        #expect(shelf.addImage(png))
        #expect(shelf.items.count == 3)
        #expect(shelf.items.allSatisfy { $0.isGenerated })
        let link = try #require(shelf.items.first { $0.name.hasSuffix(".webloc") }?.resolvedURL())
        let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: link), format: nil) as? [String: String]
        #expect(plist?["URL"] == "https://example.com/page")
        // Removing a clipping deletes its generated file.
        let text = try #require(shelf.items.first { $0.name.hasSuffix(".txt") })
        let textURL = try #require(text.resolvedURL())
        shelf.remove([text.id])
        #expect(!FileManager.default.fileExists(atPath: textURL.path))
    }

    @MainActor @Test func clipboardEntriesGoToTheShelf() {
        let shelf = tempShelf()
        #expect(shelf.add(clip(.text, "copied words")))
        #expect(shelf.add(clip(.link, "https://example.org")))
        #expect(!shelf.add(clip(.text, "  ")))
        #expect(shelf.items.count == 2)
    }
}

@Suite("Clipboard premium")
struct ClipboardPremiumTests {
    @Test func searchTokens() {
        #expect(ClipboardQuery.parse("@image cat").kind == .image)
        #expect(ClipboardQuery.parse("@image cat").needle == "cat")
        #expect(ClipboardQuery.parse("find @LINK").kind == .link)
        #expect(ClipboardQuery.parse("plain words").kind == nil)
        #expect(ClipboardQuery.parse("@files").needle.isEmpty)
    }

    @MainActor @Test func tokensFilterVisibleItems() {
        let store = tempClipboard()
        store.insert(clip(.text, "cat notes"))
        store.insert(clip(.link, "https://cat.example"))
        store.query = "@link cat"
        #expect(store.visibleItems.map(\.kind) == [.link])
        store.query = "@text"
        #expect(store.visibleItems.map(\.kind) == [.text])
    }

    @MainActor @Test func copyTogetherJoinsTextAndFiles() {
        let store = tempClipboard()
        let a = clip(.text, "first"), b = clip(.link, "https://b.example"), image = clip(.image, nil, data: Data([1, 2]))
        [a, b, image].forEach(store.insert)
        #expect(store.copyTogether([a.id, b.id, image.id]) == 2)
        #expect(store.pasteboard.string(forType: .string) == "first\nhttps://b.example")

        let f1 = clip(.file, "/tmp/one"), f2 = clip(.file, "/tmp/two")
        [f1, f2].forEach(store.insert)
        #expect(store.copyTogether([f1.id, f2.id]) == 2)
        let urls = store.pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL]
        #expect(urls?.map(\.path) == ["/tmp/one", "/tmp/two"])
    }

    @MainActor @Test func selectionToggles() {
        let store = tempClipboard()
        let a = clip(.text, "a")
        store.insert(a)
        store.toggleSelection(a.id)
        #expect(store.selection == [a.id])
        store.delete(a.id)
        #expect(store.selection.isEmpty)
    }

    @Test func previewURLsStayLocal() throws {
        let urls = clip(.text, "hello").previewURLs()
        let url = try #require(urls.first)
        #expect(url.isFileURL)
        #expect(url.path.hasPrefix(FileManager.default.temporaryDirectory.path))
        #expect(clip(.image, nil).previewURLs().isEmpty)
    }

    @Test func shelfableDragTypes() {
        #expect(FileDragWatcher.isShelfable([.string]))
        #expect(FileDragWatcher.isShelfable([.fileURL]))
        #expect(!FileDragWatcher.isShelfable([.init("com.example.private")]))
    }
}
