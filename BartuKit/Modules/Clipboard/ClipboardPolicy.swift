import CryptoKit
import Foundation
import Security

/// What clipboard history records and how long it keeps it. Built from
/// settings; pure, so capture decisions are testable.
struct ClipboardPolicy: Equatable, Sendable {
    /// Apps whose copies are never recorded (bundle identifiers).
    var ignoredApps: Set<String> = []
    var expiry: ClipboardExpiry = .never
    /// Unpinned, unfiled items kept (oldest dropped first).
    var maxItems = ClipboardPolicy.defaultMaxItems
    var captureImages = true
    var captureFiles = true
    /// Persisted history is encrypted at rest (only meaningful when it is saved).
    var encrypted = false

    static let defaultMaxItems = 60
    static let maxItemsOptions = [25, 60, 100, 200, 500]
    /// Always ignored: Apple's password apps (they mark copies concealed too,
    /// this is a second line).
    static let alwaysIgnored: Set<String> = ["com.apple.keychainaccess", "com.apple.Passwords"]

    func ignores(_ bundleIdentifier: String?) -> Bool {
        guard let bundleIdentifier else { return false }
        return Self.alwaysIgnored.contains(bundleIdentifier) || ignoredApps.contains(bundleIdentifier)
    }
}

enum ClipboardExpiry: String, CaseIterable, Identifiable, Sendable {
    case never, hour, day, week, month

    var id: String { rawValue }

    var interval: TimeInterval? {
        switch self {
        case .never: nil
        case .hour: 3600
        case .day: 86_400
        case .week: 7 * 86_400
        case .month: 30 * 86_400
        }
    }

    var label: String {
        switch self {
        case .never: "Never (count limit only)"
        case .hour: "After 1 hour"
        case .day: "After 1 day"
        case .week: "After 1 week"
        case .month: "After 30 days"
        }
    }
}

/// A named collection. Items filed in a board are kept like pins: never
/// expired or dropped by the count limit.
struct ClipboardBoard: Identifiable, Equatable, Codable, Sendable {
    let id: UUID
    var name: String
}

/// On-disk form of persisted history (version 2 adds boards). Version 1 was
/// a bare item array and is still read.
struct ClipboardArchive: Codable, Equatable {
    var version = 2
    var boards: [ClipboardBoard]
    var items: [ClipboardItem]

    static func decode(_ data: Data) -> ClipboardArchive? {
        let decoder = JSONDecoder()
        if let archive = try? decoder.decode(ClipboardArchive.self, from: data) { return archive }
        if let items = try? decoder.decode([ClipboardItem].self, from: data) { return ClipboardArchive(boards: [], items: items) }
        return nil
    }
}

// MARK: - Encryption at rest

/// Holds the history key. The Keychain in the app; memory in tests.
protocol ClipboardKeyStore: AnyObject {
    func load() -> SymmetricKey?
    func save(_ key: SymmetricKey) -> Bool
    func delete()
    /// An item exists, whether or not it can be read (no prompt).
    func exists() -> Bool
    /// A key from an earlier product identity exists but couldn't be read:
    /// a new key must not be made (it would orphan the old history).
    var hasUnreadableLegacyKey: Bool { get }
}

extension ClipboardKeyStore {
    var hasUnreadableLegacyKey: Bool { false }
}

/// Current store first; a key found only under an earlier identity's
/// service (NotchNotifications → Bartu) is copied once to the current
/// service, verified by reading it back, and the legacy item is kept as a
/// fallback. Reading the legacy item may show macOS's Keychain access
/// dialog once (the item belongs to the old app's signature).
final class MigratingClipboardKeyStore: ClipboardKeyStore {
    let current: ClipboardKeyStore
    let legacy: [ClipboardKeyStore]

    init(current: ClipboardKeyStore, legacy: [ClipboardKeyStore]) {
        self.current = current
        self.legacy = legacy
    }

    func load() -> SymmetricKey? {
        if let key = current.load() { return key }
        for store in legacy {
            guard let key = store.load() else { continue }
            if current.save(key), current.load().map({ Self.same($0, key) }) == true {
                Log.app.notice("[Migration] clipboard key copied to the \(ProductIdentity.displayName, privacy: .public) Keychain service")
            }
            return key
        }
        return nil
    }

