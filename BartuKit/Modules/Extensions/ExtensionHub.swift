import AppKit
import Observation

/// Turns socket requests into island activities under an authenticated
/// trust model (`docs/INTEGRATION_SECURITY.md`):
///
/// - **Registration.** A client sends `register`; the notch asks "*App*
///   wants to connect — Allow / Deny". On Allow a random token is created,
///   returned once, and only its digest kept (Keychain). The integration is
///   bound to the code-signing identity of the app it runs in.
/// - **Every request authenticates** (integration id + token + matching
///   identity); revoked or unknown integrations are refused.
/// - **Data only.** Title, subtitle, SF Symbol, progress, state, actions.
///   Nothing a client sends is executed; a button click only reports its
///   id back to the integration that posted the activity.
/// - **Bounded.** Pending registrations, request rate per integration and
///   per connection, and the number of activities are capped. External
///   activities never outrank notifications.
@MainActor
@Observable
final class ExtensionHub {
    private(set) var activities: [String: ExternalActivity] = [:]
    let registry: IntegrationRegistry

    @ObservationIgnored private let engine: ActivityEngine
    @ObservationIgnored var now: () -> Date = Date.init
    /// Replies to a connection (the server's `send`).
    @ObservationIgnored var reply: (Int32, [String: Any]) -> Void = { _, _ in }
    /// Reads the caller's code identity (replaced in tests).
    @ObservationIgnored var identify: (ActivitySender) -> CodeIdentity = { CodeIdentity.of($0) }
    @ObservationIgnored private var pendingRegistrations: [String: [(connection: Int32, name: String)]] = [:]
    @ObservationIgnored private var pendingIdentities: [String: CodeIdentity] = [:]
    @ObservationIgnored private var connectionFor: [String: Int32] = [:]
    @ObservationIgnored private var lastSeq: [Int32: Int] = [:]
    @ObservationIgnored private var identityCache: [String: CodeIdentity] = [:]
    @ObservationIgnored private var requestLimiter = RateLimiter(capacity: 30, perSecond: 3)
    @ObservationIgnored private var registrationLimiter = RateLimiter(capacity: 3, perSecond: 1.0 / 20)

    static let maxActivities = 20
    static let maxPendingRegistrations = 8
    static let maxPendingPerIdentity = 3
    static let registrationPrefix = "register:"

    init(engine: ActivityEngine, registry: IntegrationRegistry) {
        self.engine = engine
        self.registry = registry
    }

    // MARK: - Input

    func handle(connection: Int32, sender: ActivitySender, line: Data) {
        let envelope: IntegrationProtocol.Envelope
        switch IntegrationProtocol.envelope(from: line) {
        case .failure(let code):
            reply(connection, IntegrationProtocol.error(code))
            return
        case .success(let value):
            envelope = value
        }
        let identity = identityCache[sender.trustKey] ?? identify(sender)
        identityCache[sender.trustKey] = identity
        // Fire-and-forget clients ask the server to hang up after the reply.
        let baseReply = reply
        let reply: (Int32, [String: Any]) -> Void = envelope.close == true && envelope.type != .register
            ? { connection, object in var object = object; object[ActivitySocketServer.closeKey] = true; baseReply(connection, object) }
            : baseReply

        switch envelope.type ?? .activity {
        case .register:
            register(connection: connection, identity: identity, name: envelope.name)
        case .rotate:
            guard let integration = authenticate(envelope, identity: identity, connection: connection, reply: reply) else { return }
            if let token = registry.rotate(integration.id) {
                reply(connection, ["ok": true, "type": "rotated", "integration": integration.id, "token": token,
                                   "protocolVersion": IntegrationProtocol.version])
            }
        case .activity:
            guard let integration = authenticate(envelope, identity: identity, connection: connection, reply: reply) else { return }
            guard requestLimiter.allow(integration.id, now: now()) else {
                reply(connection, IntegrationProtocol.error(.rateLimited))
                return
            }
            switch ExternalActivityRequest.parse(line) {
            case .failure(let error):
                reply(connection, IntegrationProtocol.error(Self.code(for: error)))
            case .success(let request):
                apply(request, integration: integration, connection: connection)
                reply(connection, ["ok": true, "protocolVersion": IntegrationProtocol.version])
            }
        }
    }

    func disconnected(_ connection: Int32) {
        for (key, value) in connectionFor where value == connection { connectionFor[key] = nil }
        lastSeq[connection] = nil
        for (binding, waiting) in pendingRegistrations {
            let remaining = waiting.filter { $0.connection != connection }
            pendingRegistrations[binding] = remaining.isEmpty ? nil : remaining
            if remaining.isEmpty { withdrawPrompt(binding) }
        }
    }

    private func authenticate(_ envelope: IntegrationProtocol.Envelope, identity: CodeIdentity, connection: Int32,
                              reply: (Int32, [String: Any]) -> Void) -> Integration? {
        if let seq = envelope.seq {
            if let last = lastSeq[connection], seq <= last {
                reply(connection, IntegrationProtocol.error(.replayed))
                return nil
            }
            lastSeq[connection] = seq
        }
        switch registry.authenticate(integration: envelope.integration, token: envelope.token, identity: identity) {
        case .success(let integration):
            return integration
        case .failure(let error):
            let code: IntegrationProtocol.ErrorCode = switch error {
            case .unknownIntegration: envelope.integration == nil ? .unauthenticated : .unknownIntegration
            case .revoked: .revoked
            case .unauthenticated: .unauthenticated
            case .identityMismatch: .identityMismatch
            }
            reply(connection, IntegrationProtocol.error(code))
            return nil
        }
    }

