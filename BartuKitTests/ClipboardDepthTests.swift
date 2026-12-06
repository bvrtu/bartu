import AppKit
import CryptoKit
import Foundation
import Testing
@testable import BartuKit

@MainActor
@Suite("Clipboard depth")
struct ClipboardDepthTests {
    private func make(policy: ClipboardPolicy = ClipboardPolicy(), persists: Bool = false)
        -> (ClipboardStore, URL, InMemoryClipboardKeyStore) {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("clip-\(UUID().uuidString).json")
        let store = ClipboardStore(pasteboard: NSPasteboard(name: .init("test-\(UUID().uuidString)")), fileURL: file)
        let keys = InMemoryClipboardKeyStore()
        store.vault = ClipboardVault(keys: keys)
        store.policy = { policy }
        store.persists = { persists }
        return (store, file, keys)
    }

    private func text(_ value: String, at seconds: TimeInterval = 0, from source: String? = nil) -> ClipboardItem {
        ClipboardItem(id: UUID(), kind: .text, text: value, imageData: nil,
                      capturedAt: Date(timeIntervalSinceReferenceDate: seconds), sourceBundleIdentifier: source)
    }

    @Test func policySkipsIgnoredAppsImagesAndFiles() {
        let date = Date()
        var policy = ClipboardPolicy(ignoredApps: ["com.example.secret"])
        #expect(ClipboardReader.item(types: [], fileURLs: [], string: "hi", imageData: { nil },
                                     source: "com.example.secret", at: date, policy: policy) == nil)
        #expect(ClipboardReader.item(types: [], fileURLs: [], string: "hi", imageData: { nil },
                                     source: "com.apple.keychainaccess", at: date, policy: policy) == nil)
        #expect(ClipboardReader.item(types: [], fileURLs: [], string: "hi", imageData: { nil },
                                     source: "com.example.editor", at: date, policy: policy) != nil)
        policy.captureImages = false
        #expect(ClipboardReader.item(types: [], fileURLs: [], string: nil, imageData: { Data([1, 2]) },
                                     source: nil, at: date, policy: policy) == nil)
        policy.captureFiles = false
        // A copied file is skipped, not recorded as its name.
        #expect(ClipboardReader.item(types: [], fileURLs: [URL(fileURLWithPath: "/tmp/a.txt")], string: "a.txt",
                                     imageData: { nil }, source: nil, at: date, policy: policy) == nil)
    }

    @Test func privateModeRecordsNothing() {
        let (store, _, _) = make()
        let board = NSPasteboard(name: .init("private-\(UUID().uuidString)"))
        let privateStore = ClipboardStore(pasteboard: board, fileURL: FileManager.default.temporaryDirectory.appendingPathComponent("p.json"))
        privateStore.privateMode = true
        board.clearContents()
        board.setString("secret", forType: .string)
        privateStore.poll()
        #expect(privateStore.items.isEmpty)
        privateStore.privateMode = false
        board.clearContents()
        board.setString("public", forType: .string)
        privateStore.poll()
        #expect(privateStore.items.map(\.text) == ["public"])
        #expect(store.items.isEmpty)
    }

    @Test func countLimitKeepsPinsAndBoards() {
        let (store, _, _) = make(policy: ClipboardPolicy(maxItems: 3))
        let board = store.createBoard(named: "Snippets")
        store.insert(text("filed", at: 0))
        store.file(store.items[0].id, in: board.id)
        store.insert(text("pinned", at: 1))
        store.togglePin(store.items[0].id)
        for index in 0..<6 { store.insert(text("item \(index)", at: Double(10 + index))) }
        let loose = store.items.filter { !$0.isKept }.compactMap(\.text)
        #expect(loose == ["item 5", "item 4", "item 3"])
        #expect(store.items.contains { $0.text == "filed" })
        #expect(store.items.contains { $0.text == "pinned" })
    }

    @Test func expiryRemovesOnlyLooseOldItems() {
        let (store, _, _) = make(policy: ClipboardPolicy(expiry: .hour))
        let now = Date(timeIntervalSinceReferenceDate: 10_000)
        store.now = { now }
        store.insert(text("old", at: 10_000 - 7200))
        store.insert(text("old pinned", at: 10_000 - 7200))
        store.togglePin(store.items.first { $0.text == "old pinned" }!.id)
        store.insert(text("fresh", at: 10_000 - 60))
        store.pruneExpired()
        #expect(Set(store.items.compactMap(\.text)) == ["old pinned", "fresh"])
    }

    @Test func boardsFilterRenameAndDelete() {
        let (store, _, _) = make()
        let board = store.createBoard(named: "  ")
        #expect(board.name == "Board 1")
        store.renameBoard(board.id, to: "Work")
        store.insert(text("a"))
        store.insert(text("b", at: 1))
        store.file(store.items.first { $0.text == "a" }!.id, in: board.id)
        store.boardFilter = board.id
        #expect(store.visibleItems.compactMap(\.text) == ["a"])
        store.deleteBoard(board.id)
        #expect(store.boards.isEmpty)
        #expect(store.boardFilter == nil)
        #expect(store.items.allSatisfy { $0.boardID == nil })
        #expect(store.items.count == 2) // items stay
    }

    @Test func encryptedHistoryRoundTripsAndIsNotPlaintext() throws {
        let (store, file, keys) = make(policy: ClipboardPolicy(encrypted: true), persists: true)
        let board = store.createBoard(named: "Keys")
        store.insert(text("top secret phrase"))
        store.file(store.items[0].id, in: board.id)
        let data = try Data(contentsOf: file)
        #expect(ClipboardVault.isSealed(data))
        #expect(!String(decoding: data, as: UTF8.self).contains("top secret"))
        #expect(keys.key != nil)

        let reopened = ClipboardStore(pasteboard: NSPasteboard(name: .init("r-\(UUID().uuidString)")), fileURL: file)
        reopened.vault = ClipboardVault(keys: keys)
        reopened.policy = { ClipboardPolicy(encrypted: true) }
        reopened.persists = { true }
        reopened.start()
        reopened.stop()
        #expect(reopened.items.compactMap(\.text) == ["top secret phrase"])
        #expect(reopened.boards.map(\.name) == ["Keys"])
        try? FileManager.default.removeItem(at: file)
    }

    @Test func turningEncryptionOffRewritesPlainAndDropsKey() throws {
        var policy = ClipboardPolicy(encrypted: true)
        let (store, file, keys) = make(persists: true)
        store.policy = { policy }
        store.insert(text("hello"))
        #expect(ClipboardVault.isSealed(try Data(contentsOf: file)))
        policy.encrypted = false
        store.persistenceChanged()
        #expect(!ClipboardVault.isSealed(try Data(contentsOf: file)))
        #expect(keys.key == nil)
        try? FileManager.default.removeItem(at: file)
    }

    @Test func missingKeyMovesFileAsideInsteadOfOverwriting() throws {
        let (store, file, _) = make(policy: ClipboardPolicy(encrypted: true), persists: true)
        store.insert(text("keep me"))
        let reopened = ClipboardStore(pasteboard: NSPasteboard(name: .init("m-\(UUID().uuidString)")), fileURL: file)
        reopened.vault = ClipboardVault(keys: InMemoryClipboardKeyStore()) // other key store: no key
        reopened.policy = { ClipboardPolicy(encrypted: true) }
        reopened.persists = { true }
        reopened.start()
        reopened.stop()
        #expect(reopened.items.isEmpty)
        let aside = file.deletingPathExtension().appendingPathExtension("unreadable")
        #expect(FileManager.default.fileExists(atPath: aside.path))
        try? FileManager.default.removeItem(at: aside)
    }

    @Test func legacyArrayFileStillLoads() throws {
        let items = [text("legacy")]
        let data = try JSONEncoder().encode(items)
        let archive = try #require(ClipboardArchive.decode(data))
        #expect(archive.items.compactMap(\.text) == ["legacy"])
        #expect(archive.boards.isEmpty)
    }

    @Test func tamperedCiphertextFails() throws {
        let vault = ClipboardVault(keys: InMemoryClipboardKeyStore())
        var sealed = try vault.seal(Data("abc".utf8))
        sealed[sealed.count - 1] ^= 0xFF
        #expect(throws: (any Error).self) { try vault.open(sealed) }
    }
}
