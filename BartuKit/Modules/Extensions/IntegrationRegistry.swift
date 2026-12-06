import CryptoKit
import Observation
import Foundation
import Security

/// Where token digests live. The Keychain in the app; memory in tests.
protocol IntegrationCredentialStore: AnyObject {
    func save(digest: Data, for integration: String) -> Bool
    func digest(for integration: String) -> Data?
    func delete(_ integration: String)
}

/// Token digests (SHA-256) as generic passwords in the login Keychain,
/// service `ProductIdentity.keychainNamespace`, account = integration id.
/// The raw token is never stored by the app.
final class KeychainCredentialStore: IntegrationCredentialStore {
    let service: String

    init(service: String = ProductIdentity.keychainNamespace) {
        self.service = service
    }

    private func query(_ integration: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: integration]
    }

    func save(digest: Data, for integration: String) -> Bool {
        delete(integration)
        var attributes = query(integration)
        attributes[kSecValueData as String] = digest
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        attributes[kSecAttrLabel as String] = "\(ProductIdentity.displayName) integration"
        return SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess
    }

    func digest(for integration: String) -> Data? {
        var request = query(integration)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &result) == errSecSuccess else { return nil }
        return result as? Data
    }

    func delete(_ integration: String) {
        SecItemDelete(query(integration) as CFDictionary)
    }
}

/// Current service first; a digest found only under an earlier identity's
/// service is copied to the current one (verified) and the legacy item is
/// kept. Revocation doesn't depend on it: revoked / forgotten integrations
/// are refused by the registry's metadata before any digest is read.
final class MigratingCredentialStore: IntegrationCredentialStore {
    let current: IntegrationCredentialStore
    let legacy: [IntegrationCredentialStore]

    init(current: IntegrationCredentialStore, legacy: [IntegrationCredentialStore]) {
        self.current = current
        self.legacy = legacy
    }

    func save(digest: Data, for integration: String) -> Bool { current.save(digest: digest, for: integration) }

    func digest(for integration: String) -> Data? {
        if let digest = current.digest(for: integration) { return digest }
        for store in legacy {
            guard let digest = store.digest(for: integration) else { continue }
            if current.save(digest: digest, for: integration), current.digest(for: integration) == digest {
                Log.app.notice("[Migration] integration credential copied to the current Keychain service")
            }
            return digest
        }
        return nil
    }

    func delete(_ integration: String) { current.delete(integration) }

    /// The real stores: Bartu's service, then earlier identities'.
    static func keychain() -> MigratingCredentialStore {
        MigratingCredentialStore(current: KeychainCredentialStore(),
                                 legacy: ProductIdentity.legacyKeychainNamespaces.map { KeychainCredentialStore(service: $0) })
    }
}

final class InMemoryCredentialStore: IntegrationCredentialStore {
    private(set) var digests: [String: Data] = [:]
    func save(digest: Data, for integration: String) -> Bool { digests[integration] = digest; return true }
    func digest(for integration: String) -> Data? { digests[integration] }
    func delete(_ integration: String) { digests[integration] = nil }
}

/// Who a client is, beyond its token: the code-signing identity of the app
/// it runs in (or of its executable), else the executable path.
struct CodeIdentity: Equatable, Hashable, Codable, Sendable {
    /// "TEAMID:com.example.app", "noteam:<identifier>" (Apple platform binaries,
    /// ad-hoc code) or "path:<executable>" (unsigned).
    let binding: String
    let displayName: String

    /// Reads the signature of the enclosing app, else the executable.
    static func of(_ sender: ActivitySender) -> CodeIdentity {
        let path = sender.appPath ?? sender.executable
        let name = sender.displayName
        guard let info = signingInfo(path: path) else {
            return CodeIdentity(binding: "path:" + path, displayName: name)
        }
        if let team = info.team { return CodeIdentity(binding: "\(team):\(info.identifier)", displayName: name) }
        return CodeIdentity(binding: "noteam:\(info.identifier)", displayName: name)
    }