    func save(_ key: SymmetricKey) -> Bool { current.save(key) }
    func delete() { current.delete() } // the legacy item belongs to the old app
    func exists() -> Bool { current.exists() || legacy.contains { $0.exists() } }

    var hasUnreadableLegacyKey: Bool {
        !current.exists() && legacy.contains { $0.exists() && $0.load() == nil }
    }

    static func same(_ a: SymmetricKey, _ b: SymmetricKey) -> Bool {
        a.withUnsafeBytes { Data($0) } == b.withUnsafeBytes { Data($0) }
    }

    /// The real stores: Bartu's service, then earlier identities'.
    static func keychain() -> MigratingClipboardKeyStore {
        MigratingClipboardKeyStore(current: KeychainClipboardKeyStore(),
                                   legacy: ProductIdentity.legacyClipboardKeychainServices.map { KeychainClipboardKeyStore(service: $0) })
    }
}

/// A 256-bit key as a generic password in the login Keychain (this device
/// only, available while unlocked).
final class KeychainClipboardKeyStore: ClipboardKeyStore {
    let service: String
    let account = "history-key"

    init(service: String = ProductIdentity.clipboardKeychainService) {
        self.service = service
    }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    func load() -> SymmetricKey? {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &result) == errSecSuccess, let data = result as? Data,
              data.count == 32 else { return nil }
        return SymmetricKey(data: data)
    }

    func save(_ key: SymmetricKey) -> Bool {
        delete()
        var attributes = query
        attributes[kSecValueData as String] = key.withUnsafeBytes { Data($0) }
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        attributes[kSecAttrLabel as String] = "\(ProductIdentity.displayName) clipboard history key"
        return SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess
    }

    func delete() {
        SecItemDelete(query as CFDictionary)
    }

    func exists() -> Bool {
        var request = query
        request[kSecReturnAttributes as String] = true // attributes only: never prompts
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        return SecItemCopyMatching(request as CFDictionary, nil) == errSecSuccess
    }
}

final class InMemoryClipboardKeyStore: ClipboardKeyStore {
    private(set) var key: SymmetricKey?
    func load() -> SymmetricKey? { key }
    func save(_ key: SymmetricKey) -> Bool { self.key = key; return true }
    func delete() { key = nil }
    func exists() -> Bool { key != nil }
}

/// Tests: an item that exists but can't be read (access denied).
final class UnreadableClipboardKeyStore: ClipboardKeyStore {
    func load() -> SymmetricKey? { nil }
    func save(_ key: SymmetricKey) -> Bool { false }
    func delete() {}
    func exists() -> Bool { true }
}

/// AES-GCM (CryptoKit) with a random per-install key from `ClipboardKeyStore`.
/// File layout: magic "NNCLIPv1" + nonce + ciphertext + tag. Protects the
/// history file if it is copied off the Mac or read without the Keychain;
/// it does not protect against software running as you that the Keychain
/// lets read the key.
struct ClipboardVault {
    enum VaultError: Error {
        case noKey, damaged
        /// The key of an earlier identity exists but isn't readable yet.
        case legacyKeyUnavailable
    }

    static let magic = Data("NNCLIPv1".utf8)
    let keys: ClipboardKeyStore

    static func isSealed(_ data: Data) -> Bool { data.starts(with: magic) }

    func seal(_ plaintext: Data) throws -> Data {
        let key = try keys.load() ?? makeKey()
        guard let combined = try AES.GCM.seal(plaintext, using: key).combined else { throw VaultError.damaged }
        return Self.magic + combined
    }

    func open(_ data: Data) throws -> Data {
        guard Self.isSealed(data) else { throw VaultError.damaged }
        guard let key = keys.load() else { throw VaultError.noKey }
        let box = try AES.GCM.SealedBox(combined: data.dropFirst(Self.magic.count))
        return try AES.GCM.open(box, using: key)
    }

    private func makeKey() throws -> SymmetricKey {
        // Never replace a key we merely can't read yet: the history
        // encrypted with it would become unreadable.
        guard !keys.hasUnreadableLegacyKey else { throw VaultError.legacyKeyUnavailable }
        let key = SymmetricKey(size: .bits256)
        guard keys.save(key) else { throw VaultError.noKey }
        return key
    }
}