    private static func code(for error: ExternalActivityRequest.ValidationError) -> IntegrationProtocol.ErrorCode {
        switch error {
        case .malformed: .malformed
        case .missingID: .missingID
        case .missingTitle: .missingTitle
        case .tooLarge: .frameTooLarge
        }
    }

    // MARK: - Registration

    private func register(connection: Int32, identity: CodeIdentity, name: String?) {
        let waiting = pendingRegistrations[identity.binding] ?? []
        let total = pendingRegistrations.values.reduce(0) { $0 + $1.count }
        guard waiting.count < Self.maxPendingPerIdentity, total < Self.maxPendingRegistrations else {
            reply(connection, IntegrationProtocol.error(.tooManyPending))
            return
        }
        guard registrationLimiter.allow(identity.binding, now: now()) else {
            reply(connection, IntegrationProtocol.error(.rateLimited))
            return
        }
        let displayName = name.map { String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40)) }.flatMap { $0.isEmpty ? nil : $0 }
            ?? identity.displayName
        pendingRegistrations[identity.binding] = waiting + [(connection, displayName)]
        pendingIdentities[identity.binding] = identity
        askForApproval(identity, name: displayName)
        reply(connection, ["ok": true, "pending": "approval", "protocolVersion": IntegrationProtocol.version])
    }

    private func askForApproval(_ identity: CodeIdentity, name: String) {
        let id = Self.registrationPrefix + identity.binding
        guard engine.activity(id) == nil else { return }
        let prompt = ExternalActivity(
            key: id, clientID: id, senderName: identity.displayName, source: ProductIdentity.displayName,
            title: "“\(name)” wants to show activities",
            subtitle: "From \(identity.displayName). Allow only tools you trust.",
            icon: "puzzlepiece.extension.fill", state: .needsAction, progress: nil, app: nil,
            actions: [.init(id: "allow", title: "Allow"), .init(id: "deny", title: "Deny")],
            startedAt: now(), updatedAt: now()
        )
        activities[id] = prompt
        engine.submit(id: id, priority: .deviceConnection, presentation: .peek, content: .external(prompt))
    }

    private func withdrawPrompt(_ binding: String) {
        let id = Self.registrationPrefix + binding
        engine.end(id)
        activities[id] = nil
        pendingIdentities[binding] = nil
    }

    private func resolveRegistration(_ binding: String, allowed: Bool) {
        let waiting = pendingRegistrations.removeValue(forKey: binding) ?? []
        let identity = pendingIdentities[binding]
        withdrawPrompt(binding)
        for (connection, name) in waiting {
            guard allowed, let identity, let credential = registry.register(name: name, identity: identity) else {
                reply(connection, IntegrationProtocol.error(.denied))
                continue
            }
            reply(connection, ["ok": true, "type": "registered", "integration": credential.id, "token": credential.token,
                               "protocolVersion": IntegrationProtocol.version])
        }
    }

    /// Revokes an integration and removes its activities.
    func revoke(_ id: String) {
        registry.revoke(id)
        for key in activities.keys where key.hasPrefix(id + "#") {
            engine.end(key)
            activities[key] = nil
        }
    }

    func forget(_ id: String) {
        revoke(id)
        registry.forget(id)
    }

    // MARK: - Activities

    private func apply(_ request: ExternalActivityRequest, integration: Integration, connection: Int32) {
        let key = "\(integration.id)#\(request.id)"
        if request.end == true {
            engine.end(key)
            activities[key] = nil
            connectionFor[key] = nil
            return
        }
        let previous = activities[key]
        var activity = ExternalActivity(
            key: key, clientID: request.id, senderName: integration.name,
            source: request.source ?? previous?.source ?? integration.name,
            title: request.title ?? previous?.title ?? "", subtitle: request.subtitle,
            icon: request.icon ?? previous?.icon ?? "sparkles", state: request.state,
            progress: request.progress, app: request.app ?? previous?.app,
            actions: request.actions ?? [], startedAt: previous?.startedAt ?? now(), updatedAt: now()
        )
        // A new "working" run restarts the clock after a finished one.
        if previous?.state?.isFinished == true, request.state == .working { activity.startedAt = now() }
        if previous == nil, activities.count >= Self.maxActivities,
           let oldest = activities.filter({ !$0.key.hasPrefix(Self.registrationPrefix) }).min(by: { $0.value.updatedAt < $1.value.updatedAt })?.key {
            engine.end(oldest)
            activities[oldest] = nil
        }
        activities[key] = activity
        connectionFor[key] = connection
        engine.submit(id: key, priority: ExternalActivity.priority(for: request.priority, state: request.state),
                      presentation: request.state?.needsAttention == true ? .peek : .compact,
                      content: .external(activity), duration: ExternalActivity.duration(for: request))
    }

    /// A button in the card was clicked.
    func perform(action: String, on key: String) {
        if key.hasPrefix(Self.registrationPrefix) {
            resolveRegistration(String(key.dropFirst(Self.registrationPrefix.count)), allowed: action == "allow")
            return
        }
        guard let activity = activities[key] else { return }
        if action == "open", let app = activity.app,
           let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: app) {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
            return
        }
        // Only the integration's own open connection hears the click (an
        // Approve can't be delivered to anyone else).
        let integrationID = String(key.prefix { $0 != "#" })
        guard registry.integrations[integrationID]?.isRevoked == false, let connection = connectionFor[key] else { return }
        reply(connection, ["id": activity.clientID, "action": action, "protocolVersion": IntegrationProtocol.version])
    }

    /// Dismiss from the island (swipe / close).
    func dismiss(_ key: String) {
        engine.end(key)
        activities[key] = nil
    }

    /// Pending registration prompts (DEBUG tooling, tests).
    var pendingRegistrationKeys: [String] {
        pendingRegistrations.keys.map { Self.registrationPrefix + $0 }
    }
}