    private static func signingInfo(path: String) -> (identifier: String, team: String?)? {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, [], &code) == errSecSuccess, let code else { return nil }
        // The signature must be valid for the identity to mean anything.
        guard SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSBasicValidateOnly), nil) == errSecSuccess else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dictionary = info as? [String: Any],
              let identifier = dictionary[kSecCodeInfoIdentifier as String] as? String else { return nil }
        return (identifier, dictionary[kSecCodeInfoTeamIdentifier as String] as? String)
    }
}

/// A registered integration (non-secret metadata; the token digest is in
/// the credential store).
struct Integration: Codable, Equatable, Identifiable, Sendable {
    let id: String
    var name: String
    let identity: CodeIdentity
    let createdAt: Date
    var lastUsedAt: Date?
    var revokedAt: Date?
    var isRevoked: Bool { revokedAt != nil }
}

/// Registered integrations: mint, authenticate, rotate, revoke.
@MainActor
@Observable
final class IntegrationRegistry {
    enum AuthError: Error, Equatable { case unknownIntegration, revoked, unauthenticated, identityMismatch }

    private(set) var integrations: [String: Integration] = [:]
    @ObservationIgnored private let store: IntegrationCredentialStore
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored var now: () -> Date = Date.init
    static let defaultsKey = "activityIntegrations"
    static let tokenBytes = 32

    init(store: IntegrationCredentialStore, defaults: UserDefaults = .standard) {
        self.store = store
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.defaultsKey),
           let saved = try? JSONDecoder().decode([String: Integration].self, from: data) {
            integrations = saved
        }
    }

    /// Registers a new integration bound to `identity`; returns its id and
    /// the raw token, which is given to the client once and never stored.
    func register(name: String, identity: CodeIdentity) -> (id: String, token: String)? {
        let id = "int_" + Self.randomString(bytes: 9)
        let token = Self.randomString(bytes: Self.tokenBytes)
        guard store.save(digest: Self.digest(token), for: id) else { return nil }
        integrations[id] = Integration(id: id, name: String(name.prefix(40)), identity: identity, createdAt: now())
        persist()
        return (id, token)
    }

    /// Checks integration id, token and caller identity.
    func authenticate(integration id: String?, token: String?, identity: CodeIdentity) -> Result<Integration, AuthError> {
        guard let id, var integration = integrations[id] else { return .failure(.unknownIntegration) }
        guard !integration.isRevoked else { return .failure(.revoked) }
        guard let token, let expected = store.digest(for: id), Self.constantTimeEqual(Self.digest(token), expected) else {
            return .failure(.unauthenticated)
        }
        guard integration.identity.binding == identity.binding else { return .failure(.identityMismatch) }
        integration.lastUsedAt = now()
        integrations[id] = integration
        persist()
        return .success(integration)
    }

    /// Replaces the token (the old one stops working immediately).
    func rotate(_ id: String) -> String? {
        guard let integration = integrations[id], !integration.isRevoked else { return nil }
        let token = Self.randomString(bytes: Self.tokenBytes)
        guard store.save(digest: Self.digest(token), for: id) else { return nil }
        return token
    }

    /// Revokes: the digest is deleted and the record kept (as revoked) so
    /// Settings can show it until forgotten.
    func revoke(_ id: String) {
        guard var integration = integrations[id] else { return }
        store.delete(id)
        integration.revokedAt = now()
        integrations[id] = integration
        persist()
    }

    func forget(_ id: String) {
        store.delete(id)
        integrations[id] = nil
        persist()
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(integrations) { defaults.set(data, forKey: Self.defaultsKey) }
    }

    // MARK: - Crypto helpers

    static func digest(_ token: String) -> Data {
        Data(SHA256.hash(data: Data(token.utf8)))
    }

    static func constantTimeEqual(_ lhs: Data, _ rhs: Data) -> Bool {
        guard lhs.count == rhs.count else { return false }
        var difference: UInt8 = 0
        for (a, b) in zip(lhs, rhs) { difference |= a ^ b }
        return difference == 0
    }

    /// URL-safe base64 of `bytes` cryptographically random bytes.
    static func randomString(bytes: Int) -> String {
        var data = Data(count: bytes)
        let status = data.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, bytes, $0.baseAddress!) }
        precondition(status == errSecSuccess, "SecRandomCopyBytes failed")
        return data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}
