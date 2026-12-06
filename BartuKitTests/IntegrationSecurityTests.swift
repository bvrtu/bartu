import Darwin
import Foundation
import Testing
@testable import BartuKit

// MARK: - Transport (pure)

@Suite("Socket framing and writes")
struct SocketTransportTests {
    @Test func truncatedFrameWaitsForTheRest() {
        var framer = LineFramer(maxFrameBytes: 100)
        let first = framer.append(Data(#"{"a":"#.utf8))
        #expect(first.isEmpty)
        #expect(framer.pendingBytes == 5)
        let rest = framer.append(Data("1}\n{\"b\":2}\n".utf8))
        #expect(rest == [.frame(Data(#"{"a":1}"#.utf8)), .frame(Data(#"{"b":2}"#.utf8))])
        #expect(framer.pendingBytes == 0)
    }

    @Test func oversizedFrameIsRefusedWithOrWithoutNewline() {
        var noNewline = LineFramer(maxFrameBytes: 10)
        let a = noNewline.append(Data(repeating: 65, count: 11))
        #expect(a == [.oversized])
        var withNewline = LineFramer(maxFrameBytes: 10)
        let b = withNewline.append(Data(repeating: 65, count: 12) + Data([0x0A]))
        #expect(b == [.oversized])
    }

    @Test func partialWritesAndWouldBlockResume() {
        var buffer = OutgoingBuffer(maxBytes: 100)
        var accepted = Data()
        var calls = 0
        // 3 bytes, then "would block".
        let state = buffer.enqueue(Data("hello world\n".utf8)) { data in
            calls += 1
            if calls > 1 { return .wrote(0) }
            accepted.append(data.prefix(3))
            return .wrote(3)
        }
        #expect(state == .waitingForWritable)
        #expect(buffer.pending == Data("lo world\n".utf8))
        let resumed = buffer.flush { data in accepted.append(data.prefix(4)); return .wrote(min(4, data.count)) }
        #expect(resumed == .idle)
        #expect(accepted == Data("hello world\n".utf8))
    }

    @Test func peerThatNeverReadsOverflowsAndFailureCloses() {
        var buffer = OutgoingBuffer(maxBytes: 8)
        let blocked = buffer.enqueue(Data(repeating: 1, count: 6)) { _ in .wrote(0) }
        #expect(blocked == .waitingForWritable)
        let overflow = buffer.enqueue(Data(repeating: 1, count: 6)) { _ in .wrote(0) }
        #expect(overflow == .overflow)
        var failing = OutgoingBuffer(maxBytes: 8)
        let closed = failing.enqueue(Data([1])) { _ in .failed }
        #expect(closed == .closed)
    }

    @Test func rateLimiterRefills() {
        var limiter = RateLimiter(capacity: 2, perSecond: 1)
        let start = Date(timeIntervalSinceReferenceDate: 0)
        let results = [limiter.allow("a", now: start), limiter.allow("a", now: start), limiter.allow("a", now: start),
                       limiter.allow("b", now: start), limiter.allow("a", now: start.addingTimeInterval(1.1))]
        #expect(results == [true, true, false, true, true]) // per key, refills
    }
}

@Suite("Protocol versions")
struct ProtocolVersionTests {
    @Test func versionsAndUTF8() {
        func result(_ text: String) -> Result<IntegrationProtocol.Envelope, IntegrationProtocol.ErrorCode> {
            IntegrationProtocol.envelope(from: Data(text.utf8))
        }
        #expect(result(#"{"id":"x","title":"legacy v1"}"#) == .failure(.unsupportedProtocol))
        #expect(result(#"{"protocolVersion":"3.0"}"#) == .failure(.unsupportedProtocol))
        #expect(result(#"{"protocolVersion":"1.9"}"#) == .failure(.unsupportedProtocol))
        #expect((try? result(#"{"protocolVersion":"2.7","type":"register"}"#).get())?.type == .register)
        #expect(result("not json") == .failure(.malformed))
        #expect(IntegrationProtocol.envelope(from: Data([0x7B, 0xFF, 0xFE, 0x7D])) == .failure(.invalidUTF8))
        #expect(IntegrationProtocol.error(.unsupportedProtocol)["supported"] as? String == "2.x")
    }
}

// MARK: - Registry and hub

private let terminal = ActivitySender(pid: 1, executable: "/usr/bin/nc", appPath: "/System/Applications/Utilities/Terminal.app")
private let terminalIdentity = CodeIdentity(binding: "APPLE:com.apple.Terminal", displayName: "Terminal")
private let otherIdentity = CodeIdentity(binding: "EVIL:com.example.other", displayName: "Other")

@MainActor
@Suite("Integration registry")
struct IntegrationRegistryTests {
    private func make() -> (IntegrationRegistry, InMemoryCredentialStore) {
        let store = InMemoryCredentialStore()
        return (IntegrationRegistry(store: store, defaults: UserDefaults(suiteName: "reg-\(UUID().uuidString)")!), store)
    }

    @Test func onlyTheDigestIsStored() throws {
        let (registry, store) = make()
        let credential = try #require(registry.register(name: "Claude Code", identity: terminalIdentity))
        #expect(credential.token.count >= 43) // 256 bits, base64url
        #expect(store.digests[credential.id] == IntegrationRegistry.digest(credential.token))
        #expect(store.digests[credential.id] != Data(credential.token.utf8))
    }

    @Test func authenticationChecksTokenIdentityAndRevocation() throws {
        let (registry, _) = make()
        let credential = try #require(registry.register(name: "Claude Code", identity: terminalIdentity))
        #expect((try? registry.authenticate(integration: credential.id, token: credential.token, identity: terminalIdentity).get()) != nil)
        #expect(registry.authenticate(integration: credential.id, token: "wrong", identity: terminalIdentity) == .failure(.unauthenticated))
        #expect(registry.authenticate(integration: credential.id, token: nil, identity: terminalIdentity) == .failure(.unauthenticated))
        #expect(registry.authenticate(integration: credential.id, token: credential.token, identity: otherIdentity) == .failure(.identityMismatch))
        #expect(registry.authenticate(integration: "int_nope", token: credential.token, identity: terminalIdentity) == .failure(.unknownIntegration))
        registry.revoke(credential.id)
        #expect(registry.authenticate(integration: credential.id, token: credential.token, identity: terminalIdentity) == .failure(.revoked))
    }

    @Test func rotationInvalidatesTheOldToken() throws {
        let (registry, _) = make()
        let credential = try #require(registry.register(name: "c", identity: terminalIdentity))
        let rotated = try #require(registry.rotate(credential.id))
        #expect(rotated != credential.token)
        #expect(registry.authenticate(integration: credential.id, token: credential.token, identity: terminalIdentity) == .failure(.unauthenticated))
        #expect((try? registry.authenticate(integration: credential.id, token: rotated, identity: terminalIdentity).get()) != nil)
    }

    @Test func metadataPersistsWithoutSecrets() throws {
        let defaults = UserDefaults(suiteName: "reg-\(UUID().uuidString)")!
        let store = InMemoryCredentialStore()
        let credential = try #require(IntegrationRegistry(store: store, defaults: defaults).register(name: "c", identity: terminalIdentity))
        let raw = String(decoding: defaults.data(forKey: IntegrationRegistry.defaultsKey) ?? Data(), as: UTF8.self)
        #expect(!raw.contains(credential.token))
        #expect(IntegrationRegistry(store: store, defaults: defaults).integrations[credential.id]?.name == "c")
    }

    @Test func constantTimeCompare() {
        #expect(IntegrationRegistry.constantTimeEqual(Data([1, 2, 3]), Data([1, 2, 3])))
        #expect(!IntegrationRegistry.constantTimeEqual(Data([1, 2, 3]), Data([1, 2, 4])))
        #expect(!IntegrationRegistry.constantTimeEqual(Data([1, 2]), Data([1, 2, 3])))
    }
}

@MainActor
@Suite("Extension hub security")
struct ExtensionHubSecurityTests {
    final class Replies { var items: [(Int32, [String: Any])] = [] }

    private func make(identity: CodeIdentity = terminalIdentity) -> (ExtensionHub, ActivityEngine, Replies) {
        let engine = ActivityEngine(scheduler: ManualScheduler())
        let registry = IntegrationRegistry(store: InMemoryCredentialStore(), defaults: UserDefaults(suiteName: "hub-\(UUID().uuidString)")!)
        let hub = ExtensionHub(engine: engine, registry: registry)
        hub.identify = { _ in identity }
        let replies = Replies()
        hub.reply = { replies.items.append(($0, $1)) }
        return (hub, engine, replies)
    }

    private func frame(_ fields: String) -> Data { Data(#"{"protocolVersion":"2.0","schemaVersion":1,\#(fields)}"#.utf8) }

    /// Registers through the approval prompt; returns (id, token).
    private func register(_ hub: ExtensionHub, connection: Int32 = 1, replies: Replies) -> (String, String) {
        hub.handle(connection: connection, sender: terminal, line: frame(#""type":"register","name":"Claude Code""#))
        hub.perform(action: "allow", on: hub.pendingRegistrationKeys[0])
        let reply = replies.items.last!.1
        return (reply["integration"] as! String, reply["token"] as! String)
    }

    @Test func registrationNeedsApprovalAndReturnsATokenOnce() {
        let (hub, engine, replies) = make()
        hub.handle(connection: 1, sender: terminal, line: frame(#""type":"register","name":"Claude Code""#))
        #expect(replies.items.last?.1["pending"] as? String == "approval")
        #expect(engine.activity(hub.pendingRegistrationKeys[0]) != nil) // the prompt
        hub.perform(action: "allow", on: hub.pendingRegistrationKeys[0])
        #expect(replies.items.last?.1["type"] as? String == "registered")
        #expect(hub.registry.integrations.count == 1)
        #expect(hub.pendingRegistrationKeys.isEmpty)
    }

    @Test func deniedRegistrationGetsNoToken() {
        let (hub, _, replies) = make()
        hub.handle(connection: 1, sender: terminal, line: frame(#""type":"register""#))
        hub.perform(action: "deny", on: hub.pendingRegistrationKeys[0])
        #expect(replies.items.last?.1["error"] as? String == "denied")
        #expect(replies.items.last?.1["token"] == nil)
        #expect(hub.registry.integrations.isEmpty)
    }

    @Test func activitiesRequireAuthentication() {
        let (hub, engine, replies) = make()
        hub.handle(connection: 2, sender: terminal, line: frame(#""id":"b","title":"Build""#))
        #expect(replies.items.last?.1["error"] as? String == "unauthenticated")
        let (id, token) = register(hub, replies: replies)
        hub.handle(connection: 2, sender: terminal, line: frame(#""integration":"\#(id)","token":"\#(token)","id":"b","title":"Build""#))
        #expect(replies.items.last?.1["ok"] as? Bool == true)
        #expect(engine.activity("\(id)#b") != nil)
        hub.handle(connection: 2, sender: terminal, line: frame(#""integration":"\#(id)","token":"forged","id":"c","title":"x""#))
        #expect(replies.items.last?.1["error"] as? String == "unauthenticated")
    }

    @Test func stolenTokenFromAnotherAppIsRefused() {
        let (hub, _, replies) = make()
        let (id, token) = register(hub, replies: replies)
        hub.identify = { _ in otherIdentity }
        let other = ActivitySender(pid: 9, executable: "/tmp/evil", appPath: "/Applications/Other.app")
        hub.handle(connection: 3, sender: other, line: frame(#""integration":"\#(id)","token":"\#(token)","id":"x","title":"x""#))
        #expect(replies.items.last?.1["error"] as? String == "identity_mismatch")
    }

    @Test func revokedIntegrationIsRefusedAndItsActivitiesGo() {
        let (hub, engine, replies) = make()
        let (id, token) = register(hub, replies: replies)
        hub.handle(connection: 2, sender: terminal, line: frame(#""integration":"\#(id)","token":"\#(token)","id":"b","title":"Build""#))
        hub.revoke(id)
        #expect(engine.activity("\(id)#b") == nil)
        hub.handle(connection: 2, sender: terminal, line: frame(#""integration":"\#(id)","token":"\#(token)","id":"b","title":"Build""#))
        #expect(replies.items.last?.1["error"] as? String == "revoked")
    }

    @Test func approvalClicksGoOnlyToTheOwner() {
        let (hub, _, replies) = make()
        let (id, token) = register(hub, replies: replies)
        hub.handle(connection: 5, sender: terminal, line: frame(#""integration":"\#(id)","token":"\#(token)","id":"p","title":"Run rm -rf build?","state":"needsAction","actions":[{"id":"approve","title":"Approve"}]"#))
        hub.perform(action: "approve", on: "\(id)#p")
        #expect(replies.items.last?.0 == 5)
        #expect(replies.items.last?.1["action"] as? String == "approve")
        let count = replies.items.count
        hub.revoke(id)
        hub.perform(action: "approve", on: "\(id)#p")
        #expect(replies.items.count == count) // nothing delivered after revocation
    }

    @Test func tooManyPendingRegistrations() {
        let (hub, _, replies) = make()
        for connection in 1...Int32(ExtensionHub.maxPendingPerIdentity) {
            hub.handle(connection: connection, sender: terminal, line: frame(#""type":"register""#))
        }
        hub.handle(connection: 99, sender: terminal, line: frame(#""type":"register""#))
        #expect(replies.items.last?.1["error"] as? String == "too_many_pending")
    }

    @Test func replayedSequenceIsRejected() {
        let (hub, _, replies) = make()
        let (id, token) = register(hub, replies: replies)
        let first = frame(#""integration":"\#(id)","token":"\#(token)","seq":5,"id":"a","title":"x""#)
        hub.handle(connection: 4, sender: terminal, line: first)
        #expect(replies.items.last?.1["ok"] as? Bool == true)
        hub.handle(connection: 4, sender: terminal, line: first)
        #expect(replies.items.last?.1["error"] as? String == "replayed")
    }

    @Test func reconnectStartsCleanAndPendingIsDropped() {
        let (hub, _, replies) = make()
        let (id, token) = register(hub, replies: replies)
        hub.handle(connection: 4, sender: terminal, line: frame(#""integration":"\#(id)","token":"\#(token)","seq":9,"id":"a","title":"x""#))
        hub.disconnected(4)
        hub.handle(connection: 4, sender: terminal, line: frame(#""integration":"\#(id)","token":"\#(token)","seq":1,"id":"a","title":"x""#))
        #expect(replies.items.last?.1["ok"] as? Bool == true)
        hub.handle(connection: 6, sender: terminal, line: frame(#""type":"register""#))
        hub.disconnected(6)
        #expect(hub.pendingRegistrationKeys.isEmpty)
    }

    @Test func requestRateIsLimitedPerIntegration() {
        let (hub, _, replies) = make()
        let (id, token) = register(hub, replies: replies)
        for index in 0..<40 {
            hub.handle(connection: 2, sender: terminal, line: frame(#""integration":"\#(id)","token":"\#(token)","id":"a\#(index)","title":"x""#))
        }
        #expect(replies.items.contains { $0.1["error"] as? String == "rate_limited" })
    }

    @Test func rotateOverTheProtocol() {
        let (hub, _, replies) = make()
        let (id, token) = register(hub, replies: replies)
        hub.handle(connection: 2, sender: terminal, line: frame(#""type":"rotate","integration":"\#(id)","token":"\#(token)""#))
        let rotated = replies.items.last?.1["token"] as? String
        #expect(rotated != nil && rotated != token)
        hub.handle(connection: 2, sender: terminal, line: frame(#""integration":"\#(id)","token":"\#(token)","id":"a","title":"x""#))
        #expect(replies.items.last?.1["error"] as? String == "unauthenticated")
    }

    @Test func externalActivityNeverCoversANotification() {
        let (hub, engine, replies) = make()
        let (id, token) = register(hub, replies: replies)
        engine.submit(id: "notification", priority: .notification, presentation: .peek, content: .notificationFixture)
        hub.handle(connection: 1, sender: terminal, line: frame(#""integration":"\#(id)","token":"\#(token)","id":"x","title":"t","priority":"high","state":"needsAction""#))
        #expect(engine.displayed?.id == "notification")
    }
}

// MARK: - Real socket

@Suite("Activity socket hardening")
struct ActivitySocketHardeningTests {
    @MainActor
    @Test func oversizedFrameGetsAnErrorAndTheConnectionCloses() async throws {
        let path = "/tmp/nn-hard-\(getpid()).sock"
        let server = ActivitySocketServer(path: path)
        final class Box: @unchecked Sendable { var lines = 0 }
        let box = Box()
        server.onLine = { _, _, _ in box.lines += 1 }
        try server.start()
        defer { server.stop() }

        let reply: String = try await Task.detached {
            let fd = socket(AF_UNIX, SOCK_STREAM, 0)
            defer { close(fd) }
            var address = sockaddr_un()
            address.sun_family = sa_family_t(AF_UNIX)
            withUnsafeMutableBytes(of: &address.sun_path) { raw in
                let bytes = Array(path.utf8)
                raw.copyBytes(from: bytes)
                raw[bytes.count] = 0
            }
            let connected = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
            }
            guard connected == 0 else { throw POSIXError(.ECONNREFUSED) }
            var noSigPipe: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
            let big = [UInt8](repeating: 65, count: ActivitySocketServer.maxFrameBytes + 100)
            _ = big.withUnsafeBytes { write(fd, $0.baseAddress, big.count) }
            var buffer = [UInt8](repeating: 0, count: 512)
            var timeout = timeval(tv_sec: 3, tv_usec: 0)
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            let count = read(fd, &buffer, buffer.count)
            return count > 0 ? String(decoding: buffer[0..<count], as: UTF8.self) : ""
        }.value
        #expect(reply.contains("frame_too_large"))
        #expect(box.lines == 0)
    }
}
