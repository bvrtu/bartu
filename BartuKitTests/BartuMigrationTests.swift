import AppKit
import CryptoKit
import Foundation
import Testing
@testable import BartuKit

@MainActor
@Suite("Bartu Keychain migration")
struct BartuKeychainMigrationTests {
    @Test func clipboardKeyIsCopiedOnceAndVerified() {
        let legacy = InMemoryClipboardKeyStore()
        let old = SymmetricKey(size: .bits256)
        _ = legacy.save(old)
        let current = InMemoryClipboardKeyStore()
        let store = MigratingClipboardKeyStore(current: current, legacy: [legacy])
        let loaded = store.load()
        #expect(loaded.map { MigratingClipboardKeyStore.same($0, old) } == true)
        #expect(current.key.map { MigratingClipboardKeyStore.same($0, old) } == true) // copied
        #expect(legacy.key != nil)                                                     // legacy kept
        store.delete()
        #expect(current.key == nil && legacy.key != nil) // never deletes the old app's item
    }

    @Test func encryptedHistoryStaysReadableAfterTheRename() throws {
        // NotchNotifications wrote this history with its key.
        let legacy = InMemoryClipboardKeyStore()
        let oldVault = ClipboardVault(keys: legacy)
        let sealed = try oldVault.seal(Data("clipboard history".utf8))
        // Bartu starts with an empty Keychain service of its own.
        let bartu = ClipboardVault(keys: MigratingClipboardKeyStore(current: InMemoryClipboardKeyStore(), legacy: [legacy]))
        #expect(try bartu.open(sealed) == Data("clipboard history".utf8))
        // And keeps using the same key for new writes.
        let resealed = try bartu.seal(Data("new".utf8))
        #expect(try oldVault.open(resealed) == Data("new".utf8))
    }

    @Test func neverMakesANewKeyWhenTheOldOneIsUnreadable() {
        let store = MigratingClipboardKeyStore(current: InMemoryClipboardKeyStore(), legacy: [UnreadableClipboardKeyStore()])
        #expect(store.hasUnreadableLegacyKey)
        let vault = ClipboardVault(keys: store)
        #expect(throws: ClipboardVault.VaultError.self) { try vault.seal(Data("x".utf8)) }
        #expect((store.current as! InMemoryClipboardKeyStore).key == nil)
    }

    @Test func cleanInstallMakesAKey() throws {
        let store = MigratingClipboardKeyStore(current: InMemoryClipboardKeyStore(), legacy: [InMemoryClipboardKeyStore()])
        #expect(!store.hasUnreadableLegacyKey)
        _ = try ClipboardVault(keys: store).seal(Data("x".utf8))
        #expect(store.current.exists())
    }

    @Test func integrationDigestsCarryOver() throws {
        let legacy = InMemoryCredentialStore()
        let current = InMemoryCredentialStore()
        let suite = UserDefaults(suiteName: "reg-\(UUID().uuidString)")!
        let registry = IntegrationRegistry(store: legacy, defaults: suite)
        let identity = CodeIdentity(binding: "TEAM:com.example.agent", displayName: "Agent")
        let (id, token) = try #require(registry.register(name: "agent", identity: identity))
        // Same metadata (migrated preferences), Bartu's Keychain service.
        let migrated = MigratingCredentialStore(current: current, legacy: [legacy])
        let bartu = IntegrationRegistry(store: migrated, defaults: suite)
        #expect((try? bartu.authenticate(integration: id, token: token, identity: identity).get()) != nil)
        #expect(current.digests[id] != nil)    // copied
        #expect(legacy.digests[id] != nil)     // kept
        #expect(current.digests[id] != Data(token.utf8)) // a digest, never the token
    }
}

@Suite("Legacy socket alias")
struct LegacySocketAliasTests {
    private func folder() -> URL {
        // Short path: sun_path is 104 bytes.
        let url = URL(fileURLWithPath: "/tmp/nn-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func legacyPathReachesTheSameServer() throws {
        let root = folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let legacyFolder = root.appendingPathComponent("old", isDirectory: true)
        try FileManager.default.createDirectory(at: legacyFolder, withIntermediateDirectories: true)
        let path = root.appendingPathComponent("new/a.sock").path
        let alias = legacyFolder.appendingPathComponent("a.sock").path
        let server = ActivitySocketServer(path: path, legacyAliases: [alias])
        try server.start()
        #expect(ActivitySocketServer.isLive(path))
        #expect(ActivitySocketServer.isLive(alias))                // the old path answers
        let destination = try FileManager.default.destinationOfSymbolicLink(atPath: alias)
        #expect(destination == path)
        let mode = (try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? NSNumber)?.intValue
        #expect(mode == 0o600)                                     // still owner-only
        server.stop()
        #expect(!FileManager.default.fileExists(atPath: alias))    // removed with the server
    }

    @Test func aLiveOldAppSocketIsLeftAlone() throws {
        let root = folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let oldServer = ActivitySocketServer(path: root.appendingPathComponent("old/a.sock").path)
        try oldServer.start()
        defer { oldServer.stop() }
        let server = ActivitySocketServer(path: root.appendingPathComponent("new/a.sock").path,
                                          legacyAliases: [root.appendingPathComponent("old/a.sock").path])
        try server.start()
        defer { server.stop() }
        var info = stat()
        #expect(lstat(root.appendingPathComponent("old/a.sock").path, &info) == 0)
        #expect((info.st_mode & S_IFMT) == S_IFSOCK) // not replaced by a symlink
    }

    @Test func noAliasWithoutTheLegacyFolder() throws {
        let root = folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let alias = root.appendingPathComponent("gone/a.sock").path
        let server = ActivitySocketServer(path: root.appendingPathComponent("new/a.sock").path, legacyAliases: [alias])
        try server.start()
        defer { server.stop() }
        #expect(!FileManager.default.fileExists(atPath: alias))
    }
}
